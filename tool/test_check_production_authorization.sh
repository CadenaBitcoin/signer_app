#!/usr/bin/env bash
# Tests of the automatic iOS PRODUCTION authorization gate: tool/check_production_authorization.sh (Issues #54 and #171, step P9, window W4).
#
#   tool/test_check_production_authorization.sh
#
# Real git, no mocks: every case builds a throwaway bare "remote" with `development`, `staging` and `production`, a working clone, the staging promotion
# that "delivered" (the accepted staging delivery), a later promotion that carries only what a delivery adds around the source (records, evidence,
# authorization data), and a promotion merge of `staging` into `production`; then it runs the gate exactly as a workflow would (--remote). Nothing here
# contacts Apple or GitHub and nothing needs a credential. Every identifier, version and hash below is synthetic.
#
# The gate runs as it is committed (since DEC-44 the acceptance policy is established: a record must cite the CTO's separate written acceptance; there is no copy
# with a refusal removed any more). Exit 0 only if every check passes.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
realgate="$root/tool/check_production_authorization.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/production-gate-test.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
pass=0; failed=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { failed=$((failed + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || echo "     $2"; }
chk() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1" "${3:-}"; fi; }

TEAM="D65458CPDP"
BUNDLE="com.app.cadenabitcoin"
STAGE_BUNDLE="com.app.cadenabitcoin.staging"
PROD_APPLE_ID="6753348211"
STAGE_APPLE_ID="6839776198"
VERSION="1.0.5+1000036"
FLOOR="1.0.5+1000030"
SHA64a="$(printf 'a%.0s' $(seq 1 64))"
SHA64b="$(printf 'b%.0s' $(seq 1 64))"
ZERO40="$(printf 'e%.0s' $(seq 1 40))"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

# ---------------------------------------------------------------- the tool trees
# A tool tree holds what the gate reads: the older production gate (the strict parser; it no longer needs the legacy workflow, which these trees deliberately
# do not contain), the tools the delivery will bind, and this gate. STUBBED trees add the workflow it binds; nothing is patched.
mk_tools() { # DIR STUBS(0|1)
  local d="$1" f
  rm -rf "$d"; mkdir -p "$d/tool" "$d/.github/workflows"
  for f in build_manifest.py check_signing_authorization.sh ipa_inspect.py magic.py production_inheritance.py staging_inheritance.py validate_handover_archive.py verify_artifact.sh verify_build_config.sh verify_ipa.py check_production_authorization.sh; do
    cp "$root/tool/$f" "$d/tool/$f"
  done
  if [ "$2" = 1 ]; then cp "$root/.github/workflows/ios-production-delivery.yml" "$d/.github/workflows/"; fi
}
mk_tools "$tmp/tT" 1   # complete: copies of the gate, the tools and the workflow
mk_tools "$tmp/tU" 1   # a second, identical tree (the bypass tests use it)
use_tools() { # DIR -> TOOLS, GATE, expected
  TOOLS="$1"; GATE="$1/tool/check_production_authorization.sh"
  expected="$(bash "$GATE" --print-expected --tools-root "$TOOLS")"
}
line_of() { printf '%s\n' "$expected" | grep "^$1: "; }

# A complete, valid record; arguments are KEY=VALUE overrides (KEY=- removes the line). @A@ is the accepted staging commit, @F@ a plain feature commit
# of the scenario, @Z@ a commit that does not exist.
record() {
  local -A v=(
    [STATUS]=AUTHORIZED [OPERATION]=sign-verify-and-upload [VERSION]="$VERSION" [ACCEPTED-STAGING-COMMIT]="@A@" [BUNDLE-ID]="$BUNDLE" [TEAM-ID]="$TEAM"
    [APP-APPLE-ID]="$PROD_APPLE_ID" [CERT-SHA256]="$SHA64a" [DLC-WALLET-SHA256]="$SHA64b"
    [AUTHORIZATION]="https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-123456789"
    [ACCEPTANCE]="https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-123456700" [RECOVERY]="-"
  )
  local kv k
  for kv in "$@"; do k="${kv%%=*}"; v[$k]="${kv#*=}"; done
  echo "# Production authorization (test, synthetic)"
  echo
  for k in STATUS OPERATION VERSION ACCEPTED-STAGING-COMMIT BUNDLE-ID TEAM-ID APP-APPLE-ID CERT-SHA256 DLC-WALLET-SHA256 AUTHORIZATION ACCEPTANCE RECOVERY; do
    [ "${v[$k]}" = "-" ] || echo "G2S-PRODUCTION-$k: ${v[$k]}"
  done
  line_of G2S-PRODUCTION-WORKFLOW-BLOB; line_of G2S-PRODUCTION-GATE-BLOB; line_of G2S-PRODUCTION-TOOL-BLOBS
}
strec() { printf '# staging record (test, synthetic)\nG2S-STAGING-STATUS: %s\nG2S-STAGING-VERSION: %s\nG2S-STAGING-BUNDLE-ID: %s\n' "$1" "$2" "$3"; }

# One scenario: a remote with development, staging and production.
#   PROD_REC   record that the production promotion carries (default: a valid one);   DEV_REC  record on the CURRENT tip of development (default: the same)
#   STG_REC    staging record of the accepted staging delivery (default: AUTHORIZED, the version above, the staging bundle);  - : none
#   PUBVER     pubspec version of the delivered source (default: the floor)
#   CONTENT_DRIFT 1: application content changes after the delivery, before the production promotion;   ASSET_DRIFT 1: only the bundled asset (assets/) changes;   PUBBUMP 1: only pubspec.yaml changes (a number "recorded" in it)
#   SIDE       staging (default) | dev (the merged side is a development commit that staging does not have) | ff (fast-forward)
#   EVIL       1: the merge commit itself changes application content;   NEWER 1: another commit lands on production afterwards
#   HEADSTAGING 1: the commit under test is the tip of staging, not of production;   NODEVREC 1: development has no production record
#   ACCSIDE 1: the record names as the accepted staging commit a promotion merge that staging reaches ONLY through a second parent (it is in the history, not in the first-parent history)
scenario() { # DIR -> sets HEAD_SHA, REPO, REMOTE, RECFILE, A_SHA, F_SHA
  local d="$1"
  rm -rf "$d"; mkdir -p "$d"
  REMOTE="$d/remote.git"; REPO="$d/w"
  git init -q --bare "$REMOTE"; git init -q "$REPO"
  ( cd "$REPO" || exit 1
    git checkout -q -b development
    git remote add origin "$REMOTE"
    mkdir -p lib config/build android ios flutter_plugin assets config/release/authorization docs
    echo a > lib/a.dart; echo logo > assets/transparentLogo.png; echo x > ios/x; echo x > android/x; echo x > flutter_plugin/x; echo '{}' > config/build/staging.json; echo '{}' > config/build/production.json
    printf 'name: signer\nversion: 1.0.4+1000035\n' > pubspec.yaml; : > pubspec.lock
    git add -A; git commit -q -m base; git branch staging; git branch production
    # the staging delivery: application content, the staging record that authorized it
    echo b > lib/b.dart; printf 'name: signer\nversion: %s\n' "${PUBVER:-$FLOOR}" > pubspec.yaml
    if [ "${STG_REC:-}" != "-" ]; then printf '%s\n' "${STG_REC:-$(strec AUTHORIZED "$VERSION" "$STAGE_BUNDLE")}" > config/release/authorization/staging.record; fi
    git add -A; git commit -q -m feature; git rev-parse HEAD > "$d/F"
    git checkout -q staging; git merge -q --no-ff development -m "Merge pull request #1 from CadenaBitcoin/development"; git rev-parse HEAD > "$d/A"
    if [ "${ACCSIDE:-0}" = 1 ]; then   # a side promotion M (two parents) that staging merges as the SECOND parent of a merge commit
      git checkout -q -b sideA staging; git commit -q --allow-empty -m s1; git checkout -q -b sideB staging; git commit -q --allow-empty -m s2
      git checkout -q sideA; git merge -q --no-ff sideB -m "Merge side promotion"; git rev-parse HEAD > "$d/M"
      git checkout -q staging; git merge -q --no-ff sideA -m "Merge pull request #0 from CadenaBitcoin/side"
    fi
    git checkout -q development
    A="$(cat "$d/A")"; F="$(cat "$d/F")"; ACCREC="$A"; [ ! -s "$d/M" ] || ACCREC="$(cat "$d/M")"
    fill() { sed -e "s/@A@/$ACCREC/g" -e "s/@F@/$F/g" -e "s/@Z@/$ZERO40/g"; }
    # after the delivery, only what a delivery adds around the source: the staging record withdrawn, the delivery evidence, the production record
    if [ "${STG_REC:-}" != "-" ]; then strec WITHDRAWN "$VERSION" "$STAGE_BUNDLE" > config/release/authorization/staging.record; fi
    echo "synthetic delivery evidence" > docs/evidence.txt
    [ "${CONTENT_DRIFT:-0}" != 1 ] || echo drift >> lib/a.dart
    [ "${ASSET_DRIFT:-0}" != 1 ] || echo changed-logo >> assets/transparentLogo.png
    [ "${PUBBUMP:-0}" != 1 ] || printf 'name: signer\nversion: %s\n' "1.0.5+1000031" > pubspec.yaml
    printf '%s\n' "${PROD_REC:-$(record)}" | fill > config/release/authorization/production.record
    git add -A; git commit -q -m "after the delivery"
    git checkout -q staging; git merge -q --no-ff development -m "Merge pull request #2 from CadenaBitcoin/development"; git rev-parse HEAD > "$d/B"
    git checkout -q production
    case "${SIDE:-staging}" in
      staging) git merge -q --no-ff staging -m "Merge pull request #3 from CadenaBitcoin/staging" ;;
      ff) git merge -q --ff-only staging ;;
      dev) git checkout -q development; echo e > docs/e.txt; git add -A; git commit -q -m "development only"; git checkout -q production
           git merge -q --no-ff development -m "Merge pull request #3 from CadenaBitcoin/development" ;;
    esac
    if [ "${EVIL:-0}" = 1 ]; then echo evil >> lib/a.dart; git add -A; git commit -q --amend -m "Merge pull request #3 from CadenaBitcoin/staging"; fi
    git rev-parse HEAD > "$d/head"
    [ "${NEWER:-0}" != 1 ] || { echo n > docs/n.md; git add -A; git commit -q -m newer; }
    git checkout -q development
    if [ "${NODEVREC:-0}" = 1 ]; then git rm -q config/release/authorization/production.record; git commit -q -m "no record"
    elif [ -n "${DEV_REC:-}" ]; then printf '%s\n' "$DEV_REC" | fill > config/release/authorization/production.record; git add -A; git commit -q -m "dev record"; fi
    git push -q origin development staging production
  ) >/dev/null 2>&1
  A_SHA="$(cat "$d/A")"; F_SHA="$(cat "$d/F")"
  if [ "${HEADSTAGING:-0}" = 1 ]; then HEAD_SHA="$(cat "$d/B")"; else HEAD_SHA="$(cat "$d/head")"; fi
  # the checkout of the commit being delivered: a full clone at that commit
  rm -rf "$d/ck"; git clone -q "$REMOTE" "$d/ck" 2>/dev/null; git -C "$d/ck" checkout -q "$HEAD_SHA" 2>/dev/null
  git -C "$d/ck" show "$HEAD_SHA:config/release/authorization/production.record" > "$d/record.md" 2>/dev/null
  REPO="$d/ck"; RECFILE="$d/record.md"
}
# The same, with the record carried by the promotion and development both given as text (placeholders are filled in by the scenario).
with_record() { PROD_REC="$1"; DEV_REC="$1"; }
reset_env() { unset PROD_REC DEV_REC STG_REC PUBVER CONTENT_DRIFT ASSET_DRIFT PUBBUMP SIDE EVIL NEWER HEADSTAGING NODEVREC ACCSIDE; }

