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

echo
echo "check_staging_authorization: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
