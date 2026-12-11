#!/usr/bin/env bash
# Tests of the automatic iOS STAGING authorization gate: tool/check_staging_authorization.sh (docs/IOS_STAGING_DELIVERY.md).
#
#   tool/test_check_staging_authorization.sh
#
# Real git, no mocks: every case builds a throwaway bare "remote" with `development` and `staging`, a working clone, and a promotion merge,
# then runs the gate exactly as the workflow does (--remote). Nothing here contacts Apple or GitHub and nothing needs a credential.
# Exit 0 only if every check passes.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
gate="$root/tool/check_staging_authorization.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/staging-gate-test.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
pass=0; failed=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { failed=$((failed + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || echo "     $2"; }
chk() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1" "${3:-}"; fi; }

TEAM="D65458CPDP"
BUNDLE="com.app.cadenabitcoin.staging"
VERSION="1.0.5+1000036"
SHA64a="$(printf 'a%.0s' $(seq 1 64))"
SHA64b="$(printf 'b%.0s' $(seq 1 64))"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

expected="$(bash "$gate" --print-expected --tools-root "$root")"
line_of() { printf '%s\n' "$expected" | grep "^$1: "; }

# A complete, valid record; the first argument is a space-separated list of KEY=VALUE overrides (KEY=- removes the line).
record() { # OVERRIDES... -> stdout
  local -A v=(
    [STATUS]=AUTHORIZED [OPERATION]=sign-verify-and-upload [VERSION]="$VERSION" [BUNDLE-ID]="$BUNDLE" [TEAM-ID]="$TEAM"
    [APP-APPLE-ID]=1234567890 [CERT-SHA256]="$SHA64a" [DLC-WALLET-SHA256]="$SHA64b"
    [AUTHORIZATION]="https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-123456789"
    [MAGIC-TAG]="" [MAGIC-COMMIT]="0123456789abcdef0123456789abcdef01234567" [MAGIC-APK-SHA256]="$SHA64b"
    [DECISION-S1]="Decided by cto on 2026-11-26" [DECISION-S2]="Decided by cto on 2026-11-26"
    [DECISION-S3]="Decided by cto on 2026-11-26" [DECISION-S4]="Decided by cto on 2026-11-26"
  )
  local kv k
  for kv in "$@"; do k="${kv%%=*}"; v[$k]="${kv#*=}"; done
  [ -n "${v[MAGIC-TAG]}" ] || v[MAGIC-TAG]="magic/${v[VERSION]}"   # the Magic build the version is inherited from
  echo "# Staging authorization (test)"
  echo
  for k in STATUS OPERATION VERSION MAGIC-TAG MAGIC-COMMIT MAGIC-APK-SHA256 BUNDLE-ID TEAM-ID APP-APPLE-ID CERT-SHA256 DLC-WALLET-SHA256 AUTHORIZATION DECISION-S1 DECISION-S2 DECISION-S3 DECISION-S4; do
    [ "${v[$k]}" = "-" ] || echo "G2S-STAGING-$k: ${v[$k]}"
  done
  line_of G2S-STAGING-WORKFLOW-BLOB; line_of G2S-STAGING-GATE-BLOB; line_of G2S-STAGING-TOOL-BLOBS
}

# One scenario: a remote with development and staging, and a promotion merge.
#   HEAD_REC  record that the promotion carries (default: a valid one)
#   DEV_REC   record on the CURRENT tip of development, committed after the merge (default: the same valid one)
#   SIDE      dev  (default): the merged side is part of development;  off: it is not
#   EVIL      1: the merge commit changes application content
#   FF        1: staging is fast-forwarded instead of merged
#   NEWER     1: another commit lands on staging after the merge
#   PUBVER    pubspec version of the promoted commit
#   NODEVREC  1: development has no record at all (at the data-file path)
#   HEAD_REC  - : the promoted commit carries no data file at all
#   LEGACY_REC  a file at the FORMER Markdown record path, carried by the promotion (and so by development)
#   DEV_LEGACY_REC  what the CURRENT tip of development has at the former path, committed after the merge ('-' removes the file): the mixed layout, a promotion that carries a legacy record while development has migrated
scenario() { # DIR -> sets HEAD_SHA, REPO, REMOTE, RECFILE
  local d="$1" br
  rm -rf "$d"; mkdir -p "$d"
  REMOTE="$d/remote.git"; REPO="$d/w"
  git init -q --bare "$REMOTE"; git init -q "$REPO"
  ( cd "$REPO" || exit 1
    git checkout -q -b development
    git remote add origin "$REMOTE"
    mkdir -p lib config/build android ios flutter_plugin config/release/authorization
    echo a > lib/a.dart; echo x > ios/x; echo x > android/x; echo x > flutter_plugin/x; echo '{}' > config/build/staging.json
    printf 'name: signer\nversion: 1.0.4+1000035\n' > pubspec.yaml; : > pubspec.lock
    git add -A; git commit -q -m base; git branch staging
    echo b > lib/b.dart; printf 'name: signer\nversion: %s\n' "${PUBVER:-$VERSION}" > pubspec.yaml
    [ "${HEAD_REC:-}" = "-" ] || printf '%s\n' "${HEAD_REC:-$(record)}" > config/release/authorization/staging.record
    # LEGACY_REC: content of the former Markdown record path (docs/release-records/ios-staging-authorization.md), carried by the promoted commit
    [ -z "${LEGACY_REC:-}" ] || { mkdir -p docs/release-records; printf '%s\n' "$LEGACY_REC" > docs/release-records/ios-staging-authorization.md; }
    git add -A; git commit -q -m feature
    if [ "${SIDE:-dev}" = off ]; then
      git checkout -q -b offside staging; echo c > lib/c.dart; git add -A; git commit -q -m offside; git checkout -q staging
      git merge -q --no-ff offside -m "Merge pull request #2 from CadenaBitcoin/offside"
    else
      git checkout -q staging
      if [ "${FF:-0}" = 1 ]; then git merge -q --ff-only development; else git merge -q --no-ff development -m "Merge pull request #1 from CadenaBitcoin/development"; fi
    fi
    if [ "${EVIL:-0}" = 1 ]; then echo evil >> lib/a.dart; git add -A; git commit -q --amend -m "Merge pull request #1 from CadenaBitcoin/development"; fi
    git rev-parse HEAD > "$d/head"
    [ "${NEWER:-0}" != 1 ] || { echo n > docs/n.md 2>/dev/null || { mkdir -p docs; echo n > docs/n.md; }; git add -A; git commit -q -m newer; }
    git checkout -q development
    if [ "${NODEVREC:-0}" = 1 ]; then git rm -q config/release/authorization/staging.record; git commit -q -m "no record"
    elif [ -n "${DEV_REC:-}" ]; then printf '%s\n' "$DEV_REC" > config/release/authorization/staging.record; git add -A; git commit -q -m "dev record"; fi
    if [ -n "${DEV_LEGACY_REC:-}" ]; then
      if [ "$DEV_LEGACY_REC" = "-" ]; then git rm -q docs/release-records/ios-staging-authorization.md
      else printf '%s\n' "$DEV_LEGACY_REC" > docs/release-records/ios-staging-authorization.md; git add -A; fi
      git commit -q -m "dev legacy path"
    fi
    if [ "${SIDE:-dev}" != off ]; then :; fi
    git push -q origin development staging
  ) >/dev/null 2>&1
  HEAD_SHA="$(cat "$d/head")"
  # The workflow's checkout of the commit being delivered: a full clone at that commit.
  rm -rf "$d/ck"; git clone -q "$REMOTE" "$d/ck" 2>/dev/null; git -C "$d/ck" checkout -q "$HEAD_SHA" 2>/dev/null
  git -C "$d/ck" show "$HEAD_SHA:config/release/authorization/staging.record" > "$d/record.md" 2>/dev/null
  REPO="$d/ck"; RECFILE="$d/record.md"
}

run_gate() { # [extra args...]; uses REPO REMOTE RECFILE HEAD_SHA
  bash "$gate" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$root" --repo "$REPO" "$@"
}
authorized() { OUT="$(run_gate "$@" 2>&1)"; RC=$?; }
reset_env() { unset HEAD_REC DEV_REC SIDE EVIL FF NEWER PUBVER NODEVREC LEGACY_REC DEV_LEGACY_REC; }
expect_refused() { # DESCRIPTION [grep pattern of the reason]
  if [ "$RC" -eq 1 ] && { [ -z "${2:-}" ] || printf '%s\n' "$OUT" | grep -E -- "$2" >/dev/null; }; then ok "$1"; else bad "$1" "exit $RC; $(printf '%s\n' "$OUT" | grep -E 'NOT AUTHORIZED' | head -n 3 | tr '\n' ' ')"; fi
}

echo "== the happy path"
reset_env; scenario "$tmp/s1"; authorized
[ "$RC" -eq 0 ]; chk "a valid record on a reviewed merge from development, at the current tip, is AUTHORIZED" $? "$OUT"
printf '%s\n' "$OUT" | grep -F 'AUTHORIZED: automatic iOS staging delivery of 1.0.5+1000036' >/dev/null; chk "and says exactly what it authorizes" $?

echo "== the record"
for case in \
  "STATUS=WITHDRAWN|G2S-STAGING-STATUS is 'WITHDRAWN'" \
  "STATUS=authorized|G2S-STAGING-STATUS is 'authorized'" \
  "OPERATION=sign-and-verify-only|G2S-STAGING-OPERATION is" \
  "VERSION=1.0.5+1000035|above the inherited build 1000035" \
  "VERSION=1.0.4+1000035|is at version 1.0.5, the inherited build is of 1.0.4" \
  "VERSION=1.0.5|G2S-STAGING-VERSION must be X.Y.Z\+N" \
  "MAGIC-TAG=magic/1.0.5+1000035|the record must name ONE build" \
  "MAGIC-TAG=v1.0.5+1000036|must be a Magic allocation tag" \
  "MAGIC-TAG=-|G2S-STAGING-MAGIC-TAG must appear exactly once" \
  "MAGIC-COMMIT=abc123|source commit of the selected Magic APK" \
  "MAGIC-COMMIT=-|G2S-STAGING-MAGIC-COMMIT must appear exactly once" \
  "MAGIC-APK-SHA256=XYZ|SHA-256 of the selected Magic APK" \
  "MAGIC-APK-SHA256=-|G2S-STAGING-MAGIC-APK-SHA256 must appear exactly once" \
  "BUNDLE-ID=com.app.cadenabitcoin|G2S-STAGING-BUNDLE-ID is" \
  "TEAM-ID=ZZZZZZZZZZ|G2S-STAGING-TEAM-ID is" \
  "APP-APPLE-ID=6753348211|PRODUCTION application" \
  "APP-APPLE-ID=abc|numeric Apple ID" \
  "APP-APPLE-ID=-|G2S-STAGING-APP-APPLE-ID must appear exactly once" \
  "CERT-SHA256=1234|64 lower-case hex" \
  "CERT-SHA256=-|G2S-STAGING-CERT-SHA256 must appear exactly once" \
  "DLC-WALLET-SHA256=XYZ|64 lower-case hex" \
  "AUTHORIZATION=https://example.com/x|a comment on Issue #54 or #71" \
  "AUTHORIZATION=https://github.com/CadenaBitcoin/signer_app/issues/99#issuecomment-1|a comment on Issue #54 or #71" \
  "AUTHORIZATION=-|G2S-STAGING-AUTHORIZATION must appear exactly once" \
  "DECISION-S1=-|G2S-STAGING-DECISION-S1 must appear exactly once" \
  "DECISION-S2=Proposed|G2S-STAGING-DECISION-S2 must be" \
  "DECISION-S3=Decided by cto|G2S-STAGING-DECISION-S3 must be" \
  "DECISION-S4=Decided by cto on 26.11.2026|G2S-STAGING-DECISION-S4 must be" \
  ; do
  ov="${case%%|*}"; why="${case#*|}"
  reset_env; HEAD_REC="$(record "$ov")"; DEV_REC="$HEAD_REC"; scenario "$tmp/s2"; authorized
  expect_refused "refused: $ov" "$why"
done
reset_env; r="$(record)"; HEAD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-STAGING-WORKFLOW-BLOB: .*/G2S-STAGING-WORKFLOW-BLOB: 0000000000000000000000000000000000000000/')"; DEV_REC="$HEAD_REC"; scenario "$tmp/s3"; authorized
expect_refused "refused: a stale workflow blob (the implementation changed after the authorization)" "G2S-STAGING-WORKFLOW-BLOB is"
reset_env; HEAD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-STAGING-GATE-BLOB: .*/G2S-STAGING-GATE-BLOB: 0000000000000000000000000000000000000000/')"; DEV_REC="$HEAD_REC"; scenario "$tmp/s3"; authorized
expect_refused "refused: a stale gate blob" "G2S-STAGING-GATE-BLOB is"
reset_env; HEAD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-STAGING-TOOL-BLOBS: .*/G2S-STAGING-TOOL-BLOBS: tool\/verify_ipa.py=0000000000000000000000000000000000000000/')"; DEV_REC="$HEAD_REC"; scenario "$tmp/s3"; authorized
expect_refused "refused: stale tool blobs" "G2S-STAGING-TOOL-BLOBS is"

echo "== the authorization lifecycle: the record's status against the implementation binding (Issue #204)"
# What the gate decides is two independent things: the record's STATUS (is anything authorized) and whether the blobs the record binds are the files of this checkout
# (was THIS implementation authorized). Authorization restricts executing a release, not developing its implementation (DEC-21): a record that binds an earlier
# implementation is not wrong, it simply authorizes nothing now. The four combinations, each with a synthetic record, through the real gate:
#   WITHDRAWN   matching     refused (the status)
#   WITHDRAWN   mismatching  refused (the status, and the binding)
#   AUTHORIZED  mismatching  refused (the binding only)
#   AUTHORIZED  matching     potentially accepted, subject to every remaining condition
# The assertions name the reason of each refusal, so a refusal for another reason does not pass, and the reasons that must be absent are asserted absent.
mismatched() { # [KEY...]: the record on stdin with the named blob lines (default: all three) changed by one character, so they no longer name this checkout's files
  awk -v keys=" ${*:-WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS} " '
    function flip(h) { return (substr(h, 1, 1) == "f" ? "0" : "f") substr(h, 2) }
    match($0, /^G2S-STAGING-(WORKFLOW-BLOB|GATE-BLOB|TOOL-BLOBS): /) {
      k = substr($0, 13, RLENGTH - 14)
      if (index(keys, " " k " ") == 0) { print; next }
      if (k == "TOOL-BLOBS") { i = index($0, "=") } else { i = RLENGTH }   # TOOL-BLOBS: the hash of the first tool; the others: the whole value
      print substr($0, 1, i) flip(substr($0, i + 1)); next }
    { print }'
}
has() { printf '%s\n' "$OUT" | grep -F -- "$1" >/dev/null; }
no_authorization_printed() { ! printf '%s\n' "$OUT" | grep -E '^AUTHORIZED: ' >/dev/null; }
life() { # STATUS BINDING [DEV_STATUS [KEYS]]: run the gate on a synthetic record; OUT and RC hold the result
  local rec; rec="$(record "STATUS=$1")"
  # shellcheck disable=SC2086
  [ "$2" = matching ] || rec="$(printf '%s\n' "$rec" | mismatched ${4:-})"
  reset_env; HEAD_REC="$rec"; DEV_REC="$rec"
  [ -z "${3:-}" ] || DEV_REC="$(record "STATUS=$3")"
  scenario "$tmp/life"; authorized
}
BLOBREASON='NOT AUTHORIZED: G2S-STAGING-(WORKFLOW-BLOB|GATE-BLOB|TOOL-BLOBS) is'
STATUSREASON="NOT AUTHORIZED: G2S-STAGING-STATUS is"
life WITHDRAWN matching
expect_refused "WITHDRAWN + matching binding: refused, for the status" "G2S-STAGING-STATUS is 'WITHDRAWN'"
! printf '%s\n' "$OUT" | grep -E "$BLOBREASON" >/dev/null; chk "WITHDRAWN + matching binding: no blob is reported as stale (the binding is not the reason)" $?
no_authorization_printed; chk "WITHDRAWN + matching binding: no authorization is printed" $?
life WITHDRAWN mismatching
expect_refused "WITHDRAWN + mismatching binding: refused, for the status" "G2S-STAGING-STATUS is 'WITHDRAWN'"
has "G2S-STAGING-WORKFLOW-BLOB is" && has "G2S-STAGING-GATE-BLOB is" && has "G2S-STAGING-TOOL-BLOBS is"; chk "WITHDRAWN + mismatching binding: the stale binding is reported as well (the withdrawal does not depend on it)" $?
no_authorization_printed; chk "WITHDRAWN + mismatching binding: no authorization is printed" $?
life AUTHORIZED mismatching
expect_refused "AUTHORIZED + mismatching binding: refused, for the binding" "$BLOBREASON"
has "G2S-STAGING-WORKFLOW-BLOB is" && has "G2S-STAGING-GATE-BLOB is" && has "G2S-STAGING-TOOL-BLOBS is"; chk "AUTHORIZED + mismatching binding: the workflow, the gate and the tools are each reported" $?
! printf '%s\n' "$OUT" | grep -E "$STATUSREASON" >/dev/null; chk "AUTHORIZED + mismatching binding: the status is not the reason (it is AUTHORIZED)" $?
no_authorization_printed; chk "AUTHORIZED + mismatching binding: no authorization is printed" $?
for k in WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS; do
  life AUTHORIZED mismatching "" "$k"
  expect_refused "AUTHORIZED, only the $k changed by one character: refused for that binding" "G2S-STAGING-$k is"
  [ "$(printf '%s\n' "$OUT" | grep -cE "$BLOBREASON")" -eq 1 ]; chk "AUTHORIZED, only the $k changed: that is the only binding reported (each binding is enforced on its own)" $?
done
life AUTHORIZED matching
[ "$RC" -eq 0 ]; chk "AUTHORIZED + matching binding: accepted when every remaining condition holds" $? "$OUT"
has "ok: G2S-STAGING-STATUS = AUTHORIZED" && has "ok: G2S-STAGING-WORKFLOW-BLOB" && has "ok: G2S-STAGING-GATE-BLOB" && has "ok: G2S-STAGING-TOOL-BLOBS"; chk "AUTHORIZED + matching binding: the status and the three bindings are each reported as accepted" $?
life AUTHORIZED matching WITHDRAWN
expect_refused "AUTHORIZED + matching binding is not enough: refused when development has withdrawn the authorization" "development says 'WITHDRAWN'"
! printf '%s\n' "$OUT" | grep -E "$BLOBREASON" >/dev/null; chk "...and then the binding is not the reason" $?
reset_env; HEAD_REC="$(record)"; DEV_REC="$HEAD_REC"; NEWER=1; scenario "$tmp/life"; authorized
expect_refused "AUTHORIZED + matching binding is not enough: refused when the commit is no longer the tip of staging" "not the current tip of staging"

echo "== what a reader of the record sees (the parser of the production gate)"
reset_env; HEAD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-STAGING-STATUS: AUTHORIZED$/G2S-STAGING-STATUS: WITHDRAWN\n\n```\nG2S-STAGING-STATUS: AUTHORIZED\n```/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a line inside a fenced code block does not authorize" "G2S-STAGING-STATUS is 'WITHDRAWN'"
reset_env; HEAD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-STAGING-STATUS: AUTHORIZED$/<!--\nG2S-STAGING-STATUS: AUTHORIZED\n-->\nG2S-STAGING-STATUS: WITHDRAWN/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a line inside an HTML comment does not authorize" "G2S-STAGING-STATUS is 'WITHDRAWN'"
reset_env; HEAD_REC="$(printf '%s\nG2S-STAGING-STATUS: AUTHORIZED\n' "$r")"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a repeated status line is refused" "G2S-STAGING-STATUS must appear exactly once"
reset_env; HEAD_REC="$(printf '%s\n' "$r" | sed 's/^G2S-STAGING-STATUS: AUTHORIZED$/ G2S-STAGING-STATUS: AUTHORIZED/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "an indented line does not count" "G2S-STAGING-STATUS must appear exactly once"
reset_env; HEAD_REC="$(printf '%s\n' "$r" | sed 's/$/\r/')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a data file with CRLF line endings is refused" "must appear exactly once"
reset_env; HEAD_REC="$(printf '%s\nG2S-STAGING-STATUS: WITHDRAWN\n' "$r")"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "contradictory status lines (AUTHORIZED, then WITHDRAWN) are refused, not resolved by order" "G2S-STAGING-STATUS must appear exactly once"
reset_env; HEAD_REC="# a data file with comments only"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a data file without any authorization line authorizes nothing" "must appear exactly once"
reset_env; HEAD_REC="$(printf '%s\n' "$r" | grep -v '^G2S-STAGING-TOOL-BLOBS: ')"; DEV_REC="$r"; scenario "$tmp/s4"; authorized
expect_refused "a data file that lacks the implementation binding authorizes nothing" "G2S-STAGING-TOOL-BLOBS must appear exactly once"

echo "== the live record on development"
reset_env; DEV_REC="$(record STATUS=WITHDRAWN)"; scenario "$tmp/s5"; authorized
expect_refused "refused: the authorization was withdrawn on the current tip of development" "development says 'WITHDRAWN'"
reset_env; NODEVREC=1; scenario "$tmp/s5"; authorized
expect_refused "refused: development has no record" "development has no config/release/authorization/staging.record"
reset_env; DEV_REC="$(record VERSION=1.0.9+1000099)"; scenario "$tmp/s5"; authorized
[ "$RC" -eq 0 ]; chk "a LATER development record for a newer version does not block this earlier, still authorized promotion" $? "$OUT"

echo "== the source"
reset_env; NEWER=1; scenario "$tmp/s6"; authorized
expect_refused "refused: the commit is no longer the tip of staging (a re-run, or a newer promotion)" "not the current tip of staging"
reset_env; FF=1; scenario "$tmp/s6"; authorized
expect_refused "refused: a fast-forward is not a reviewed merge commit" "1 parent"
reset_env; SIDE=off; scenario "$tmp/s6"; authorized
expect_refused "refused: the merged side never was part of development" "not an ancestor of the current development"
reset_env; EVIL=1; scenario "$tmp/s6"; authorized
expect_refused "refused: the merge itself changed application content" "differs from the merged development side"
reset_env; PUBVER=1.0.6+1000040; scenario "$tmp/s6"; authorized
expect_refused "refused: pubspec.yaml is at another version name than the inherited build" "is at version 1.0.6, the inherited build is of 1.0.5"
reset_env; PUBVER=1.0.5+1000040; scenario "$tmp/s6"; authorized
expect_refused "refused: pubspec.yaml declares a number above the inherited one (numbers are never lowered)" "declares build 1000040, above the inherited build 1000036"

echo "== the inherited version (the Magic build named in the record; pubspec.yaml keeps only the floor of the sequence)"
reset_env; HEAD_REC="$(record VERSION=1.0.5+1000037)"; DEV_REC="$HEAD_REC"; scenario "$tmp/s9"; authorized
[ "$RC" -eq 0 ]; chk "a build number ABOVE the floor in pubspec.yaml (1000036) is inherited without editing pubspec.yaml" $? "$OUT"
printf '%s\n' "$OUT" | grep -F 'delivery of 1.0.5+1000037 (inherited from the Magic build named in the record)' >/dev/null; chk "and the gate says which version it authorizes" $?
reset_env; PUBVER=1.0.5+1000030; scenario "$tmp/s9"; authorized
[ "$RC" -eq 0 ]; chk "a lower floor in pubspec.yaml than the inherited number is accepted" $? "$OUT"
reset_env; scenario "$tmp/s7"
rm -rf "$tmp/s7/remote.git"; authorized
expect_refused "refused (fail closed): the remote cannot be read" "could not be read from the remote"

echo "== the identity is a constant of the gate, not of the record or the caller"
reset_env; scenario "$tmp/s8"
OUT="$(bash "$gate" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id com.app.cadenabitcoin --team-id "$TEAM" --tools-root "$root" --repo "$REPO" 2>&1)"; RC=$?
expect_refused "refused: the workflow cannot hand the gate the production bundle ID" "only com.app.cadenabitcoin.staging"
reset_env; HEAD_REC="$(record BUNDLE-ID=com.app.cadenabitcoin APP-APPLE-ID=6753348211)"; DEV_REC="$HEAD_REC"; scenario "$tmp/s8"; authorized
expect_refused "refused: a record that names the production bundle and application cannot make a staging build go there" "PRODUCTION application"

echo "== the legacy hosted-signing workflow is not needed (the strict parser reads records without it; Issue #171, step P9)"
nowf="$tmp/tools_nowf"; rm -rf "$nowf"; mkdir -p "$nowf/tool" "$nowf/.github/workflows"
cp "$root"/tool/{check_signing_authorization.sh,check_staging_authorization.sh,build_manifest.py,ipa_inspect.py,magic.py,staging_inheritance.py,validate_handover_archive.py,verify_artifact.sh,verify_build_config.sh,verify_ipa.py} "$nowf/tool/"
cp "$root/.github/workflows/ios-staging-delivery.yml" "$nowf/.github/workflows/"
[ ! -e "$nowf/.github/workflows/ios-hosted-signing.yml" ]; chk "the tools root of these checks holds no legacy workflow" $?
reset_env; scenario "$tmp/n1"
OUT="$(bash "$nowf/tool/check_staging_authorization.sh" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$nowf" --repo "$REPO" 2>&1)"; RC=$?
[ "$RC" -eq 0 ]; chk "the staging gate AUTHORIZES a valid promotion in a tools root without the legacy workflow" $? "$OUT"
reset_env; HEAD_REC="$(record STATUS=WITHDRAWN)"; DEV_REC="$HEAD_REC"; scenario "$tmp/n2"
OUT="$(bash "$nowf/tool/check_staging_authorization.sh" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$nowf" --repo "$REPO" 2>&1)"; RC=$?
[ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep -F "G2S-STAGING-STATUS is 'WITHDRAWN'" >/dev/null; chk "and still REFUSES a withdrawn record there, for the same reason" $?
reset_env; HEAD_REC="$(printf '%s\n' "$(record)" | sed 's/^G2S-STAGING-STATUS: AUTHORIZED$/ G2S-STAGING-STATUS: AUTHORIZED/')"; DEV_REC="$HEAD_REC"; scenario "$tmp/n3"
OUT="$(bash "$nowf/tool/check_staging_authorization.sh" --record "$RECFILE" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$nowf" --repo "$REPO" 2>&1)"; RC=$?
[ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep -F 'must appear exactly once' >/dev/null; chk "and still REFUSES a malformed record (an indented status line) there" $?
v="$(bash "$nowf/tool/check_staging_authorization.sh" --print-field G2S-STAGING-VERSION --record "$RECFILE" --tools-root "$nowf")"; [ -n "$v" ] || v="(none)"
bash "$nowf/tool/check_staging_authorization.sh" --print-field G2S-STAGING-VERSION --record "$root/config/release/authorization/staging.record" --tools-root "$nowf" >/dev/null 2>&1; chk "--print-field of the committed staging record works there, as the credential tool uses it" $?

echo "== usage and the helper modes"
reset_env; scenario "$tmp/s9"
bash "$gate" --record "$RECFILE" --head notasha --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$root" --repo "$REPO" >/dev/null 2>&1; [ $? -eq 2 ]; chk "a malformed --head is a usage error (exit 2), not an authorization" $?
bash "$gate" --record "$RECFILE" --head "$HEAD_SHA" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$root" --repo "$REPO" >/dev/null 2>&1; [ $? -eq 2 ]; chk "a missing --remote is a usage error" $?
bash "$gate" --bogus >/dev/null 2>&1; [ $? -eq 2 ]; chk "an unknown argument is a usage error" $?
[ "$(printf '%s\n' "$expected" | grep -c '^G2S-STAGING-\(WORKFLOW-BLOB\|GATE-BLOB\|TOOL-BLOBS\): ')" -eq 3 ]; chk "--print-expected prints the three blob lines" $?
v="$(bash "$gate" --print-field G2S-STAGING-VERSION --record "$RECFILE" --tools-root "$root")"; [ "$v" = "$VERSION" ]; chk "--print-field reads one effective line ($v)" $?
bash "$gate" --print-field G2S-VERSION --record "$RECFILE" --tools-root "$root" >/dev/null 2>&1; [ $? -eq 2 ]; chk "--print-field accepts only G2S-STAGING-... keys" $?

echo "== the former Markdown record is not an authorization source (runtime: the gate itself)"
NARR="$root/docs/release-records/ios-staging-authorization.md"
FULL_LEGACY="$(record)"   # a complete, valid AUTHORIZED record, placed where the gate used to read it
reset_env; LEGACY_REC="$FULL_LEGACY"; HEAD_REC="$(record STATUS=WITHDRAWN)"; DEV_REC="$HEAD_REC"; scenario "$tmp/l1"; authorized
expect_refused "refused: an AUTHORIZED record at the former path does not override a WITHDRAWN data file" "G2S-STAGING-STATUS is 'WITHDRAWN'"
reset_env; LEGACY_REC="$FULL_LEGACY"; HEAD_REC="-"; NODEVREC=1; scenario "$tmp/l2"; authorized
expect_refused "refused: the promoted commit has no data file; an AUTHORIZED former record is no substitute" "G2S-STAGING-STATUS must appear exactly once"
printf '%s\n' "$OUT" | grep -F "development has no config/release/authorization/staging.record" >/dev/null; chk "and development, which also carries the former AUTHORIZED record, is refused for having no data file" $?
reset_env; LEGACY_REC="$FULL_LEGACY"; DEV_REC="$(record STATUS=WITHDRAWN)"; scenario "$tmp/l3"; authorized
expect_refused "refused: the withdrawal in the data file on development stops a promotion although the former record on development says AUTHORIZED" "development says 'WITHDRAWN'"
reset_env; LEGACY_REC="$FULL_LEGACY"; NODEVREC=1; scenario "$tmp/l4"; authorized
expect_refused "refused: the data file was removed on development; the former AUTHORIZED record is not a fallback" "development has no config/release/authorization/staging.record"

echo "== the same layout, seen by the gate as it was before step P2 (a frozen copy of the old gate)"
OLDGATE="$root/tool/fixtures/staging-gate-before-p2.txt"
[ "$(git hash-object "$OLDGATE")" = "46483dff8204a2cbfb98d6c2b670cedd4242d049" ]; chk "the fixture is byte-for-byte the pre-P2 gate (the blob the last authorization of 1.0.5+10005002 bound)" $?
old_expected="$(bash "$OLDGATE" --print-expected --tools-root "$root")"
old_line() { printf '%s\n' "$old_expected" | grep "^$1: "; }
oldrecord() { record "$@" | grep -v '^G2S-STAGING-\(WORKFLOW-BLOB\|GATE-BLOB\|TOOL-BLOBS\): '; old_line G2S-STAGING-WORKFLOW-BLOB; old_line G2S-STAGING-GATE-BLOB; old_line G2S-STAGING-TOOL-BLOBS; }
run_old() { # uses REPO REMOTE HEAD_SHA; the former path of the record, as the old workflow passed it
  OUT="$(bash "$OLDGATE" --record "$REPO/docs/release-records/ios-staging-authorization.md" --head "$HEAD_SHA" --remote "$REMOTE" --bundle-id "$BUNDLE" --team-id "$TEAM" --tools-root "$root" --repo "$REPO" 2>&1)"; RC=$?
}
# Control: the old layout (a valid AUTHORIZED record at the former path, nothing at the new one) IS authorized by the old gate, so the refusal below is due to the layout and not to a broken fixture.
reset_env; LEGACY_REC="$(oldrecord)"; HEAD_REC="-"; scenario "$tmp/o1"; run_old
[ "$RC" -eq 0 ]; chk "control: in the old layout the old gate authorizes a valid record (the fixture works)" $? "$OUT"
# The migrated layout: a valid AUTHORIZED data file, and at the former path the documentation, which holds no authorization line.
reset_env; LEGACY_REC="$(cat "$NARR")"; scenario "$tmp/o2"; run_old
[ "$RC" -eq 1 ]; chk "the old gate REFUSES the migrated layout although the data file is a valid AUTHORIZED record (exit $RC)" $? "$OUT"
printf '%s\n' "$OUT" | grep -F 'G2S-STAGING-STATUS must appear exactly once' >/dev/null && printf '%s\n' "$OUT" | grep -F 'the record on the current tip of development has no single G2S-STAGING-STATUS line' >/dev/null; chk "for the right reasons: it finds no status line at the former path, in the promoted commit or on development" $?
reset_env; LEGACY_REC="$(cat "$NARR")"; HEAD_REC="$(record STATUS=WITHDRAWN)"; DEV_REC="$HEAD_REC"; scenario "$tmp/o3"; run_old
[ "$RC" -eq 1 ]; chk "the old gate also refuses when the data file is WITHDRAWN (it can never read it)" $?
# The MIXED layout: the promoted commit carries a VALID, AUTHORIZED legacy record (the promotion was prepared before the migration), but the
# current tip of development has migrated and holds no machine-readable legacy authorization (documentation only, or no file at all).
reset_env; LEGACY_REC="$(oldrecord)"; HEAD_REC="-"; DEV_LEGACY_REC="$(cat "$NARR")"; scenario "$tmp/o4"; run_old
[ "$RC" -eq 1 ]; chk "MIXED LAYOUT: a valid legacy authorization in the promoted commit, none on the migrated development tip: the old gate refuses (fails closed)" $? "$OUT"
printf '%s\n' "$OUT" | grep -F 'ok: G2S-STAGING-STATUS = AUTHORIZED' >/dev/null && printf '%s\n' "$OUT" | grep -F 'ok: G2S-STAGING-VERSION' >/dev/null; chk "MIXED LAYOUT: the promoted commit's legacy record was itself valid and accepted (so only the migrated tip stops the delivery)" $?
printf '%s\n' "$OUT" | grep -F 'the record on the current tip of development has no single G2S-STAGING-STATUS line: nothing is authorized' >/dev/null; chk "MIXED LAYOUT: and the stated reason is the migrated development tip" $?
printf '%s\n' "$OUT" | grep -F 'AUTHORIZED: automatic iOS staging delivery' >/dev/null; [ $? -ne 0 ]; chk "MIXED LAYOUT: the gate never prints an authorization" $?
reset_env; LEGACY_REC="$(oldrecord)"; HEAD_REC="-"; DEV_LEGACY_REC="-"; scenario "$tmp/o5"; run_old
[ "$RC" -eq 1 ]; chk "MIXED LAYOUT: the same when development no longer has any file at the former path (the old gate refuses)" $?
printf '%s\n' "$OUT" | grep -F 'development has no docs/release-records/ios-staging-authorization.md: nothing is authorized' >/dev/null; chk "MIXED LAYOUT: with the stated reason that development has no record there" $?
# And the new gate in the mirror case: the promoted commit carries only a legacy record, development has the (WITHDRAWN) data file.
reset_env; LEGACY_REC="$(oldrecord)"; HEAD_REC="-"; DEV_REC="$(record STATUS=WITHDRAWN)"; scenario "$tmp/o6"; authorized
expect_refused "MIXED LAYOUT, new gate: a promoted commit with only a legacy record is refused (it has no data file)" "G2S-STAGING-STATUS must appear exactly once"

echo "== the committed data file (runtime refusal by the real gate, then schema checks)"
committed="$root/config/release/authorization/staging.record"
[ -f "$committed" ]; chk "the committed staging authorization data file exists" $?
st="$(bash "$gate" --print-field G2S-STAGING-STATUS --record "$committed" --tools-root "$root" 2>/dev/null)"
cver="$(bash "$gate" --print-field G2S-STAGING-VERSION --record "$committed" --tools-root "$root" 2>/dev/null)"
# RUNTIME: the real gate, on the real committed file, in a real promotion whose pubspec carries the file's own version.
reset_env; HEAD_REC="$(cat "$committed")"; DEV_REC="$HEAD_REC"; PUBVER="$cver"; scenario "$tmp/c1"; authorized
if [ "$st" = "WITHDRAWN" ]; then
  expect_refused "RUNTIME: the real gate refuses the committed data file because it is WITHDRAWN (the resting state)" "G2S-STAGING-STATUS is 'WITHDRAWN'"
elif [ "$st" = "AUTHORIZED" ]; then
  # An AUTHORIZED data file must bind exactly the files of this checkout, or the first delivery is refused (or, worse, unbound).
  for k in WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS; do
    a="$(bash "$gate" --print-field "G2S-STAGING-$k" --record "$committed" --tools-root "$root" 2>/dev/null)"
    [ "$a" = "$(line_of "G2S-STAGING-$k" | sed "s/^G2S-STAGING-$k: //")" ]; chk "an AUTHORIZED committed data file binds the current $k" $?
  done
else
  bad "the committed data file has an unknown status '${st:-none}'"
fi
# SCHEMA (a test-only check of the file's form; the gate's own refusals above are what is enforced at run time).
KEYS="STATUS OPERATION VERSION MAGIC-TAG MAGIC-COMMIT MAGIC-APK-SHA256 BUNDLE-ID TEAM-ID APP-APPLE-ID CERT-SHA256 DLC-WALLET-SHA256 WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS AUTHORIZATION DECISION-S1 DECISION-S2 DECISION-S3 DECISION-S4"
n_ok=0; for k in $KEYS; do bash "$gate" --print-field "G2S-STAGING-$k" --record "$committed" --tools-root "$root" >/dev/null 2>&1 && n_ok=$((n_ok + 1)); done
[ "$n_ok" -eq 19 ]; chk "SCHEMA: all 19 keys are present exactly once for the strict parser ($n_ok of 19)" $?
[ "$(grep -cE '^G2S-' "$committed")" -eq 19 ] && ! grep -E '^G2S-' "$committed" | grep -vE "^G2S-STAGING-($(printf '%s' "$KEYS" | tr ' ' '|')): " >/dev/null; chk "SCHEMA: no other G2S line, and no key outside the 19" $?
! grep -vE -e '^#' -e '^G2S-STAGING-[A-Z0-9-]+: .+$' -e '^$' "$committed" >/dev/null; chk "SCHEMA: the file holds only comment lines, blank lines and key lines (no prose to parse)" $?
{ [ "$st" = "WITHDRAWN" ] || [ "$st" = "AUTHORIZED" ]; }; chk "SCHEMA: the status is AUTHORIZED or WITHDRAWN" $?
bash "$gate" --print-field G2S-STAGING-STATUS --record "$NARR" --tools-root "$root" >/dev/null 2>&1; [ $? -eq 1 ]; chk "STATIC: the former Markdown record carries no status line for the parser (it cannot act as a record)" $?
[ "$(grep -cE '^G2S-STAGING-' "$NARR")" -eq 0 ]; chk "STATIC: the former Markdown record carries no authorization line at column 0 at all" $?
! grep -vE '^[[:space:]]*#' "$gate" | grep -F 'docs/release-records' >/dev/null; chk "STATIC: no executable line of the gate names the former record path (no fallback)" $?

echo "== the committed record and the evidence of the delivery it represents (Issue #204)"
# This replaces the former requirement that the CURRENT workflow, gate and tools stay byte-identical to what the committed record binds. That requirement made the
# history of one delivery a permanent constraint on the implementation: after the delivery the record is WITHDRAWN, binds the implementation that delivery ran, and is
# not rewritten, while the implementation is changed through governed development (DEC-21). What can be checked about history is the record against the evidence of the
# delivery it represents, and that does not depend on the current implementation at all.
#
# The check, history_check RECORD EVIDENCE_ROOT [TOOLS_ROOT]:
#   PASS               the evidence of the delivery of the record's version exists and holds the same three blob lines as the record, and both are well-formed
#   FAIL               that evidence exists and holds other blob lines
#   FAIL (malformed)   that evidence exists but cannot be used: it, or a directory on its path, is a symbolic link, is of the wrong kind, cannot be examined or read, or is
#                      empty or malformed (a line missing or repeated, a version that is not the record's, a blob value that is not a well-formed blob identity); or the
#                      record names no version or holds a malformed blob value. Two EQUAL but malformed values are not a PASS.
#   NOT APPLICABLE     the delivery evidence (delivery/source.txt) for the record's version is genuinely ABSENT: the path does not exist in a directory that could be
#                      examined. The record then represents no completed delivery with evidence, so nothing is compared. This never fails: a withdrawal needs no
#                      evidence, and no close-out requirement is created by this check. Only absence is NOT APPLICABLE; anything that exists or cannot be examined is not.
# Equal blob lines establish that the record and the evidence are CONSISTENT with each other. They do not establish authenticity or provenance: those rest on the Git
# history of both files, on repository governance (review and branch rules) and on the release evidence mechanisms (the evidence checksums and the retained run records).
# Nothing here names a version: the evidence set is derived from the record's own G2S-STAGING-VERSION, so a later authorization, delivery or withdrawal needs no edit.
# The check reads the record and the evidence only. TOOLS_ROOT (default: this checkout) is needed for nothing but the strict record parser; the result does not depend on it.
#
# The shape of a blob identity is the gate's own (its RE_SHA for the workflow and the gate, the "tool/<name>=<40 hex>" list of --print-expected for the tools); the gate
# is a script, not a library, so the two patterns are repeated here and a check below requires that what the gate prints satisfies them.
RE_BLOB='^[0-9a-f]{40}$'
RE_TOOLS='^tool/[A-Za-z0-9_.-]+=[0-9a-f]{40}(,tool/[A-Za-z0-9_.-]+=[0-9a-f]{40})*$'
evpath() { # EVIDENCE_ROOT COMPONENT... -> "ABSENT" (the path genuinely does not exist), "FILE" (a regular, readable file) or "BAD: <why>" (anything else, including: cannot be examined)
  python3 -I - "$@" <<'PY'
import os, stat, sys
root, parts = sys.argv[1], sys.argv[2:]
def bad(why): print("BAD: " + why); sys.exit(0)
try:
    if not stat.S_ISDIR(os.stat(root).st_mode): bad("the evidence root is not a directory")
except FileNotFoundError:
    print("ABSENT"); sys.exit(0)
except OSError as e:
    bad("the evidence root cannot be examined (%s)" % e.strerror)
cur = root
for i, name in enumerate(parts):
    cur = os.path.join(cur, name); rel = "/".join(parts[:i + 1]); last = i == len(parts) - 1
    try:
        st = os.lstat(cur)
    except FileNotFoundError:
        print("ABSENT"); sys.exit(0)          # a real directory was examined and has no such entry: genuinely absent
    except OSError as e:
        bad("%s cannot be examined (%s)" % (rel, e.strerror))   # includes a parent that is not a directory or not searchable
    if stat.S_ISLNK(st.st_mode): bad("%s is a symbolic link (evidence is regular files and directories)" % rel)
    if last and not stat.S_ISREG(st.st_mode): bad("%s is not a regular file" % rel)
    if not last and not stat.S_ISDIR(st.st_mode): bad("%s is not a directory" % rel)
try:
    with open(cur, "rb") as f: f.read(1)
except OSError as e:
    bad("%s cannot be read (%s)" % ("/".join(parts), e.strerror))
print("FILE")
PY
}
history_check() { # RECORD EVIDENCE_ROOT [TOOLS_ROOT] -> one line "PASS ...", "FAIL ...", "FAIL (malformed) ..." or "NOT APPLICABLE ..."; exit 1 only for the two FAIL results
  local rec="$1" evr="$2" tr="${3:-$root}" ver src k want have st re
  ver="$(bash "$tr/tool/check_staging_authorization.sh" --print-field G2S-STAGING-VERSION --record "$rec" --tools-root "$tr" 2>/dev/null)" || { echo "FAIL (malformed): the record has no single G2S-STAGING-VERSION line"; return 1; }
  [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]] || { echo "FAIL (malformed): G2S-STAGING-VERSION '$ver' is not X.Y.Z+N"; return 1; }
  src="staging-${ver%%+*}-${ver##*+}/delivery/source.txt"
  st="$(evpath "$evr" "staging-${ver%%+*}-${ver##*+}" delivery source.txt)"
  case "$st" in
    ABSENT) echo "NOT APPLICABLE: no delivery evidence for $ver (there is no $src); nothing is compared"; return 0 ;;
    FILE) ;;
    *) echo "FAIL (malformed): the delivery evidence for $ver cannot be used: ${st#BAD: }"; return 1 ;;
  esac
  src="$evr/$src"
  [ "$(grep -c '^inherited_version=' "$src")" -eq 1 ] && [ "$(sed -n 's/^inherited_version=//p' "$src")" = "$ver" ] \
    || { echo "FAIL (malformed): the evidence does not name $ver as its inherited version exactly once"; return 1; }
  for k in WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS; do
    re="$RE_BLOB"; [ "$k" != TOOL-BLOBS ] || re="$RE_TOOLS"
    [ "$(grep -c "^G2S-STAGING-$k: " "$src")" -eq 1 ] || { echo "FAIL (malformed): the evidence has no single G2S-STAGING-$k line"; return 1; }
    have="$(sed -n "s/^G2S-STAGING-$k: //p" "$src")"
    want="$(bash "$tr/tool/check_staging_authorization.sh" --print-field "G2S-STAGING-$k" --record "$rec" --tools-root "$tr" 2>/dev/null)" || { echo "FAIL (malformed): the record has no single G2S-STAGING-$k line"; return 1; }
    [[ "$want" =~ $re ]] || { echo "FAIL (malformed): G2S-STAGING-$k of the record is not a well-formed blob identity"; return 1; }
    [[ "$have" =~ $re ]] || { echo "FAIL (malformed): G2S-STAGING-$k of the evidence is not a well-formed blob identity"; return 1; }
    [ "$want" = "$have" ] || { echo "FAIL: G2S-STAGING-$k of the record differs from the evidence of the delivery of $ver"; return 1; }
  done
  echo "PASS: the record and the evidence of the delivery of $ver hold the same workflow, gate and tool blobs (consistency, not authenticity)"
}
mkevidence() { # EVIDENCE_ROOT RECORD [VERSION]: a delivery evidence set whose source.txt holds the record's own blob lines (the format of the real one)
  local evr="$1" rec="$2" ver="${3:-}" d
  [ -n "$ver" ] || ver="$(bash "$gate" --print-field G2S-STAGING-VERSION --record "$rec" --tools-root "$root")"
  d="$evr/staging-${ver%%+*}-${ver##*+}/delivery"; mkdir -p "$d"
  { echo "promotion_commit=0123456789abcdef0123456789abcdef01234567"; echo "inherited_version=$ver"; grep -E '^G2S-STAGING-(WORKFLOW-BLOB|GATE-BLOB|TOOL-BLOBS): ' "$rec"; echo "run=synthetic"; } > "$d/source.txt"
}
hrun() { HOUT="$(history_check "$@")"; HRC=$?; }
hexpect() { # DESCRIPTION EXPECTED-EXIT PATTERN
  if [ "$HRC" -eq "$2" ] && printf '%s\n' "$HOUT" | grep -E -- "^$3" >/dev/null; then ok "$1 ($HOUT)"; else bad "$1" "exit $HRC; $HOUT"; fi
}
hist="$tmp/hist"; rm -rf "$hist"; mkdir -p "$hist"
wd_rec="$hist/withdrawn.record"; record STATUS=WITHDRAWN > "$wd_rec"
# the four result classes
mkevidence "$hist/e1" "$wd_rec"
hrun "$wd_rec" "$hist/e1"; hexpect "PASS: the evidence of the delivery holds the record's blob lines" 0 "PASS: "
mkevidence "$hist/e2" "$wd_rec"; evf="$hist/e2/staging-1.0.5-1000036/delivery/source.txt"; mismatched GATE-BLOB < "$evf" > "$evf.new" && mv "$evf.new" "$evf"
hrun "$wd_rec" "$hist/e2"; hexpect "FAIL: the evidence holds another gate blob than the record" 1 "FAIL: G2S-STAGING-GATE-BLOB "
mkevidence "$hist/e3" "$wd_rec"; evf="$hist/e3/staging-1.0.5-1000036/delivery/source.txt"; mismatched TOOL-BLOBS < "$evf" > "$evf.new" && mv "$evf.new" "$evf"
hrun "$wd_rec" "$hist/e3"; hexpect "FAIL: the evidence holds another tool blob than the record" 1 "FAIL: G2S-STAGING-TOOL-BLOBS "
mkevidence "$hist/e4" "$wd_rec"; sed -i '/^G2S-STAGING-WORKFLOW-BLOB: /d' "$hist/e4/staging-1.0.5-1000036/delivery/source.txt"
hrun "$wd_rec" "$hist/e4"; hexpect "FAIL (malformed): a blob line is missing from the evidence" 1 "FAIL \(malformed\): .*WORKFLOW-BLOB"
mkevidence "$hist/e5" "$wd_rec"; evf="$hist/e5/staging-1.0.5-1000036/delivery/source.txt"; dup="$(grep '^G2S-STAGING-GATE-BLOB: ' "$evf")"; printf '%s\n' "$dup" >> "$evf"
hrun "$wd_rec" "$hist/e5"; hexpect "FAIL (malformed): a blob line is repeated in the evidence" 1 "FAIL \(malformed\): .*GATE-BLOB"
mkevidence "$hist/e6" "$wd_rec"; rm "$hist/e6/staging-1.0.5-1000036/delivery/source.txt"; mkdir "$hist/e6/staging-1.0.5-1000036/delivery/source.txt"
hrun "$wd_rec" "$hist/e6"; hexpect "FAIL (malformed): a directory where the evidence file should be" 1 "FAIL \(malformed\): .*not a regular file"
mkevidence "$hist/e7" "$wd_rec"; sed -i 's/^inherited_version=.*/inherited_version=1.0.5+1000037/' "$hist/e7/staging-1.0.5-1000036/delivery/source.txt"
hrun "$wd_rec" "$hist/e7"; hexpect "FAIL (malformed): the evidence names another version than the record" 1 "FAIL \(malformed\): .*inherited version"
mkevidence "$hist/e8" "$wd_rec"; : > "$hist/e8/staging-1.0.5-1000036/delivery/source.txt"
hrun "$wd_rec" "$hist/e8"; hexpect "FAIL (malformed): an empty evidence file" 1 "FAIL \(malformed\): "
printf '# no version\n' > "$hist/noversion.record"; mkdir -p "$hist/e9"
hrun "$hist/noversion.record" "$hist/e9"; hexpect "FAIL (malformed): a record without a version cannot be related to its evidence" 1 "FAIL \(malformed\): the record has no single"
mkdir -p "$hist/e10"
hrun "$wd_rec" "$hist/e10"; hexpect "NOT APPLICABLE: no evidence set exists for the record's version" 0 "NOT APPLICABLE: "
mkdir -p "$hist/e11/staging-1.0.5-1000036/inheritance"
hrun "$wd_rec" "$hist/e11"; hexpect "NOT APPLICABLE: an evidence set without delivery evidence (for example a delivery refused before the build) has nothing to compare" 0 "NOT APPLICABLE: "
# a blob value must be well-formed: two EQUAL malformed values are not a PASS (record and evidence are built from the same line, so they are identical)
setline() { # FILE KEY VALUE: replace the value of one G2S-STAGING line
  awk -v key="G2S-STAGING-$2: " -v val="$3" 'index($0, key) == 1 { print key val; next } { print }' "$1" > "$1.new" && mv "$1.new" "$1"
}
n=0
for case in "GATE-BLOB|zzz" "GATE-BLOB|ABCDEF0123456789ABCDEF0123456789ABCDEF01" "WORKFLOW-BLOB|0123" "WORKFLOW-BLOB|5151f4606ca4c38eb481c0d0a7bc26c90e944cc9 " "TOOL-BLOBS|tool/x.py=abc" "TOOL-BLOBS|tool/x.py=0000000000000000000000000000000000000000,"; do
  n=$((n + 1)); k="${case%%|*}"; v="${case#*|}"
  mal="$hist/mal$n.record"; cp "$wd_rec" "$mal"; setline "$mal" "$k" "$v"; mkevidence "$hist/em$n" "$mal"
  hrun "$mal" "$hist/em$n"; hexpect "FAIL (malformed): an identical but malformed $k ('$v') in record and evidence is not a PASS" 1 "FAIL \(malformed\): .*$k .*not a well-formed"