run_gate() { # [extra args...]; uses GATE TOOLS REPO REMOTE RECFILE HEAD_SHA
  bash "$GATE" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$TOOLS" --repo "$REPO" "$@"
}
authorized() { OUT="$(run_gate "$@" 2>&1)"; RC=$?; }
expect_refused() { # DESCRIPTION [grep pattern of the reason]
  if [ "$RC" -eq 1 ] && { [ -z "${2:-}" ] || printf '%s\n' "$OUT" | grep -E -- "$2" >/dev/null; }; then ok "$1"
  else bad "$1" "exit $RC; $(printf '%s\n' "$OUT" | grep -E 'NOT AUTHORIZED' | head -n 3 | tr '\n' ' ')"; fi
}
never_authorized() { printf '%s\n' "$OUT" | grep -E '^AUTHORIZED:' >/dev/null; [ $? -ne 0 ]; }

use_tools "$tmp/tT"

echo "== the happy path (the real gate, in a tool tree of copies)"
reset_env; scenario "$tmp/s1"; authorized
[ "$RC" -eq 0 ]; chk "a valid record on a reviewed merge of staging, identical to the accepted staging delivery, at the current tip, is AUTHORIZED" $? "$OUT"
printf '%s\n' "$OUT" | grep -F "AUTHORIZED: automatic iOS production delivery of $VERSION (inherited from the accepted staging delivery $A_SHA)" >/dev/null; chk "and says exactly what it authorizes, and from which staging delivery" $?
printf '%s\n' "$OUT" | grep -F 'IDENTICAL to that of the accepted staging delivery' >/dev/null; chk "and shows that the content is identical to the accepted staging delivery (DP-02, option A)" $?
changed="$(git -C "$REPO" diff --name-only "$A_SHA" "$HEAD_SHA" | cut -d/ -f1-2 | sort -u | tr '\n' ' ')"
[ "$changed" = "config/release docs/evidence.txt " ]; chk "NO CIRCULARITY: between the accepted delivery and the promoted commit only the authorization data and the delivery evidence changed (found: $changed)" $?
# shellcheck disable=SC2086
git -C "$REPO" diff --quiet "$A_SHA" "$HEAD_SHA" -- lib ios flutter_plugin pubspec.yaml pubspec.lock config/build android assets; chk "NO CIRCULARITY: recording the acceptance, the evidence and the authorization changes no compared application content (pubspec.yaml included)" $?

echo "== the accepted commit must be on the first-parent history of the merged staging side: exact, fail-closed, and not sensitive to SIGPIPE (run 46541091936)"
# The former test was `git rev-list --first-parent P2 | grep -qx ACCEPTED` under `set -o pipefail`: grep -q leaves at the first match, git is killed by SIGPIPE while it is
# still writing, and the pipeline fails although the commit IS in the history. On the real repository that refused the first production delivery. The stand-in `git`
# below behaves as the real one, except that for `rev-list --first-parent` it writes a lot more after the real history, so that the failure is deterministic (a pipe holds
# 64 KiB; 30000 lines are 1.2 MB).
REAL_GIT="$(command -v git)"; export REAL_GIT; STUB_LOG="$tmp/stub.log"; export STUB_LOG
mkdir -p "$tmp/stubbin"
cat > "$tmp/stubbin/git" <<'STUB'
#!/usr/bin/env bash
real="$REAL_GIT"
case " $* " in
  *" rev-list "*"--first-parent "*)
    echo "${STUB_MODE:-none}" >> "$STUB_LOG"
    case "${STUB_MODE:-}" in
      # Like git, the stand-in ENDS WITH A FAILURE when its output pipe closes: killed by SIGPIPE when that signal has its default action, and by the write error (EPIPE)
      # when it is ignored, as it is for the steps of a GitHub-hosted runner (run 46552931589: without the explicit exit, an ignored SIGPIPE let the loop finish and the stand-in exit 0).
      pad)   "$real" "$@"; rc=$?; for ((i = 0; i < 30000; i++)); do echo 0000000000000000000000000000000000000000 2>/dev/null || exit 141; done; exit "$rc" ;;
      drop)  "$real" "$@" | grep -vx "$STUB_DROP"; for ((i = 0; i < 30000; i++)); do echo 0000000000000000000000000000000000000000 2>/dev/null || exit 141; done; exit 0 ;;
      fail)  "$real" "$@"; exit 1 ;;
      empty) exit 1 ;;
    esac ;;