done
# the shapes above are the gate's own: what the gate prints satisfies them
printf '%s\n' "$expected" | sed -n 's/^G2S-STAGING-\(WORKFLOW\|GATE\)-BLOB: //p' | grep -Ec "$RE_BLOB" | grep -qx 2 \
  && [[ "$(printf '%s\n' "$expected" | sed -n 's/^G2S-STAGING-TOOL-BLOBS: //p')" =~ $RE_TOOLS ]]; chk "the blob shapes of the check accept exactly what the gate prints (--print-expected)" $?
# absent is not the same as inaccessible: only a path that genuinely does not exist is NOT APPLICABLE
ev="staging-1.0.5-1000036"
mkevidence "$hist/s1" "$wd_rec"; rm "$hist/s1/$ev/delivery/source.txt"; ln -s "$hist/s1/missing-target" "$hist/s1/$ev/delivery/source.txt"
hrun "$wd_rec" "$hist/s1"; hexpect "FAIL (malformed): a broken symbolic link in place of the evidence is not absence" 1 "FAIL \(malformed\): .*symbolic link"
mkevidence "$hist/s2" "$wd_rec"; mv "$hist/s2/$ev/delivery" "$hist/s2/real-delivery"; ln -s "$hist/s2/real-delivery" "$hist/s2/$ev/delivery"
hrun "$wd_rec" "$hist/s2"; hexpect "FAIL (malformed): a symbolic link in place of a directory on the path (even to a good evidence file) is not used" 1 "FAIL \(malformed\): .*symbolic link"
mkdir -p "$hist/s3"; : > "$hist/s3/$ev"
hrun "$wd_rec" "$hist/s3"; hexpect "FAIL (malformed): a file where the evidence set's directory should be is not absence" 1 "FAIL \(malformed\): .*not a directory"
mkevidence "$hist/s4" "$wd_rec"; rm -r "$hist/s4/$ev/delivery"; : > "$hist/s4/$ev/delivery"
hrun "$wd_rec" "$hist/s4"; hexpect "FAIL (malformed): a file where the delivery directory should be is not absence" 1 "FAIL \(malformed\): .*not a directory"
mkevidence "$hist/s5" "$wd_rec"; rm "$hist/s5/$ev/delivery/source.txt"; ln -s source.txt "$hist/s5/$ev/delivery/source.txt"
hrun "$wd_rec" "$hist/s5"; hexpect "FAIL (malformed): a self-referencing link (a loop) in place of the evidence is not absence" 1 "FAIL \(malformed\): .*symbolic link"
hrun "$wd_rec" "$hist/no-such-evidence-root"; hexpect "NOT APPLICABLE: a genuinely absent evidence root holds no evidence" 0 "NOT APPLICABLE: "
if [ "$(id -u)" -ne 0 ]; then
  mkevidence "$hist/p1" "$wd_rec"; chmod 000 "$hist/p1/$ev/delivery/source.txt"
  hrun "$wd_rec" "$hist/p1"; chmod 755 "$hist/p1/$ev/delivery/source.txt"; hexpect "FAIL (malformed): evidence that exists but cannot be read is not absence" 1 "FAIL \(malformed\): .*cannot be read"
  mkevidence "$hist/p2" "$wd_rec"; chmod 000 "$hist/p2/$ev"
  hrun "$wd_rec" "$hist/p2"; chmod 755 "$hist/p2/$ev"; hexpect "FAIL (malformed): an inaccessible parent directory of the evidence is not absence" 1 "FAIL \(malformed\): .*cannot be examined"
  mkevidence "$hist/p3" "$wd_rec"; chmod 000 "$hist/p3"
  hrun "$wd_rec" "$hist/p3"; chmod 755 "$hist/p3"; hexpect "FAIL (malformed): an inaccessible evidence root is not absence" 1 "FAIL \(malformed\): .*cannot be examined"
else
  echo "skip the permission cases (running as root, which ignores file permissions); the other cases above need no permission"
fi
# a withdrawal never needs evidence, and the operational gate does not read evidence at all
hrun "$wd_rec" "$hist/e10"
[ "$HRC" -eq 0 ]; chk "a record withdrawn without any evidence is not failed by the evidence check" $?
reset_env; HEAD_REC="$(cat "$wd_rec")"; DEV_REC="$HEAD_REC"; scenario "$tmp/hw"; authorized
expect_refused "and the gate refuses that withdrawn record for its status, with or without evidence" "G2S-STAGING-STATUS is 'WITHDRAWN'"
! grep -vE '^[[:space:]]*#' "$gate" | grep -F 'evidence' >/dev/null; chk "STATIC: no executable line of the gate reads evidence (the check is a test, not a requirement of authorizing or withdrawing)" $?
# the transitions of a future authorization, delivery and withdrawal, with no edit of this test
au_rec="$hist/authorized.record"; record STATUS=AUTHORIZED VERSION=1.0.7+1000050 > "$au_rec"
hrun "$au_rec" "$hist/t"; hexpect "TRANSITION: a new authorization (AUTHORIZED, no delivery yet) is NOT APPLICABLE" 0 "NOT APPLICABLE: "
wd2_rec="$hist/withdrawn2.record"; record STATUS=WITHDRAWN VERSION=1.0.7+1000050 > "$wd2_rec"
hrun "$wd2_rec" "$hist/t"; hexpect "TRANSITION: its withdrawal before any evidence exists is NOT APPLICABLE and fails nothing" 0 "NOT APPLICABLE: "
mkevidence "$hist/t" "$wd2_rec"
hrun "$wd2_rec" "$hist/t"; hexpect "TRANSITION: once the evidence of that delivery is added, the withdrawn record is checked against it" 0 "PASS: "
# a genuine implementation change: a copy of the tools root whose staging workflow and one bound tool differ from what the record binds. The record and its evidence keep
# the blobs of the delivery, so the check must give the same result as before the change.
chg="$tmp/implchg"; rm -rf "$chg"; mkdir -p "$chg"; cp -a "$root/tool" "$root/.github" "$chg/"
printf '# changed after the delivery\n' >> "$chg/.github/workflows/ios-staging-delivery.yml"; printf '# changed after the delivery\n' >> "$chg/tool/verify_ipa.py"
chg_exp="$(bash "$chg/tool/check_staging_authorization.sh" --print-expected --tools-root "$chg")"
[ "$(printf '%s\n' "$chg_exp" | sed -n 's/^G2S-STAGING-WORKFLOW-BLOB: //p')" != "$(sed -n 's/^G2S-STAGING-WORKFLOW-BLOB: //p' "$wd2_rec")" ] \
  && [ "$(printf '%s\n' "$chg_exp" | sed -n 's/^G2S-STAGING-TOOL-BLOBS: //p')" != "$(sed -n 's/^G2S-STAGING-TOOL-BLOBS: //p' "$wd2_rec")" ]; chk "the implementation really differs from what the record binds (the changed copy's workflow and tool blobs are not the record's)" $?
hrun "$wd2_rec" "$hist/t" "$chg"; hexpect "TRANSITION: after a change of the implementation, the record that keeps the blobs of its delivery is still PASS against that delivery's evidence" 0 "PASS: "
record STATUS=AUTHORIZED VERSION=1.0.8+1000060 > "$hist/next.record"
hrun "$hist/next.record" "$hist/t"; hexpect "TRANSITION: the next authorization (another version) is NOT APPLICABLE although the earlier evidence is still present" 0 "NOT APPLICABLE: "
# the real record and the real evidence of this repository (the evidence root must exist, or "absent" would hide a moved directory)
[ -d "$root/docs/release-records/evidence" ]; chk "the evidence root of this repository exists" $?
hrun "$committed" "$root/docs/release-records/evidence"
case "$HOUT" in
  PASS:*) ok "the committed staging record and the evidence of the delivery it represents: $HOUT" ;;
  "NOT APPLICABLE:"*) ok "the committed staging record has no delivery evidence to compare: $HOUT" ;;
  *) bad "the committed staging record and its delivery evidence are not consistent" "$HOUT" ;;
esac

echo
echo "check_staging_authorization: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