esac
exec "$real" "$@"
STUB
chmod +x "$tmp/stubbin/git"
reset_env; scenario "$tmp/fp1"
p2="$(git -C "$REPO" rev-parse "$HEAD_SHA^2")"
old_pipeline() { ( set -o pipefail; export PATH="$tmp/stubbin:$PATH" STUB_MODE=pad; git -C "$REPO" rev-list --first-parent "$p2" 2>/dev/null | grep -qx "$A_SHA" ); }
( old_pipeline ); [ $? -ne 0 ]
chk "DEFECT DEMONSTRATED (SIGPIPE with its default action): the former pipeline (rev-list | grep -qx, under pipefail) fails while the accepted commit IS in the history, when git is still writing after the match" $?
( trap '' PIPE; old_pipeline ); [ $? -ne 0 ]
chk "DEFECT DEMONSTRATED (SIGPIPE ignored, as for the steps of a GitHub-hosted runner): the same pipeline fails the same way (git gets a write error instead of the signal)" $?
( export PATH="$tmp/stubbin:$PATH" STUB_MODE=pad; git -C "$REPO" rev-list --first-parent "$p2" 2>/dev/null | grep -x "$A_SHA" >/dev/null ); [ $? -eq 0 ]
chk "and the accepted commit really is in that first-parent history (the failure is the pipe, not the data)" $?
: > "$STUB_LOG"; PATH="$tmp/stubbin:$PATH" STUB_MODE=pad authorized
stub_calls="$(grep -c '^pad$' "$STUB_LOG")"
[ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -F "is a promotion on the history of the merged staging side" >/dev/null && [ "$stub_calls" -ge 1 ]; chk "the corrected gate authorizes it with the same writer that breaks the old pipeline (and the stand-in was really used: $stub_calls call)" $? "$OUT"
printf '%s\n' "$OUT" | grep -F 'NOT AUTHORIZED' >/dev/null; [ $? -ne 0 ]; chk "and refuses nothing else" $?
OUT="$( trap '' PIPE; PATH="$tmp/stubbin:$PATH" STUB_MODE=pad run_gate 2>&1 )"; RC=$?
[ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -F "is a promotion on the history of the merged staging side" >/dev/null; chk "the corrected gate authorizes it with SIGPIPE ignored as well (the runner's condition)" $?
OUT="$( trap '' PIPE; PATH="$tmp/stubbin:$PATH" STUB_MODE=drop STUB_DROP="$A_SHA" run_gate 2>&1 )"; RC=$?
[ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep -E 'is not a promotion on the first-parent history of the merged staging side' >/dev/null && ! printf '%s\n' "$OUT" | grep -E '^AUTHORIZED:' >/dev/null; chk "and refuses an accepted commit absent from the history with SIGPIPE ignored as well" $?
: > "$STUB_LOG"; PATH="$tmp/stubbin:$PATH" STUB_MODE=drop STUB_DROP="$A_SHA" authorized
expect_refused "an accepted commit absent from the (very long) first-parent history is refused, whatever follows it" "is not a promotion on the first-parent history of the merged staging side"
never_authorized; chk "and is never AUTHORIZED" $?
PATH="$tmp/stubbin:$PATH" STUB_MODE=fail authorized
expect_refused "fail closed: git produces the history and then fails: refused although the commit appears in the output" "could not be read \(git exit 1\)"
never_authorized; chk "and is never AUTHORIZED (git failed)" $?
PATH="$tmp/stubbin:$PATH" STUB_MODE=empty authorized
expect_refused "fail closed: git produces no history (and fails): refused" "could not be read \(git exit 1\)"
reset_env; ACCSIDE=1 scenario "$tmp/fp2"; authorized
expect_refused "a REAL topology: the accepted commit is a promotion that staging reaches only through a second parent (in the history, not in the first-parent history): refused" "is not a promotion on the first-parent history of the merged staging side"
never_authorized; chk "and is never AUTHORIZED (second-parent side)" $?
reset_env; scenario "$tmp/fp3"; authorized
[ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -F "is a promotion on the history of the merged staging side" >/dev/null; chk "without the stand-in, the real git: the accepted commit on the first-parent history is accepted (unchanged behavior)" $?
grep -nE '\|[[:space:]]*grep[^|]* -[a-zA-Z]*q' "$realgate" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -vE '^[0-9]+:[[:space:]]+# ' >/dev/null; [ $? -ne 0 ]; chk "STATIC: no executable line of the gate pipes into grep -q (SIGPIPE under pipefail)" $?
sim="$root/tool/simulate_production_promotion.sh"
[ -x "$sim" ] && bash -n "$sim"; chk "the credential-free rehearsal of the gate on an intended promotion exists, is executable and parses (tool/simulate_production_promotion.sh)" $?
grep -vE '^[[:space:]]*#' "$sim" | grep -E 'secret|CADENA_SIGNING|git push|git fetch|--force|workflow run|gh run|\.p8|APPLE_API|apple_credentials' >/dev/null; [ $? -ne 0 ]; chk "STATIC: the rehearsal reads no secret, fetches and pushes nothing, starts no workflow and runs no credential command" $?
grep -F 'tool/check_production_authorization.sh --record' "$sim" >/dev/null && grep -F -- '--tools-root . --repo .' "$sim" >/dev/null && grep -F 'tool/production_inheritance.py verify' "$sim" >/dev/null; chk "STATIC: the rehearsal runs the real gate and the real inheritance check with the workflow's arguments (from the promoted tree)" $?

echo "== the acceptance (UNR-06, DEC-44) and the recovery statement (UNR-09, DEC-45) of the record"
for case in \
  "ACCEPTANCE=-|G2S-PRODUCTION-ACCEPTANCE must appear exactly once" \
  "ACCEPTANCE=https://example.com/x|G2S-PRODUCTION-ACCEPTANCE must be a comment on Issue #54 or #71" \
  "ACCEPTANCE=https://github.com/CadenaBitcoin/signer_app/issues/99#issuecomment-1|G2S-PRODUCTION-ACCEPTANCE must be a comment on Issue #54 or #71" \
  "ACCEPTANCE=https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-123456789|cite the same comment: the functional acceptance and the production delivery authorization are separate decisions" \
  "RECOVERY=https://example.com/x|G2S-PRODUCTION-RECOVERY must be a comment on Issue #54 or #71" \
  "RECOVERY=https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-123456789|G2S-PRODUCTION-RECOVERY cites the same comment as the acceptance or the authorization" \
  "RECOVERY=https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-123456700|G2S-PRODUCTION-RECOVERY cites the same comment as the acceptance or the authorization" \
  ; do
  ov="${case%%|*}"; why="${case#*|}"
  reset_env; with_record "$(record "$ov")"; scenario "$tmp/sa"; authorized
  expect_refused "refused: $ov" "$why"
done
reset_env; with_record "$(record RECOVERY=https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-123456711)"; scenario "$tmp/sa"; authorized
[ "$RC" -eq 0 ]; chk "an optional recovery line that cites a third, distinct comment is accepted (its content is judged by the inheritance tool)" $? "$OUT"
r0="$(record)"
reset_env; PROD_REC="$(printf '%s\nG2S-PRODUCTION-RECOVERY: https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-1\nG2S-PRODUCTION-RECOVERY: https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-2\n' "$r0")"; DEV_REC="$r0"; scenario "$tmp/sa"; authorized
expect_refused "refused: a repeated recovery line is not resolved by order" "G2S-PRODUCTION-RECOVERY must appear exactly once"
reset_env; PROD_REC="$(printf '%s\n\n```\nG2S-PRODUCTION-RECOVERY: https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-1\n```\n' "$r0")"; DEV_REC="$r0"; scenario "$tmp/sa"; authorized
expect_refused "refused: a recovery line hidden in a code block is not ignored" "G2S-PRODUCTION-RECOVERY must appear exactly once"
reset_env; PROD_REC="$(printf '%s\nG2S-PRODUCTION-ACCEPTANCE: https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-5\n' "$r0")"; DEV_REC="$r0"; scenario "$tmp/sa"; authorized
expect_refused "refused: two acceptance lines are not resolved by order" "G2S-PRODUCTION-ACCEPTANCE must appear exactly once"
reset_env; PROD_REC="$(printf '%s\n' "$r0" | sed 's/^G2S-PRODUCTION-STATUS: AUTHORIZED$/G2S-PRODUCTION-STATUS: WITHDRAWN/')"; DEV_REC="$r0"; scenario "$tmp/sa"; authorized
expect_refused "refused: a WITHDRAWN record with a complete acceptance still authorizes nothing" "G2S-PRODUCTION-STATUS is 'WITHDRAWN'"
never_authorized; chk "and no authorization is printed" $?
reset_env; scenario "$tmp/sa"; authorized
[ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$OUT" | grep -c '^NOT AUTHORIZED' || true)" = 0 ]; chk "the one reason that used to refuse every fully valid fixture is gone: a complete record with a cited acceptance is authorized by the REAL gate" $? "$OUT"
printf '%s\n' "$OUT" | grep -F 'the acceptance and the authorization cite different comments (separate decisions)' >/dev/null; chk "and the gate says that the two decisions are separate" $?

echo "== the real repository tree: the workflow and the inheritance tool exist and are bound; the real gate authorizes a complete record"
use_tools "$root"
reset_env; scenario "$tmp/s1r"; authorized
[ "$RC" -eq 0 ]; chk "a complete record that binds the real workflow and tools is authorized by the real gate on the real tree" $? "$OUT"
printf '%s\n' "$OUT" | grep -F 'does not exist' >/dev/null; [ $? -ne 0 ]; chk "nothing bound is missing" $?
reset_env; with_record "$(record ACCEPTANCE=-)"; scenario "$tmp/s1r"; authorized
expect_refused "the real gate on the real tree refuses a record without a cited acceptance (fail closed in the absence of a valid acceptance)" "G2S-PRODUCTION-ACCEPTANCE must appear exactly once"
never_authorized; chk "and prints no authorization" $?
use_tools "$tmp/tT"

echo "== the record"
for case in \
  "STATUS=WITHDRAWN|G2S-PRODUCTION-STATUS is 'WITHDRAWN'" \
  "STATUS=authorized|G2S-PRODUCTION-STATUS is 'authorized'" \
  "OPERATION=sign-and-verify-only|G2S-PRODUCTION-OPERATION is" \
  "VERSION=1.0.5+1000035|carried '1.0.5\+1000036', not the inherited version 1.0.5\+1000035" \
  "VERSION=1.0.5+1000037|carried '1.0.5\+1000036', not the inherited version 1.0.5\+1000037" \
  "VERSION=1.0.4+1000036|is at version 1.0.5, the inherited build is of 1.0.4" \
  "VERSION=1.0.5|G2S-PRODUCTION-VERSION must be X.Y.Z\+N" \
  "VERSION=-|G2S-PRODUCTION-VERSION must appear exactly once" \
  "ACCEPTED-STAGING-COMMIT=-|G2S-PRODUCTION-ACCEPTED-STAGING-COMMIT must appear exactly once" \
  "ACCEPTED-STAGING-COMMIT=abc123|must be the 40-character commit of the accepted staging delivery" \
  "ACCEPTED-STAGING-COMMIT=@Z@|is not a commit of this repository" \
  "ACCEPTED-STAGING-COMMIT=@F@|has 1 parent" \
  "BUNDLE-ID=com.app.cadenabitcoin.staging|G2S-PRODUCTION-BUNDLE-ID is" \
  "BUNDLE-ID=-|G2S-PRODUCTION-BUNDLE-ID must appear exactly once" \
  "TEAM-ID=ZZZZZZZZZZ|G2S-PRODUCTION-TEAM-ID is" \
  "APP-APPLE-ID=$STAGE_APPLE_ID|STAGING application" \
  "APP-APPLE-ID=1234567890|expected the production application" \
  "APP-APPLE-ID=abc|numeric Apple ID" \
  "APP-APPLE-ID=-|G2S-PRODUCTION-APP-APPLE-ID must appear exactly once" \
  "CERT-SHA256=1234|64 lower-case hex" \
  "CERT-SHA256=-|G2S-PRODUCTION-CERT-SHA256 must appear exactly once" \
  "DLC-WALLET-SHA256=XYZ|64 lower-case hex" \
  "DLC-WALLET-SHA256=-|G2S-PRODUCTION-DLC-WALLET-SHA256 must appear exactly once" \
  "AUTHORIZATION=https://example.com/x|a comment on Issue #54 or #71" \
  "AUTHORIZATION=https://github.com/CadenaBitcoin/signer_app/issues/99#issuecomment-1|a comment on Issue #54 or #71" \
  "AUTHORIZATION=https://github.com/CadenaBitcoin/signer_app/issues/171#issuecomment-1|a comment on Issue #54 or #71" \
  "AUTHORIZATION=https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-|a comment on Issue #54 or #71" \
  "AUTHORIZATION=-|G2S-PRODUCTION-AUTHORIZATION must appear exactly once" \
  ; do
  ov="${case%%|*}"; why="${case#*|}"
  reset_env; with_record "$(record "$ov")"; scenario "$tmp/s2"; authorized
  expect_refused "refused: $ov" "$why"
done
r="$(record)"
for k in WORKFLOW GATE TOOL; do
  reset_env; with_record "$(printf '%s\n' "$r" | sed "s/^G2S-PRODUCTION-$k-BLOB\(S\)\?: .*/G2S-PRODUCTION-$k-BLOB\1: 0000000000000000000000000000000000000000/")"; scenario "$tmp/s3"; authorized
  expect_refused "refused: a stale $k binding (the implementation changed after the authorization)" "G2S-PRODUCTION-$k-BLOB(S)? is"
done
reset_env; with_record "$(printf '%s\n' "$r" | grep -v '^G2S-PRODUCTION-TOOL-BLOBS: ')"; scenario "$tmp/s3"; authorized
expect_refused "refused: a record that lacks the implementation binding authorizes nothing" "G2S-PRODUCTION-TOOL-BLOBS must appear exactly once"
reset_env; with_record "$(record AUTHORIZATION=https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-987654321)"; scenario "$tmp/s3"; authorized
[ "$RC" -eq 0 ]; chk "a comment on issue #71 is accepted, as the established convention of the staging gate (the form is checked, not the comment)" $? "$OUT"
printf '%s\n' "$OUT" | grep -F 'existence and author are not checked here' >/dev/null || printf '%s\n' "$OUT" | grep -F 'G2S-PRODUCTION-AUTHORIZATION is a comment on Issue #54 or #71' >/dev/null; chk "and the gate says that it checked the form only" $?
reset_env; with_record "$(printf '%s\n' "$r" | sed 's/^G2S-PRODUCTION-WORKFLOW-BLOB: .*/G2S-PRODUCTION-WORKFLOW-BLOB: MISSING/')"; scenario "$tmp/s3"; authorized
expect_refused "refused: a binding to a MISSING workflow is no binding" "G2S-PRODUCTION-WORKFLOW-BLOB is"

echo "== what a reader of the record sees (the parser of the older production gate)"
reset_env; PROD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-PRODUCTION-STATUS: AUTHORIZED$/G2S-PRODUCTION-STATUS: WITHDRAWN\n\n```\nG2S-PRODUCTION-STATUS: AUTHORIZED\n```/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a line inside a fenced code block does not authorize" "G2S-PRODUCTION-STATUS is 'WITHDRAWN'"
reset_env; PROD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-PRODUCTION-STATUS: AUTHORIZED$/<!--\nG2S-PRODUCTION-STATUS: AUTHORIZED\n-->\nG2S-PRODUCTION-STATUS: WITHDRAWN/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a line inside an HTML comment does not authorize" "G2S-PRODUCTION-STATUS is 'WITHDRAWN'"
reset_env; PROD_REC="$(printf '%s\nG2S-PRODUCTION-STATUS: AUTHORIZED\n' "$r")"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a repeated status line is refused" "G2S-PRODUCTION-STATUS must appear exactly once"
reset_env; PROD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-PRODUCTION-STATUS: AUTHORIZED$/ G2S-PRODUCTION-STATUS: AUTHORIZED/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "an indented line does not count" "G2S-PRODUCTION-STATUS must appear exactly once"
reset_env; PROD_REC="$(printf '%s\n' "$r" | sed 's/$/\r/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a data file with CRLF line endings is refused" "must appear exactly once"
reset_env; PROD_REC="$(printf '%s\nG2S-PRODUCTION-STATUS: WITHDRAWN\n' "$r")"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "contradictory status lines (AUTHORIZED, then WITHDRAWN) are refused, not resolved by order" "G2S-PRODUCTION-STATUS must appear exactly once"
reset_env; PROD_REC="# a data file with comments only"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a data file without any authorization line authorizes nothing" "must appear exactly once"
reset_env; PROD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-PRODUCTION-/G2S-STAGING-/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a record written with the STAGING keys authorizes nothing here" "G2S-PRODUCTION-STATUS must appear exactly once"

echo "== the live record on development (withdrawal)"
reset_env; DEV_REC="$(record STATUS=WITHDRAWN)"; scenario "$tmp/s5"; authorized
expect_refused "refused: the authorization was withdrawn on the current tip of development" "development says 'WITHDRAWN'"
reset_env; NODEVREC=1; scenario "$tmp/s5"; authorized
expect_refused "refused: development has no production record" "development has no config/release/authorization/production.record"
reset_env; DEV_REC="$(record VERSION=1.0.9+1000099)"; scenario "$tmp/s5"; authorized
[ "$RC" -eq 0 ]; chk "a LATER development record for a newer version does not block this earlier, still authorized promotion" $? "$OUT"
reset_env; scenario "$tmp/s5b"; rm -rf "$tmp/s5b/remote.git"; authorized
expect_refused "refused (fail closed): the remote cannot be read" "could not be read from the remote"

echo "== the target and the source of the promotion"
reset_env; NEWER=1; scenario "$tmp/s6"; authorized
expect_refused "refused: the commit is no longer the tip of production (a re-run, or a newer promotion)" "not the current tip of production"
reset_env; HEADSTAGING=1; scenario "$tmp/s6"; authorized
expect_refused "refused: the commit is the tip of STAGING, not of production (a wrong target branch)" "not the current tip of production"
reset_env; SIDE=ff; scenario "$tmp/s6"; authorized
expect_refused "refused: a fast-forward of production to a staging commit is not a promotion merge (the commit is already part of staging)" "already part of staging"
reset_env; SIDE=dev; scenario "$tmp/s6"; authorized
expect_refused "refused: the merged side came from development, not from staging (a wrong source branch)" "not an ancestor of the current staging"
reset_env; EVIL=1; scenario "$tmp/s6"; authorized
expect_refused "refused: the merge itself changed application content" "differs from the merged staging side"

echo "== the accepted staging delivery and the identical content (DP-02, option A)"
reset_env; CONTENT_DRIFT=1; scenario "$tmp/s7"; authorized
expect_refused "refused: application content changed after the accepted staging delivery (a newer content has no accepted delivery)" "differs from the accepted staging delivery"
reset_env; PUBBUMP=1; scenario "$tmp/s7"; authorized
expect_refused "refused: pubspec.yaml edited to carry a number is a content difference, so a number is never recorded there" "differs from the accepted staging delivery"
reset_env; ASSET_DRIFT=1; scenario "$tmp/s7"; authorized
expect_refused "refused: a bundled Flutter asset (assets/) changed after the accepted staging delivery (application content outside the older path list)" "differs from the accepted staging delivery"
printf '%s\n' "$OUT" | grep -F "(lib ios flutter_plugin pubspec.yaml pubspec.lock config/build android assets)" >/dev/null; chk "and the compared paths named in the refusal include assets" $?
reset_env; STG_REC="$(strec WITHDRAWN "$VERSION" "$STAGE_BUNDLE")"; scenario "$tmp/s7"; authorized
expect_refused "refused: the named commit was not an AUTHORIZED staging delivery (its staging record says WITHDRAWN)" "was not an authorized staging delivery"
reset_env; STG_REC="$(strec AUTHORIZED "$VERSION" "$BUNDLE")"; scenario "$tmp/s7"; authorized
expect_refused "refused: the named commit's staging record is not for the staging application" "was not an authorized staging delivery"
reset_env; STG_REC="-"; scenario "$tmp/s7"; authorized
expect_refused "refused: the named commit has no staging record at all" "has no config/release/authorization/staging.record"
reset_env; STG_REC="$(strec AUTHORIZED 1.0.5+1000037 "$STAGE_BUNDLE")"; scenario "$tmp/s7"; authorized
expect_refused "refused: the accepted staging delivery carried another version than the one inherited" "carried '1.0.5\+1000037', not the inherited version 1.0.5\+1000036"
reset_env; PUBVER=1.0.6+1000040; STG_REC="$(strec AUTHORIZED 1.0.6+1000036 "$STAGE_BUNDLE")"; scenario "$tmp/s7"; authorized
expect_refused "refused: pubspec.yaml is at another version name than the inherited build" "is at version 1.0.6, the inherited build is of 1.0.5"
reset_env; PUBVER=1.0.5+1000040; scenario "$tmp/s7"; authorized
expect_refused "refused: pubspec.yaml declares a number above the inherited one (numbers are never lowered)" "declares build 1000040, above the inherited build 1000036"
reset_env; PUBVER=1.0.5+1000036; scenario "$tmp/s7"; authorized
[ "$RC" -eq 0 ]; chk "a floor equal to the inherited number is accepted" $? "$OUT"
reset_env; with_record "$(record VERSION=1.0.5+1000037)"; STG_REC="$(strec AUTHORIZED 1.0.5+1000037 "$STAGE_BUNDLE")"; scenario "$tmp/s7"; authorized
[ "$RC" -eq 0 ]; chk "a build number ABOVE the floor in pubspec.yaml is inherited without editing pubspec.yaml; nothing is allocated" $? "$OUT"

echo "== the identity is a constant of the gate, not of the record or the caller"
reset_env; scenario "$tmp/s8"
OUT="$(bash "$GATE" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$STAGE_BUNDLE" --team-id "$TEAM" --tools-root "$TOOLS" --repo "$REPO" 2>&1)"; RC=$?
expect_refused "refused: the workflow cannot hand the gate the staging bundle ID" "only com.app.cadenabitcoin"
printf '%s\n' "$OUT" | grep -F 'the staging bundle ID can never be authorized by this gate' >/dev/null; chk "and the staging bundle ID is named as never authorizable" $?
reset_env; with_record "$(record BUNDLE-ID=$STAGE_BUNDLE APP-APPLE-ID=$STAGE_APPLE_ID)"; scenario "$tmp/s8"; authorized
expect_refused "refused: a record that names the staging bundle and application cannot make a production build go there" "STAGING application"
OUT="$(bash "$GATE" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id ZZZZZZZZZZ --tools-root "$TOOLS" --repo "$REPO" 2>&1)"; RC=$?
expect_refused "refused: a team the record does not name" "G2S-PRODUCTION-TEAM-ID is"

echo "== attempts to bypass the production gate"
use_tools "$tmp/tU"
reset_env; with_record "$(record ACCEPTANCE=-)"; scenario "$tmp/b1"
OUT="$(ACCEPTANCE=https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-1 ACCEPTANCE_POLICY=ESTABLISHED bash "$GATE" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$TOOLS" --repo "$REPO" 2>&1)"; RC=$?
expect_refused "an exported ACCEPTANCE or ACCEPTANCE_POLICY does not stand in for the acceptance line of the record" "G2S-PRODUCTION-ACCEPTANCE must appear exactly once"
for a in "--acceptance-policy ESTABLISHED" "--acceptance https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-1" "--skip-policy" "--force" "--allow-unaccepted"; do
  OUT="$(bash "$GATE" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$TOOLS" --repo "$REPO" $a 2>&1)"; RC=$?
  [ "$RC" -eq 2 ]; chk "an option that would bypass the gate ('$a') is a usage error (exit 2), not an authorization" $?
done
# A tree without the workflow it binds cannot run at all: a usage error (exit 2), never an authorization.
mk_tools "$tmp/tP" 0; use_tools "$tmp/tP"
reset_env; scenario "$tmp/b3"; OUT="$(bash "$GATE" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$TOOLS" --repo "$REPO" 2>&1)"; RC=$?
[ "$RC" -eq 2 ] && printf '%s\n' "$OUT" | grep -F 'ios-production-delivery.yml is not readable' >/dev/null; chk "a tree WITHOUT the workflow it binds is a usage error (exit 2): removing the workflow alone authorizes nothing" $?
never_authorized; chk "and prints no authorization" $?
use_tools "$tmp/tT"
reset_env; scenario "$tmp/b4"
sed -i '/^G2S-PRODUCTION-TOOL-BLOBS:/d' "$RECFILE"; authorized
expect_refused "a record edited after the fact to drop the binding is refused" "G2S-PRODUCTION-TOOL-BLOBS must appear exactly once"
reset_env; scenario "$tmp/b5"
sed -i '/^G2S-PRODUCTION-ACCEPTANCE:/d' "$RECFILE"; authorized
expect_refused "a record edited after the fact to drop the acceptance is refused" "G2S-PRODUCTION-ACCEPTANCE must appear exactly once"
ps="$(sed -n 's/^CONTENT_PATHS="\(.*\)"$/\1/p' "$realgate")"; ss="$(sed -n 's/^CONTENT_PATHS="\(.*\)"$/\1/p' "$root/tool/check_staging_authorization.sh")"
[ "$ps" = "$ss assets" ]; chk "STATIC: the compared paths are the staging gate's list plus assets (the staging gate and the legacy workflow are unchanged: FQ-07 records the difference)" $? "production '$ps', staging '$ss'"
! grep -q 'ACCEPTANCE_POLICY' "$realgate"; chk "STATIC: the gate has no policy switch any more (the acceptance is a required line of the record, not a constant)" $?
! grep -vE '^[[:space:]]*#' "$realgate" | grep -E '\$\{?(ACCEPTANCE|RECOVERY|SKIP|FORCE|ALLOW|BYPASS)[A-Z_]*:-' >/dev/null; chk "STATIC: no executable line takes a default for the acceptance, the recovery or a bypass from the environment" $?
grep -vE '^[[:space:]]*#' "$realgate" | grep -E 'ACC="\$\(field_of "\$record" G2S-PRODUCTION-ACCEPTANCE\)"' >/dev/null; chk "STATIC: the acceptance is read from the record by the strict parser only" $?

echo "== usage and the helper modes"
use_tools "$tmp/tT"
reset_env; scenario "$tmp/s9"
bash "$GATE" --record "$RECFILE" --head notasha --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$TOOLS" --repo "$REPO" >/dev/null 2>&1; [ $? -eq 2 ]; chk "a malformed --head is a usage error (exit 2), not an authorization" $?
bash "$GATE" --record "$RECFILE" --head "$HEAD_SHA" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$TOOLS" --repo "$REPO" >/dev/null 2>&1; [ $? -eq 2 ]; chk "a missing --remote is a usage error" $?
bash "$GATE" --bogus >/dev/null 2>&1; [ $? -eq 2 ]; chk "an unknown argument is a usage error" $?
bash "$GATE" --print-expected --tools-root "$tmp/nonexistent" >/dev/null 2>&1; [ $? -eq 2 ]; chk "a --tools-root without tool/ is a usage error" $?
[ "$(printf '%s\n' "$expected" | grep -c '^G2S-PRODUCTION-\(WORKFLOW-BLOB\|GATE-BLOB\|TOOL-BLOBS\): ')" -eq 3 ]; chk "--print-expected prints the three blob lines" $?
[ "$(bash "$realgate" --print-expected --tools-root "$root" | sed -n 's/^G2S-PRODUCTION-WORKFLOW-BLOB: //p')" = "$(git hash-object "$root/.github/workflows/ios-production-delivery.yml")" ]; chk "--print-expected on the real tree prints the blob of the production delivery workflow" $?
bash "$realgate" --print-expected --tools-root "$root" | grep -F 'G2S-PRODUCTION-TOOL-BLOBS: ' | grep -F MISSING >/dev/null; [ $? -ne 0 ]; chk "--print-expected on the real tree binds every tool, the inheritance tool included (none is MISSING)" $?
v="$(bash "$GATE" --print-field G2S-PRODUCTION-VERSION --record "$RECFILE" --tools-root "$TOOLS")"; [ "$v" = "$VERSION" ]; chk "--print-field reads one effective line ($v)" $?
bash "$GATE" --print-field G2S-STAGING-VERSION --record "$RECFILE" --tools-root "$TOOLS" >/dev/null 2>&1; [ $? -eq 2 ]; chk "--print-field accepts only G2S-PRODUCTION-... keys" $?

echo "== the committed data file (runtime refusal by the real gate, then schema checks)"
committed="$root/config/release/authorization/production.record"
[ -f "$committed" ]; chk "the committed production authorization data file exists" $?
st="$(bash "$realgate" --print-field G2S-PRODUCTION-STATUS --record "$committed" --tools-root "$root" 2>/dev/null)"
use_tools "$tmp/tT"
reset_env; PROD_REC="$(cat "$committed")"; DEV_REC="$PROD_REC"; scenario "$tmp/c1"; authorized
if [ "$st" = "WITHDRAWN" ]; then
  expect_refused "RUNTIME: the gate refuses the committed data file because it is WITHDRAWN (the resting state)" "G2S-PRODUCTION-STATUS is 'WITHDRAWN'"
  for k in VERSION ACCEPTED-STAGING-COMMIT CERT-SHA256 DLC-WALLET-SHA256 AUTHORIZATION ACCEPTANCE RECOVERY WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS; do
    ! grep -qE "^G2S-PRODUCTION-$k:" "$committed"; chk "SCHEMA: the withdrawn record carries no invented $k (nothing is authorized, accepted or recorded)" $?
  done
elif [ "$st" = "AUTHORIZED" ]; then
  for k in WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS; do
    a="$(bash "$realgate" --print-field "G2S-PRODUCTION-$k" --record "$committed" --tools-root "$root" 2>/dev/null)"
    [ "$a" = "$(bash "$realgate" --print-expected --tools-root "$root" | grep "^G2S-PRODUCTION-$k: " | sed "s/^G2S-PRODUCTION-$k: //")" ]; chk "an AUTHORIZED committed data file binds the current $k" $?
  done
else
  bad "the committed data file has an unknown status '${st:-none}'"
fi
KEYS="STATUS OPERATION VERSION ACCEPTED-STAGING-COMMIT BUNDLE-ID TEAM-ID APP-APPLE-ID CERT-SHA256 DLC-WALLET-SHA256 WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS AUTHORIZATION ACCEPTANCE RECOVERY"
! grep -E '^G2S-' "$committed" | grep -vE "^G2S-PRODUCTION-($(printf '%s' "$KEYS" | tr ' ' '|')): " >/dev/null; chk "SCHEMA: no other G2S line, and no key outside the 14 of the format (the recovery line is optional)" $?
! grep -vE -e '^#' -e '^G2S-PRODUCTION-[A-Z0-9-]+: .+$' -e '^$' "$committed" >/dev/null; chk "SCHEMA: the file holds only comment lines, blank lines and key lines (no prose to parse)" $?
for k in STATUS OPERATION BUNDLE-ID TEAM-ID APP-APPLE-ID; do bash "$realgate" --print-field "G2S-PRODUCTION-$k" --record "$committed" --tools-root "$root" >/dev/null 2>&1; chk "SCHEMA: $k is present exactly once for the strict parser" $?; done
[ "$(bash "$realgate" --print-field G2S-PRODUCTION-BUNDLE-ID --record "$committed" --tools-root "$root")" = "$BUNDLE" ] && [ "$(bash "$realgate" --print-field G2S-PRODUCTION-APP-APPLE-ID --record "$committed" --tools-root "$root")" = "$PROD_APPLE_ID" ] && [ "$(bash "$realgate" --print-field G2S-PRODUCTION-TEAM-ID --record "$committed" --tools-root "$root")" = "$TEAM" ]; chk "SCHEMA: the identity lines are the production application's (bundle, Apple ID, team), not the staging one" $?
grep -vE '^[[:space:]]*#' "$realgate" | grep -F 'docs/release-records' >/dev/null; [ $? -ne 0 ]; chk "STATIC: no executable line of the gate reads a Markdown release record (no fallback)" $?

echo "== the older mechanisms are independent of the new gate (Issue #204)"
# This section used to require that the CURRENT staging workflow, staging gate and tools be byte-identical to what the committed (WITHDRAWN) staging record binds, with
# one accounted exception for the strict parser. That was an acceptance criterion of the package that introduced this gate ("it adds files; it changes none of them"),
# and it made the history of one delivery a permanent constraint on the implementation, although authorization restricts executing a release, not developing it (DEC-21).
# The security properties it stood for are carried, each by an assertion that does not depend on what an old record binds:
#   - the staging gate refuses a record whose bound blobs do not match the implementation, each binding alone, in each status: tool/test_check_staging_authorization.sh,
#     section "the authorization lifecycle";
#   - the committed staging record is consistent with the evidence of the delivery it represents: the same file, section "the committed record and the evidence";
#   - a change of a tool that BOTH gates bind invalidates both authorizations, and each gate's binding follows its files: the two assertions below;
#   - neither gate, nor the staging workflow, refers to the other gate: the STATIC assertion below.
se="$(bash "$root/tool/check_staging_authorization.sh" --print-expected --tools-root "$root")"
pe="$(bash "$realgate" --print-expected --tools-root "$root")"
shared_ok=1; shared_n=0
for t in $(printf '%s\n' "$se" | sed -n 's/^G2S-STAGING-TOOL-BLOBS: //p' | tr ',' '\n' | sed 's/=.*//'); do
  shared_n=$((shared_n + 1)); h="$(git hash-object "$root/$t")"
  printf '%s\n' "$se" | sed -n 's/^G2S-STAGING-TOOL-BLOBS: //p' | tr ',' '\n' | grep -qxF "$t=$h" || shared_ok=0
  printf '%s\n' "$pe" | sed -n 's/^G2S-PRODUCTION-TOOL-BLOBS: //p' | tr ',' '\n' | grep -qxF "$t=$h" || shared_ok=0
done
[ "$shared_n" -ge 9 ] && [ "$shared_ok" -eq 1 ]; chk "every one of the $shared_n tools the staging gate binds is also bound by this gate, each with its current blob (a change of a shared tool invalidates both authorizations)" $?
# Each gate's binding is computed from the files of the tools root: a changed byte in the staging workflow changes the staging workflow blob and nothing else of either gate's expectation.
tr_copy="$tmp/tools_changed"; rm -rf "$tr_copy"; mkdir -p "$tr_copy"; cp -a "$root/tool" "$root/.github" "$tr_copy/" 2>/dev/null
printf '# a changed byte\n' >> "$tr_copy/.github/workflows/ios-staging-delivery.yml"
se2="$(bash "$root/tool/check_staging_authorization.sh" --print-expected --tools-root "$tr_copy")"
pe2="$(bash "$tr_copy/tool/check_production_authorization.sh" --print-expected --tools-root "$tr_copy")"
[ "$(printf '%s\n' "$se2" | sed -n 's/^G2S-STAGING-WORKFLOW-BLOB: //p')" != "$(printf '%s\n' "$se" | sed -n 's/^G2S-STAGING-WORKFLOW-BLOB: //p')" ] \
  && [ "$(printf '%s\n' "$se2" | sed -n 's/^G2S-STAGING-TOOL-BLOBS: //p')" = "$(printf '%s\n' "$se" | sed -n 's/^G2S-STAGING-TOOL-BLOBS: //p')" ] \
  && [ "$pe2" = "$pe" ]; chk "the staging binding follows the staging workflow's bytes (a changed byte changes its blob only); the production expectation does not depend on it" $?
! grep -F 'check_production_authorization' "$root/tool/check_staging_authorization.sh" "$root/tool/check_signing_authorization.sh" "$root/.github/workflows/ios-staging-delivery.yml" >/dev/null; chk "neither the staging gate, the older production gate nor the staging workflow mention the new gate (it is bound by nothing that runs today)" $?
[ -f "$root/.github/workflows/ios-production-delivery.yml" ] && [ ! -e "$root/.github/workflows/ios-hosted-signing.yml" ]; chk "the production delivery workflow exists and the legacy hosted-signing workflow is retired (PRD-16)" $?
[ -x "$root/tool/production_inheritance.py" ]; chk "the production inheritance tool exists (package 2) and is executable" $?
grep -E '^TOOL_FILES=.*tool/production_inheritance.py' "$realgate" | grep -F tool/staging_inheritance.py | grep -F tool/magic.py | grep -F tool/build_manifest.py >/dev/null; chk "STATIC: the gate binds the inheritance tool and the three tools it loads (staging_inheritance, magic, build_manifest)" $?
want_blob="$(bash "$root/tool/check_signing_authorization.sh" --print-field G2S-WORKFLOW-BLOB --record "$root/docs/release-records/ios-1.0.4-1000035.md" --tools-root "$root" 2>/dev/null)"
[ -n "$want_blob" ] && [ "$want_blob" = "$(git hash-object "$root/tool/fixtures/ios-hosted-signing.before-retirement.yml.txt")" ]; chk "the frozen copy of the retired legacy workflow is byte-identical to the blob its release record still binds (the historical identity is preserved)" $?

echo
echo "check_production_authorization: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
