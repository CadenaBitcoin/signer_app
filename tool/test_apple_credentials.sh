#!/usr/bin/env bash
# Credential-free tests of the operator tool tool/apple_credentials.py (WP-A1, docs/release-process/ch08-operator-credential-tool.adoc).
#
#   tool/test_apple_credentials.sh
#
# No real credential, no real GitHub, no network. A stand-in `gh` (tool/fixtures/apple_credentials/fake_gh.py) simulates GitHub state, and a
# pseudo-terminal driver (pty_drive.py) plays the operator. The synthetic credential values below are unique sentinels: after every case they
# are searched for in the tool's output, in the stand-in's argument log and in every file the run created. Readiness is checked against REAL git
# repositories built from the committed gate and record, so the existing gate interfaces (--print-expected, --print-field) are exercised for real.
# These tests prove the behavior of the LOCAL tool only. They say nothing about GitHub-hosted workflow cancellation (FQ-14), about what GitHub
# does with a secret after an ambiguous upload, or about Apple. Exit 0 only if every check passes.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# One real interpreter, resolved once: a version-manager shim would add a fraction of a second to every one of the hundreds of processes below.
PY="$(python3 -I -c 'import sys; print(sys.executable)')"
python3() { "$PY" "$@"; }
tool="$root/tool/apple_credentials.py"
fx="$root/tool/fixtures/apple_credentials"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/apple-credentials-test.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
pass=0; failed=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { failed=$((failed + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || echo "     $2"; }
chk() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1" "${3:-}"; fi; }
chkrc() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1" "exit status was $RC, expected $2"; fi; }

export PYTHONDONTWRITEBYTECODE=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

REPO=CadenaBitcoin/signer_app
STG=ios-hosted-signing-stg
PRD=ios-hosted-signing
P8=APPLE_API_KEY_P8; KID=APPLE_API_KEY_ID; ISS=APPLE_API_ISSUER_ID
# Synthetic sentinels. They are valid in SHAPE (the tool checks shapes) and unmistakable in any output.
S_P8A="SYNTHETICP8BODYAAAA1234567890abcdef"; S_P8B="SYNTHETICP8BODYBBBB0987654321fedcba"
S_KID="SYNTH0KEY1"; S_ISS="5ec7e700-0000-4000-8000-5ec7e7000001"
SENTINELS=("$S_P8A" "$S_P8B" "$S_KID" "$S_ISS" "BADKEYID-SENTINEL" "NOT-A-PEM-SENTINEL")

mkdir -p "$tmp/bin" "$tmp/secrets" "$tmp/out" "$tmp/repos" "$tmp/tmpdir"; export TMPDIR="$tmp/tmpdir"
printf '#!/bin/sh\nexec "%s" -I "%s/fake_gh.py" "$@"\n' "$PY" "$fx" > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
export FAKE_GH_STATE="$tmp/state.json" FAKE_GH_LOG="$tmp/log"
: > "$tmp/all.log"
printf -- '-----BEGIN PRIVATE KEY-----\n%s\n%s\n-----END PRIVATE KEY-----\n' "$S_P8A" "$S_P8B" > "$tmp/secrets/AuthKey_$S_KID.p8"
printf '%s\n' "$S_KID" > "$tmp/secrets/key_id"; printf '%s\n' "$S_ISS" > "$tmp/secrets/issuer_id"
chmod 600 "$tmp/secrets"/*
P8FILE="$tmp/secrets/AuthKey_$S_KID.p8"; KIDFILE="$tmp/secrets/key_id"; ISSFILE="$tmp/secrets/issuer_id"
sha_of() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
want_p8="$(sha_of "$(printf -- '-----BEGIN PRIVATE KEY-----\n%s\n%s\n-----END PRIVATE KEY-----' "$S_P8A" "$S_P8B")")"
want_kid="$(sha_of "$S_KID")"; want_iss="$(sha_of "$S_ISS")"

# ------------------------------------------------------------------ the repositories that stand for the promoted commit
# SYNTHETIC AUTHORIZATION DATA. Everything a fixture says about the delivery (version, Magic tag and source, APK digest, decision comment, status, pubspec floor, certificate and
# identities) is fixed here and written by mkrepo. NOTHING is read from the real config/release/authorization/staging.record or the real pubspec.yaml, so a later authorization,
# withdrawal or new Magic selection can never change what these cases mean (the first such coupling broke the suite after PR #165, run 46277878159). What IS taken from this
# checkout, on purpose, is the IMPLEMENTATION under test: the gate, its parser, the bound tools and the staging workflow (their blobs are computed from the copy in the fixture).
FX_FLOOR="1.0.5+10005002"       # pubspec.yaml of the promoted commit: the floor of the sequence
FX_VERSION="1.0.5+10005004"     # the inherited version (the Magic build the fixture record names)
FX_TAG="magic/$FX_VERSION"
FX_APK_SHA="$(printf 'a%.0s' $(seq 1 64))"
FX_COMMENT="https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-7218186057"   # the fixture's own decision comment (state of the fake gh below)
# Three commits, as on the real branches: the staging tip (one shared root: identical in every fixture), the Magic APK source (the application content that was built),
# and the promoted commit (everything else, the record, and in mode `differs` a change of the application content after the APK was built).
export GIT_AUTHOR_DATE="2026-11-29T00:00:00Z" GIT_COMMITTER_DATE="2026-11-29T00:00:00Z"
mkrepo() { # NAME MODE(authorized|withdrawn|badblob|badversion|differs|inherited10005002|badtag) -> prints the promoted commit
  local d="$tmp/repos/$1" mode="$2" magic; mkdir -p "$d/lib"
  git -C "$d" init -q -b development; echo base > "$d/README"; git -C "$d" add -A; git -C "$d" commit -q -m "staging tip"
  printf 'name: fixture\nversion: %s\n' "$FX_FLOOR" > "$d/pubspec.yaml"; echo "app" > "$d/lib/app.dart"; git -C "$d" add -A; git -C "$d" commit -q -m "magic source"
  magic="$(git -C "$d" rev-parse HEAD)"
  git -C "$root" archive HEAD tool .github/workflows | tar -x -C "$d"; mkdir -p "$d/config/release/authorization"   # the implementation only; the record is written below
  [ "$mode" != differs ] || echo "app changed after the APK was built" > "$d/lib/app.dart"
  cp "$tool" "$d/tool/apple_credentials.py"   # the checkout the tool runs from is the fixture: its gate is the one that is executed
  rm -rf "$d/tool/test_apple_credentials.sh" "$d/tool/test_apple_credentials_production.sh" "$d/tool/fixtures/apple_credentials"   # the fixtures need the tool and the gates, not the tests (whose source holds the sentinel literals)
  local exp ver; exp="$(bash "$d/tool/check_staging_authorization.sh" --print-expected --tools-root "$d")"
  # The Magic build FX_VERSION is INHERITED; pubspec.yaml of the promoted commit stays at its floor FX_FLOOR: the two differ on purpose.
  ver="$FX_VERSION"
  [ "$mode" != badversion ] || ver="9.9.9+1"
  python3 -I - "$d/config/release/authorization/staging.record" "$mode" "$ver" "$exp" "$magic" "$FX_TAG" "$FX_APK_SHA" "$FX_COMMENT" <<'PY'
import sys
path, mode, ver, exp, magic, tag, apk, comment = sys.argv[1:9]
blobs = dict(l.split(": ", 1) for l in exp.splitlines())
lines = [
    ("STATUS", "WITHDRAWN" if mode == "withdrawn" else "AUTHORIZED"),
    ("OPERATION", "sign-verify-and-upload"),
    ("VERSION", ver),
    ("MAGIC-TAG", "magic/1.0.5+10005003" if mode == "badtag" else tag),
    ("MAGIC-COMMIT", magic),
    ("MAGIC-APK-SHA256", apk),
    ("BUNDLE-ID", "com.app.cadenabitcoin.staging"),
    ("TEAM-ID", "FIXTURE001"),
    ("APP-APPLE-ID", "1000000001"),
    ("CERT-SHA256", "b" * 64),
    ("DLC-WALLET-SHA256", "c" * 64),
    ("WORKFLOW-BLOB", blobs["G2S-STAGING-WORKFLOW-BLOB"]),
    ("GATE-BLOB", blobs["G2S-STAGING-GATE-BLOB"]),
    ("TOOL-BLOBS", blobs["G2S-STAGING-TOOL-BLOBS"]),
    ("AUTHORIZATION", comment),
] + [("DECISION-S%d" % i, "Decided by CadenaWizard on 2026-01-01") for i in (1, 2, 3, 4)]
open(path, "w").write("".join("G2S-STAGING-%s: %s\n" % kv for kv in lines))
PY
  [ "$mode" != badblob ] || echo "# a later change to a bound tool" >> "$d/tool/verify_ipa.py"
  git -C "$d" add -A && git -C "$d" commit -q -m "promoted commit ($mode)" && git -C "$d" rev-parse HEAD
}
SRC_OK="$(mkrepo ok authorized)"; SRC_WD="$(mkrepo withdrawn withdrawn)"; SRC_BB="$(mkrepo badblob badblob)"; SRC_BV="$(mkrepo badversion badversion)"
SRC_DF="$(mkrepo differs differs)"; SRC_BT="$(mkrepo badtag badtag)"
TIP0="$(git -C "$tmp/repos/ok" rev-parse HEAD~2)"; MAGIC_SHA="$(git -C "$tmp/repos/ok" rev-parse HEAD~1)"; TIP1="$(printf 'c%.0s' $(seq 1 40))"
for r in ok withdrawn badblob badversion differs badtag; do [ -d "$tmp/repos/$r/.git" ] || { echo "FAIL setup: repository $r was not built"; exit 1; }; done

CUR=ok; SRC="$SRC_OK"
use() { CUR="$1"; case "$1" in ok) SRC="$SRC_OK";; withdrawn) SRC="$SRC_WD";; badblob) SRC="$SRC_BB";; badversion) SRC="$SRC_BV";; differs) SRC="$SRC_DF";; badtag) SRC="$SRC_BT";; esac; }

# ------------------------------------------------------------------ simulated GitHub state
st() { python3 -I - "$FAKE_GH_STATE" "$1" <<'PY'
import json, sys, datetime
def ago(h): return (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=h)).strftime("%Y-%m-%dT%H:%M:%SZ")
def sec(h=0.1, **kw): return dict(updated_at=ago(h), **kw)
s = json.load(open(sys.argv[1])); exec(sys.argv[2], globals()); json.dump(s, open(sys.argv[1], "w"))
PY
}
reset() { # restore the resting state: a ready promotion PR #160 of $SRC, nothing provisioned, unrelated secrets present
  cat "$FAKE_GH_LOG" >> "$tmp/all.log" 2>/dev/null; : > "$FAKE_GH_LOG"
  python3 -I - "$FAKE_GH_STATE" "$SRC" "$TIP0" "$MAGIC_SHA" <<'PY'
import json, sys, datetime
path, src, tip, magic = sys.argv[1:5]
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
def env(branch): return {"exists": True, "reviewers": 2, "admin_bypass": False, "custom": True, "protected": False, "branches": [branch], "items": {"UNRELATED_SECRET": {"updated_at": now}}}
state = {
  "login": "CadenaWizard", "repo": "CadenaBitcoin/signer_app",
  "envs": {"ios-hosted-signing-stg": env("staging"), "ios-hosted-signing": env("production")},
  "repo_actions": {"UNRELATED_REPO_SECRET": {"updated_at": now}}, "repo_dependabot": {}, "org_actions": {},
  "runs": [], "refs": {"staging": tip, "development": src},
  "comments": {"7218186057": {"user": {"login": "CadenaWizard"}, "author_association": "MEMBER", "created_at": now, "updated_at": now,
                              "body": "Decision: deliver magic/1.0.5+10005004 to the staging application."}},
  "tags": {"magic/1.0.5+10005004": magic},
  "prs": {"160": {"number": 160, "state": "OPEN", "isDraft": False, "baseRefName": "staging", "headRefName": "development", "headRefOid": src,
                  "isCrossRepository": False, "reviewDecision": "APPROVED", "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", "mergedAt": None,
                  "statusCheckRollup": [{"__typename": "CheckRun", "name": "ci", "status": "COMPLETED", "conclusion": "SUCCESS"}]}},
  "faults": {}, "set_calls": 0, "pr_views": 0}
json.dump(state, open(path, "w"))
PY
}
E_STG='s["envs"]["ios-hosted-signing-stg"]'; E_PRD='s["envs"]["ios-hosted-signing"]'
provisioned() { st "${E_STG}[\"items\"].update({'$P8': sec(0.2), '$KID': sec(0.2), '$ISS': sec(0.2)})"; }

# ------------------------------------------------------------------ running the tool
OUT=""; RC=0; N=0
save_out() { N=$((N + 1)); printf '%s\n' "$OUT" > "$tmp/out/$N"; }
run() { OUT="$(cd "$tmp/repos/$CUR" && python3 -I "$tmp/repos/$CUR/tool/apple_credentials.py" "$@" </dev/null 2>&1)"; RC=$?; save_out; }
tty() { # SENDS(space separated, may be empty) -- tool arguments. A prompt is answered by the next send.
  local -a sends=(); while [ "$1" != "--" ]; do sends+=(--send "$1"); shift; done; shift
  OUT="$(cd "$tmp/repos/$CUR" && python3 -I "$fx/pty_drive.py" "${sends[@]}" -- "$PY" -I "$tmp/repos/$CUR/tool/apple_credentials.py" "$@" 2>&1)"; RC=$?; save_out
}
tty_sig() { # SIGNAME AFTER ON_TEXT SENDS... -- tool arguments: the signal is delivered AFTER seconds after ON_TEXT appeared in the output
  local sig="$1" after="$2" on="$3"; shift 3; local -a sends=(); while [ "$1" != "--" ]; do sends+=(--send "$1"); shift; done; shift
  OUT="$(cd "$tmp/repos/$CUR" && python3 -I "$fx/pty_drive.py" "${sends[@]}" --signal "$sig" --signal-after "$after" --signal-on "$on" -- "$PY" -I "$tmp/repos/$CUR/tool/apple_credentials.py" "$@" 2>&1)"; RC=$?; save_out
}
calls() { # number of logged gh invocations whose argv starts with the given words
  python3 -I - "$FAKE_GH_LOG" "$@" <<'PY'
import json, sys
words = sys.argv[2:]; n = 0
for line in open(sys.argv[1]):
    if json.loads(line)["argv"][:len(words)] == words: n += 1
print(n)
PY
}
deleted() { python3 -I - "$FAKE_GH_LOG" <<'PY'
import json, sys
print(",".join(json.loads(l)["argv"][2] for l in open(sys.argv[1]) if json.loads(l)["argv"][:2] == ["secret", "delete"]))
PY
}
secrets_in() { python3 -I - "$FAKE_GH_STATE" "$1" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); print(",".join(sorted(eval(sys.argv[2]))))
PY
}
has() { grep -qF -- "$1" <<<"$OUT"; }
rc_is() { [ "$RC" -eq "$1" ]; }
writes() { echo $(( $(calls secret set) + $(calls secret delete) )); }

# =============================================================================================================================================
echo "== usage, explicit environment and repository, no defaults"
reset; use ok
run;                                                      chkrc "no command: usage error (2)" 2
run check-promotion --pr 160;                             chkrc "check-promotion without --env is refused (2): there is no default environment" 2
run check-promotion --env nowhere --pr 160;               chkrc "an unknown environment is refused (2)" 2
run provision --env staging --pr 160 --dry-run;           chkrc "provision without --repo is refused (13): the repository is never assumed for a change" 13
run provision --env staging --repo someone/else --pr 160 --dry-run; chkrc "provision for another repository is refused (13)" 13
run cleanup --env staging --repo someone/else --dry-run;  chkrc "cleanup for another repository is refused (13)" 13
run provision --env staging --repo $REPO --pr 160 --p8 "$S_P8A";   a=$RC; ! has "$S_P8A"; b=$?
[ "$a" -eq 2 ] && [ "$b" -eq 0 ];                         chk "an abbreviated or unknown option is refused (2) and its value is not echoed" $?
run cleanup --env staging --repo $REPO --force;           chkrc "there is no --force option (2)" 2
run provision --env staging --repo $REPO --pr 160 --yes;  chkrc "there is no --yes option (2)" 2
[ "$(calls secret set)" -eq 0 ] && [ "$(writes)" -eq 0 ]; chk "none of these reached GitHub with a write" $?

echo "== status"
reset; run status
rc_is 0 && has "none of the three names" && has "EXPOSURE: none" && has "Organization Dependabot secrets are outside"; chk "status at rest: nothing present, no exposure, org Dependabot scope declared out of scope (0)" $?
has "ios-hosted-signing-stg" && has "2 required reviewer" && has "deployment branches ['staging']"; chk "status reports observed environment protection" $?
reset; st "${E_STG}[\"items\"].update({'$P8': sec(1.5)})"; run status
rc_is 0 && has "PRESENT" && has "EXPOSURE: began" && has "elapsed 1h"; chk "status shows presence, start time and elapsed exposure (0)" $?
reset; st "${E_STG}[\"items\"].update({'$P8': sec(5)})"; run status
rc_is 11 && has "LIMIT EXCEEDED"; chk "status past the 4-hour operator limit says so (11)" $?
reset; st "s['runs'].append({'id': 77, 'status': 'waiting', 'path': '.github/workflows/ios-staging-delivery.yml', 'html_url': 'https://example.invalid/run/77'})"; run status
rc_is 0 && has "RUNNING" && has "gh run cancel" && has "never cancels"; chk "status lists a waiting run and only PRINTS the cancel command" $?
[ "$(calls run)" -eq 0 ]; chk "no 'gh run' command was ever executed" $?
reset; st "s['faults']['forbidden'] = ['organization-secrets']"; run status
rc_is 12 && has "NOT INSPECTED" && has "NOT absence"; chk "status with an uninspectable scope: 12, 'not inspected' is not absence" $?
reset; run status --repo someone/else;                    chkrc "status for another repository is refused (13)" 13

echo "== check-promotion"
reset; use ok; run check-promotion --env staging --pr 160
rc_is 0 && has "RESULT: READY (automatic conditions only)" && has "NOT the authorization gate" && has "BINDING: env=staging pr=160 source=$SRC target=$TIP0"; chk "an approved, authorized, unchanged promotion is READY (automatic only), bound to full source and target commits" $?
has "MANUAL PREREQUISITES" && has "MANUAL 1" && has "MANUAL 2" && has "MANUAL 3" && has "AUTOMATICALLY VERIFIED"; chk "manual prerequisites are listed apart from the automatic ones" $?
has "bound implementation identity WORKFLOW-BLOB matches the files at the source commit" && has "record version 1.0.5+10005004 is INHERITED from the Magic build"; chk "the gate interfaces were really exercised (bound blobs and the inherited version)" $?
[ "$(writes)" -eq 0 ]; chk "check-promotion performs no write" $?
use withdrawn; reset; run check-promotion --env staging --pr 160
rc_is 10 && has "says 'WITHDRAWN'" && has "RESULT: NOT READY" && ! has "RESULT: READY"; chk "a WITHDRAWN authorization is not ready (10)" $?
use badblob; reset; run check-promotion --env staging --pr 160
rc_is 10 && has "does NOT match the files at the source commit"; chk "a changed bound implementation file is detected (10)" $?
use badversion; reset; run check-promotion --env staging --pr 160
rc_is 10 && has "another version name than pubspec.yaml"; chk "a record version of another version name than pubspec.yaml is detected (10)" $?
use ok; reset; run check-promotion --env staging --pr 160
has "pubspec.yaml at the source commit (1.0.5+10005002) is its floor" && grep -q "^version: 1.0.5+10005002" "$tmp/repos/ok/pubspec.yaml" && grep -q "^G2S-STAGING-VERSION: 1.0.5+10005004" "$tmp/repos/ok/config/release/authorization/staging.record"
chk "M5: an AUTHORIZED promotion whose pubspec.yaml is 1.0.5+10005002 and whose selected Magic build is 1.0.5+10005004 is READY (inheritance, not equality)" $?
has "the record names ONE Magic build, magic/1.0.5+10005004" && has "points at the recorded APK source commit" && has "is IDENTICAL to the promoted commit" && has "written decision 7218186057: author CadenaWizard (MEMBER; designated: CadenaWizard), unedited, names the whole tag" \
  && has "of 1.0.5+10005004: the version is not consumed" ; chk "...with the Magic tag, the allocation, an identical source, the designated unedited decision and the unconsumed version all shown" $?
reset; run provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file /nonexistent/never-read --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
! has "another version name" && ! has "is NOT READY"; chk "provision readiness evaluates the same inherited-version relation (no equality refusal)" $?
reset; provisioned; run verify --env staging --expect present --pr 160 --source $SRC --target $TIP0
rc_is 0 && has "RESULT: PRESENT" && has "is its floor" && has "The promotion is unchanged since it was checked"; chk "verify readiness supports the inheritance too (exit 0)" $?
use differs; reset; run check-promotion --env staging --pr 160
rc_is 0 && has "SOURCE DISCREPANCY (reported, not a refusal" && has "differs from the promoted commit" && has "M lib/app.dart" && has "does NOT show that the promoted source was tested on Android" && has "RESULT: READY"
chk "M5: a Magic APK source that differs from the promoted source is shown to the CTO BEFORE promotion, as information (still READY, never a refusal)" $?
use badtag; reset; run check-promotion --env staging --pr 160
rc_is 10 && has "is not magic/1.0.5+10005004"; chk "a Magic tag that is not the inherited version's is refused (10)" $?
use ok
for cs in "tag moved|s['tags']['magic/1.0.5+10005004']='$TIP1'|points at $TIP1" "tag missing|s['tags']={}|cannot be read" \
          "decision by another maintainer|s['comments']['7218186057']['user']['login']='sziller'|designated: CadenaWizard), unedited" \
          "decision edited|s['comments']['7218186057']['updated_at']='2030-01-01T00:00:00Z'|EDITED after it was written" \
          "decision names another build|s['comments']['7218186057']['body']='deliver magic/1.0.5+10005003'|does NOT name the tag" \
          "decision names a longer number|s['comments']['7218186057']['body']='deliver magic/1.0.5+100050045'|does NOT name the tag" \
          "decision by an outsider|s['comments']['7218186057']['author_association']='NONE'|(NONE; designated"; do
  IFS='|' read -r what code expect <<<"$cs"
  reset; st "$code"; run check-promotion --env staging --pr 160
  has "$expect" && ! rc_is 0 && ! has "RESULT: READY"; chk "M5 readiness: $what is not ready" $?
done
for a in COLLABORATOR OWNER MEMBER; do
  CUR=ok; SRC="$SRC_OK"; reset; st "s['comments']['7218186057']['author_association']='$a'"; run check-promotion --env staging --pr 160
  rc_is 0 && has "($a; designated: CadenaWizard), unedited, names the whole tag" && has "RESULT: READY"; chk "M5 readiness: the designated account reported as $a is accepted (the workflow token reports COLLABORATOR)" $?
done
for a in COLLABORATOR OWNER MEMBER; do
  reset; st "s['comments']['7218186057']['author_association']='$a'; s['comments']['7218186057']['user']['login']='mallory'"; run check-promotion --env staging --pr 160
  has "($a; designated: CadenaWizard)" && ! has "RESULT: READY" && ! rc_is 0; chk "M5 readiness: an arbitrary $a is refused, the exact account is still required" $?
done
reset; st "s['comments']['7218186057']['author_association']='COLLABORATOR'; s['comments']['7218186057']['updated_at']='2030-01-01T00:00:00Z'"; run check-promotion --env staging --pr 160
has "EDITED after it was written" && ! has "RESULT: READY"; chk "M5 readiness: COLLABORATOR does not relax the unedited requirement" $?
# consumption: a version that already reached staging under an AUTHORIZED record is spent, whatever the outcome (the tip of staging is the first-parent line of promotions)
consumed_tip() { # STATUS VERSION -> a fixture where the staging tip already carries that record
  local d="$tmp/repos/ok" b; b="$(git -C "$d" rev-parse --abbrev-ref HEAD)"
  git -C "$d" checkout -q -b "stg$N" "$TIP0" && mkdir -p "$d/config/release/authorization" && printf 'G2S-STAGING-STATUS: %s\nG2S-STAGING-VERSION: %s\n' "$1" "$2" > "$d/config/release/authorization/staging.record" \
    && git -C "$d" add -A && git -C "$d" commit -q -m "earlier promotion" && git -C "$d" rev-parse HEAD; git -C "$d" checkout -q "$b"
}
for cs in "AUTHORIZED|1.0.5+10005004|1" "WITHDRAWN|1.0.5+10005004|0" "AUTHORIZED|1.0.5+10005002|0"; do
  IFS='|' read -r stt ver spent <<<"$cs"; CUR=ok; SRC="$SRC_OK"; reset; ctip="$(consumed_tip "$stt" "$ver")"
  st "s['refs']['staging']='$ctip'"; run check-promotion --env staging --pr 160
  if [ "$spent" = 1 ]; then rc_is 10 && has "already reached staging under an AUTHORIZED record" && has "consumed, whatever the outcome"; else rc_is 0 && has "is not consumed"; fi
  chk "consumption: an earlier $stt record of $ver on staging ($( [ "$spent" = 1 ] && echo spent || echo not spent))" $?
done
CUR=ok; SRC="$SRC_OK"
use ok
for cs in "unapproved|s['prs']['160']['reviewDecision']='REVIEW_REQUIRED'" "no review rule|s['prs']['160']['reviewDecision']=''" "merged|s['prs']['160'].update(state='MERGED', mergedAt='2026-01-01T00:00:00Z')" \
            "draft|s['prs']['160']['isDraft']=True" "wrong target|s['prs']['160']['baseRefName']='production'" "wrong source|s['prs']['160']['headRefName']='feature'" \
            "failing CI|s['prs']['160']['statusCheckRollup'][0]['conclusion']='FAILURE'" "pending CI|s['prs']['160']['statusCheckRollup'][0]['status']='IN_PROGRESS'" \
            "no CI result|s['prs']['160']['statusCheckRollup']=[]" "conflicting|s['prs']['160'].update(mergeable='CONFLICTING', mergeStateStatus='DIRTY')" \
            "fork|s['prs']['160']['isCrossRepository']=True" "head is not development tip|s['refs']['development']='$TIP1'"; do
  reset; st "${cs#*|}"; run check-promotion --env staging --pr 160
  rc_is 10 && has "RESULT: NOT READY"; chk "readiness refused (10): ${cs%%|*}" $?
done
reset; run check-promotion --env staging --pr 999;       rc_is 10 && has "cannot be read"; chk "an unknown pull request is not ready (10)" $?
reset; st "s['runs'].append({'id': 5, 'status': 'in_progress', 'path': '.github/workflows/ios-staging-delivery.yml', 'html_url': 'u'})"; run check-promotion --env staging --pr 160
rc_is 10 && has "conflicting signing-workflow run"; chk "a running delivery blocks readiness (10)" $?
reset; st "s['runs'].append({'id': 6, 'status': 'queued', 'path': '.github/workflows/ios-hosted-signing.yml', 'html_url': 'u'})"; run check-promotion --env staging --pr 160
rc_is 10; chk "a queued run of the retired hosted-signing workflow (still on staging) also blocks (10)" $?
reset; st "s['runs'].append({'id': 8, 'status': 'queued', 'path': '.github/workflows/ios-production-delivery.yml', 'html_url': 'u'})"; run check-promotion --env staging --pr 160
rc_is 10 && has "conflicting signing-workflow run"; chk "a queued run of the production delivery workflow blocks too (10)" $?
reset; st "s['runs'].append({'id': 7, 'status': 'in_progress', 'path': '.github/workflows/build-variants.yml', 'html_url': 'u'})"; run check-promotion --env staging --pr 160
rc_is 0; chk "an unrelated running workflow does not block (0)" $?
reset; st "${E_STG}[\"items\"].update({'$KID': sec()})"; run check-promotion --env staging --pr 160
rc_is 11 && has "already present"; chk "an already-present designated credential: unexpected state (11)" $?
reset; st "s['repo_actions'].update({'$ISS': sec()})"; run check-promotion --env staging --pr 160
rc_is 11 && has "repository Actions secrets"; chk "a designated name at repository scope: unexpected state (11)" $?
reset; st "${E_PRD}[\"items\"].update({'$P8': sec()})"; run check-promotion --env staging --pr 160
rc_is 11 && has "environment ios-hosted-signing (production)"; chk "a designated name in the OTHER environment: unexpected state (11)" $?
reset; st "s['org_actions'].update({'$P8': sec()})"; run check-promotion --env staging --pr 160
rc_is 11; chk "a designated name at organization Actions scope: unexpected state (11)" $?
reset; st "s['faults']['forbidden'] = ['organization-secrets']"; run check-promotion --env staging --pr 160
rc_is 12 && has "absence of the credentials is not established" && ! has "RESULT: READY"; chk "an uninspectable scope: 12, never READY, never 'absent'" $?
reset; st "s['faults']['empty'] = ['actions/secrets']"; run check-promotion --env staging --pr 160
! rc_is 0 && has "malformed answer"; chk "an empty or malformed API answer is not absence" $?
reset; st "s['faults']['truncate'] = ['environments/$STG/secrets']"; run check-promotion --env staging --pr 160
! rc_is 0 && has "incomplete answer"; chk "a truncated secret list is not absence" $?
reset; st "${E_STG}['exists'] = False"; run check-promotion --env staging --pr 160
! rc_is 0 && ! has "RESULT: READY"; chk "a missing signing environment is not ready" $?
reset; st "s['faults']['pr_forbidden'] = True"; run check-promotion --env staging --pr 160
rc_is 12 || rc_is 10; chk "pull request permission failure is a refusal (10/12), never READY" $?
! has "RESULT: READY"; chk "...and says so" $?
for cs in "no reviewers|${E_STG}['reviewers']=0" "admin bypass|${E_STG}['admin_bypass']=True" "extra branch|${E_STG}['branches']=['staging','development']" "unrestricted|${E_STG}['custom']=False"; do
  reset; st "${cs#*|}"; run check-promotion --env staging --pr 160
  rc_is 10 && has "ios-hosted-signing-stg:"; chk "environment protection differs: ${cs%%|*} (10)" $?
done
reset; st "s['comments']={}"; run check-promotion --env staging --pr 160
rc_is 10 && has "authorization comment" && has "cannot be read"; chk "an unreadable authorization comment is unverified, not satisfied (10)" $?
reset; use ok; CUR=withdrawn; run check-promotion --env staging --pr 160; CUR=ok
rc_is 10 && has "not in the checkout this tool runs from" && ! has "RESULT: READY"; chk "a source commit that is not in the checkout the tool runs from is unverified (10), not assumed" $?
reset; run check-promotion --env production --pr 160
rc_is 10 && has "target branch is 'staging' (expected 'production')" && has "source is branch 'development' of this repository (expected 'staging')" && has "RESULT: NOT READY"; chk "a STAGING promotion can never satisfy PRODUCTION readiness (the pull request, the record and the gate are the production ones) (10)" $?

echo "== readiness executes no candidate code"
mkcand() { # NAME FILE MODE -> the candidate commit. MODE commit: the candidate commit changes FILE and is NOT checked out; dirty: the checked-out FILE is changed, uncommitted
  local d="$tmp/repos/$1" file="$2" mode="$3" base; base="$(mkrepo "$1" authorized)"
  if [ "$mode" = commit ]; then
    git -C "$d" checkout -q -b candidate && sed -i "2i touch \"$tmp/EXECUTED-$1\"" "$d/$file" && git -C "$d" commit -q -am candidate
    git -C "$d" rev-parse HEAD; git -C "$d" checkout -q development
  else
    sed -i "2i touch \"$tmp/EXECUTED-$1\"" "$d/$file"; echo "$base"
  fi
}
for c in "candgate|tool/check_staging_authorization.sh|commit|the candidate's own gate" "candparser|tool/check_signing_authorization.sh|commit|the candidate's own record parser" \
         "dirtygate|tool/check_staging_authorization.sh|dirty|a locally modified gate" "dirtyparser|tool/check_signing_authorization.sh|dirty|a locally modified record parser"; do
  IFS='|' read -r name file mode what <<<"$c"
  CUR=$name; SRC="$(mkcand "$name" "$file" "$mode")"; reset
  run check-promotion --env staging --pr 160
  [ ! -e "$tmp/EXECUTED-$name" ]; a=$?
  rc_is 10 && has "will NOT execute the candidate's code" && ! has "RESULT: READY"; b=$?
  [ "$a" -eq 0 ] && [ "$b" -eq 0 ]; chk "$what is NOT executed: the tool refuses (10) before running anything, and the marker file was never created" $?
  reset; tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
  [ ! -e "$tmp/EXECUTED-$name" ] && rc_is 10 && [ "$(writes)" -eq 0 ]; chk "...and provisioning with $what is refused (10) with no write" $?
done
CUR=ok; SRC="$SRC_OK"; reset; run check-promotion --env staging --pr 160
rc_is 0 && has "no candidate file is executed"; chk "the ordinary case says which code ran: this checkout's, identical to the candidate's" $?
! grep -E "export_commit|git.*archive|cat-file.*--batch" "$tool" >/dev/null; chk "the source has no code that exports a candidate commit to disk" $?
# The one exception, stated and bounded: the production readiness runs the delivery's own inheritance check on a SIMULATED promotion commit. That function makes two temporary
# directories: a private object directory (it holds only the one commit object the simulation creates; the real objects are borrowed read-only) and the output directory of the
# inheritance tool (its own text). No candidate file is ever written there; both are removed. Nowhere else may the source make a temporary directory.
python3 -I - "$tool" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
m = re.search(r"^def inheritance_facts\(.*?(?=^def )", src, re.S | re.M)
body = m.group(0) if m else ""
outside = src.replace(body, "")
sys.exit(0 if src.count("mkdtemp") == 2 and body.count("mkdtemp") == 2 and "mkdtemp" not in outside and body.count("rmtree") == 2 else 1)
PY
chk "the only temporary directories of the source are the two of the simulated-promotion check (an object directory of one synthetic commit, and the inheritance tool's text output), both removed" $?

echo "== provision: dry run"
reset; use ok; run provision --env staging --repo $REPO --pr 160 --dry-run --p8-file /nonexistent/never-opened
rc_is 0 && has "DRY RUN" && has "No file was opened"; chk "dry run on a ready promotion reports the plan (0) and never opens the key file" $?
[ "$(writes)" -eq 0 ]; chk "dry run performs no write" $?
reset; st "s['login']='someone-else'"; run provision --env staging --repo $REPO --pr 160 --dry-run
rc_is 0 && has "A real run would be REFUSED for this account"; chk "dry run under another account says a real run would be refused" $?
use withdrawn; reset; run provision --env staging --repo $REPO --pr 160 --dry-run
rc_is 10 && has "PROVISION REFUSED"; chk "dry run on a not-ready promotion is refused (10)" $?
use ok; reset; run provision --env production --repo $REPO --pr 160 --dry-run
rc_is 10 && has "PROVISION REFUSED" && [ "$(writes)" -eq 0 ]; chk "production provisioning of a staging promotion is refused even as a dry run (10), with no write" $?

echo "== provision: refusals before anything is read or uploaded"
reset; run provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 2 && has "interactive terminal"; chk "without a terminal, provisioning is refused (2)" $?
[ "$(writes)" -eq 0 ]; chk "...and nothing was written" $?
reset; st "s['login']='someone-else'"
tty -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 12 && has "Authenticated as someone-else"; chk "the wrong GitHub account is refused (12)" $?
[ "$(writes)" -eq 0 ] && [ "$(calls pr)" -eq 0 ]; chk "...before any readiness check or write" $?
reset; st "s['faults']['user_forbidden']=True"
tty -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 12 && [ "$(writes)" -eq 0 ]; chk "an unidentifiable account is refused (12)" $?
reset; tty -- provision --env production --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "PROVISION REFUSED" && [ "$(writes)" -eq 0 ]; chk "production provisioning of a staging promotion is refused on a terminal too (10), with no write" $?
reset; tty -- provision --env staging --repo $REPO --pr 160 --p8-file "$P8FILE"
rc_is 2 && has "--source, --target"; chk "provision without the checked source and target is refused (2)" $?
use withdrawn; reset; tty -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "Nothing was uploaded. No credential was read" && [ "$(writes)" -eq 0 ]; chk "a withdrawn authorization refuses provisioning (10), no write" $?
use ok; reset; st "${E_STG}[\"items\"].update({'$P8': {'updated_at': '2026-01-01T00:00:00Z', 'sha': 'untouched'}})"
tty -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 11 && [ "$(writes)" -eq 0 ] && [ "$(python3 -I -c "import json;print(json.load(open('$FAKE_GH_STATE'))['envs']['$STG']['items']['$P8']['sha'])")" = untouched ]; chk "an existing designated credential refuses provisioning (11) and is never overwritten" $?
reset; tty -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP1 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "STALE" && [ "$(writes)" -eq 0 ]; chk "a stale TARGET commit refuses provisioning (10)" $?
reset; tty -- provision --env staging --repo $REPO --pr 160 --source $SRC_WD --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "STALE" && [ "$(writes)" -eq 0 ]; chk "a stale SOURCE commit refuses provisioning (10)" $?
reset; tty "nope" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file /nonexistent/never-read --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "Not confirmed" && [ "$(writes)" -eq 0 ]; chk "a wrong confirmation stops before any credential file is read (10)" $?
reset; tty "$PRD" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file /nonexistent/never-read --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "Not confirmed"; chk "confirming the OTHER environment's name does not confirm (10)" $?

echo "== provision: the changing world between check and upload"
reset; st "s['faults']['drift']={'after_pr_views':2,'path':['refs','staging'],'value':'$TIP1'}"
tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "changed while the values were being read" && [ "$(writes)" -eq 0 ]; chk "the target branch moving after the check, before the first upload: refused (10), nothing uploaded" $?
reset; st "s['faults']['drift']={'after_pr_views':2,'path':['refs','development'],'value':'$TIP1'}"
tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && [ "$(writes)" -eq 0 ]; chk "the source branch moving: refused (10), nothing uploaded" $?
reset; st "s['faults']['drift']={'after_pr_views':1,'path':['prs','160','reviewDecision'],'value':'CHANGES_REQUESTED'}"
tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && [ "$(writes)" -eq 0 ]; chk "the approval being withdrawn after the check: refused (10), nothing uploaded" $?
reset; st "s['faults']['drift']={'after_pr_views':1,'path':['runs'],'value':[{'id':9,'status':'queued','path':'.github/workflows/ios-staging-delivery.yml','html_url':'u'}]}"
tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && [ "$(writes)" -eq 0 ]; chk "a delivery run appearing after the check: refused (10), nothing uploaded" $?

echo "== provision: success, exact operations, confidentiality"
reset; tty "$STG" "$S_KID" "$S_ISS" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE"
rc_is 0 && has "PROVISIONED" && has "EXPOSURE: began" && has "AUDIT "; chk "interactive provisioning with hidden prompts succeeds (0)" $?
[ "$(secrets_in "s['envs']['$STG']['items']")" = "$ISS,$KID,$P8,UNRELATED_SECRET" ]; chk "exactly the three designated names are now in the staging environment, beside the unrelated one" $?
[ "$(secrets_in "s['envs']['$PRD']['items']")" = "UNRELATED_SECRET" ] && [ "$(secrets_in "s['repo_actions']")" = "UNRELATED_REPO_SECRET" ]; chk "nothing was placed in the production environment or at repository scope" $?
python3 -I - "$FAKE_GH_LOG" "$REPO" "$STG" "$want_p8" "$want_kid" "$want_iss" <<'PY'
import json, sys
log, repo, env, p8, kid, iss = sys.argv[1:7]
sets = [json.loads(l) for l in open(log) if json.loads(l)["argv"][:2] == ["secret", "set"]]
want = [(["secret", "set", n, "--env", env, "--repo", repo], h) for n, h in (("APPLE_API_KEY_P8", p8), ("APPLE_API_KEY_ID", kid), ("APPLE_API_ISSUER_ID", iss))]
sys.exit(0 if [(e["argv"], e["stdin_sha256"]) for e in sets] == want and not any(e["debug_env"] for e in map(json.loads, open(log))) else 1)
PY
chk "three 'gh secret set' calls, in order, with no value in any argument, each carrying exactly the right value on standard input" $?
[ "$(deleted)" = "" ]; chk "nothing was deleted" $?
leak=0; for s in "${SENTINELS[@]}"; do grep -rqF -- "$s" "$tmp/out" "$FAKE_GH_LOG" "$FAKE_GH_STATE" && leak=1; done
[ "$leak" -eq 0 ]; chk "no credential value appears in the terminal transcript (hidden input is not echoed), in the argument log, or in the state" $?
has "AUDIT ts=" && has "op=provision" && has "result=provisioned" && has "operator=CadenaWizard"; chk "the audit line names operator, repository, environment, operation and result" $?
reset; tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 0 && [ "$(secrets_in "s['envs']['$STG']['items']")" = "$ISS,$KID,$P8,UNRELATED_SECRET" ]; chk "credential files for the key ID and issuer ID work as well (0)" $?
python3 -I - "$FAKE_GH_LOG" "$want_p8" "$want_kid" "$want_iss" <<'PY'
import json, sys
sets = [json.loads(l)["stdin_sha256"] for l in open(sys.argv[1]) if json.loads(l)["argv"][:2] == ["secret", "set"]]
sys.exit(0 if sets == sys.argv[2:5] else 1)
PY
chk "the values uploaded from files are the files' contents, normalized, and nothing else" $?
reset; OUT="$(cd "$tmp/repos/ok" && GH_DEBUG=api DEBUG=1 GH_REPO=x/y python3 -I "$fx/pty_drive.py" --send "$STG" -- "$PY" -I "$tmp/repos/ok/tool/apple_credentials.py" provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE" 2>&1)"; a=$?; save_out
[ "$a" -eq 0 ]; chk "provisioning with debug variables set in the operator's shell succeeds (0)..." $?
python3 -I - "$FAKE_GH_LOG" <<'PY'
import json, sys
sys.exit(0 if not any(json.loads(l)["debug_env"] for l in open(sys.argv[1])) else 1)
PY
chk "...and gh never saw GH_DEBUG, DEBUG or GH_REPO (debug output could carry credential material)" $?

echo "== provision: input handling"
printf 'BADKEYID-SENTINEL\n' > "$tmp/secrets/bad_key_id"
reset; tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$tmp/secrets/bad_key_id" --issuer-id-file "$ISSFILE"
rc_is 2 && has "key ID does not have the shape" && ! has "BADKEYID-SENTINEL" && [ "$(writes)" -eq 0 ]; chk "a malformed key ID is rejected (2) without being shown, and nothing is uploaded" $?
printf 'NOT-A-PEM-SENTINEL\n' > "$tmp/secrets/not_pem"
reset; tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$tmp/secrets/not_pem" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 2 && has "not a PKCS#8 PEM" && ! has "NOT-A-PEM-SENTINEL" && [ "$(writes)" -eq 0 ]; chk "a key file that is not a PEM private key is rejected (2) without being shown" $?
ln -s "$P8FILE" "$tmp/secrets/link.p8"
reset; tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$tmp/secrets/link.p8" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 2 && [ "$(writes)" -eq 0 ]; chk "a symbolic link as the key file is refused (2)" $?
reset; tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$tmp/secrets" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 2 && [ "$(writes)" -eq 0 ]; chk "a directory as the key file is refused (2)" $?
python3 -I - "$tool" <<'PY'
import importlib.util, sys, os
spec = importlib.util.spec_from_file_location("ac", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
r, w = os.pipe(); os.dup2(r, 0)  # standard input is a pipe: no terminal, so echo cannot be disabled
try:
    m.read_hidden("x > "); sys.exit(1)
except m.Fatal as e:
    sys.exit(0 if e.code == m.EX_USAGE else 1)
PY
chk "hidden input fails CLOSED when secure terminal input is unavailable (no visible fallback)" $?

python3 -I - "$tool" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ac", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.register_redaction("-----BEGIN PRIVATE KEY-----\nZZZZ1111SYNTHETIC\n-----END PRIVATE KEY-----"); m.register_redaction("KEYID12345")
text = "a KEYID12345 b KEYID12345KEYID12345 c ZZZZ1111SYNTHETIC d -----BEGIN PRIVATE KEY----- e"
out = m.scrub(text)
sys.exit(0 if "KEYID12345" not in out and "ZZZZ1111SYNTHETIC" not in out and "BEGIN PRIVATE KEY" not in out and out.count("[REDACTED]") == 5 and out.startswith("a [REDACTED] b") else 1)
PY
chk "the output scrubber removes every occurrence of a registered value, adjacent and repeated ones included, and each line of a multi-line key" $?

echo "== provision: partial, ambiguous and failed uploads"
prov() { tty "$STG" -- provision --env staging --repo $REPO --pr 160 --source "$SRC" --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"; }
for n in 1 2 3; do
  reset; st "s['faults']['set']={'nth':$n,'mode':'reject'}"; prov
  rc_is 14 && has "DID NOT COMPLETE" && has "Rolled back: absence is VERIFIED" && ! has "UNRESOLVED UPLOAD OUTCOME" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "upload $n of 3 rejected: provisioning stops (14), what was uploaded is removed, absence verified" $?
  [ "$(calls secret set)" -eq "$n" ]; chk "...and no further upload was attempted after the failure" $?
  d="$(deleted)"; case $n in 1) [ -z "$d" ];; 2) [ "$d" = "$P8" ];; 3) [ "$d" = "$P8,$KID" ];; esac; chk "...only the credentials actually present were deleted (deleted: ${d:-none}); the unrelated secret was not touched" $?
done
reset; st "s['faults']['set']={'nth':2,'mode':'accepted_error','hidden_polls':1}"; prov
rc_is 14 && has "may or may not have accepted" && has "Rolled back: absence is VERIFIED at this moment" && has "UNRESOLVED UPLOAD OUTCOME" && has "NOT a guarantee of permanent absence" && has "after at least 5 minutes" && has "unresolved=yes" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "ambiguous upload (error although GitHub accepted it, listed late): rollback inspects the REAL state, and finds and removes it (14)" $?
reset; st "s['faults']['set']={'nth':3,'mode':'accepted_502'}"; prov
rc_is 14 && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ] && has "UNRESOLVED UPLOAD OUTCOME"; chk "ambiguous upload (HTTP 502 although accepted): the stored secret is removed (14) and the outcome is announced as unresolved" $?
reset; st "s['faults']['set']={'nth':2,'mode':'lost'}"; prov
rc_is 14 && has "may or may not have accepted" && has "UNRESOLVED UPLOAD OUTCOME" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "ambiguous upload (connection lost, nothing stored): rolled back and verified (14), still announced as unresolved" $?
reset; st "s['faults']['set']={'nth':3,'mode':'ok_hidden','hidden_polls':2}"; prov
rc_is 14 && has "presence verification did not succeed" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "success reported but presence cannot be verified: rolled back, never left half-verified (14)" $?
reset; st "s['faults']['set']={'nth':2,'mode':'reject'}; s['faults']['delete_fail']=['*']"; prov
rc_is 14 && has "OPERATIONAL INCIDENT" && has "MAY remain" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "$P8,UNRELATED_SECRET" ]; chk "rollback that cannot delete: an operational incident (14) with the credentials said to MAY remain, not 'absent'" $?
reset; st "s['faults']['set']={'nth':2,'mode':'reject'}; s['faults']['forbidden']=['environments/$STG/secrets']"; prov
! rc_is 0 && ! has "Rolled back: absence is VERIFIED"; chk "rollback whose inspection is forbidden never claims verified absence" $?
reset; st "s['faults']['set_forbidden']=True"; prov
rc_is 14 && has "HTTP 403" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "insufficient permission to upload: refusal reported as HTTP 403 (14), nothing remains" $?
reset; st "s['faults']['set']={'nth':2,'mode':'reject'}; s['faults']['echo_stdin']=True"; prov
rc_is 14; chk "a hostile gh that echoes its input on failure: provisioning still rolls back (14)" $?
leak=0; for s in "${SENTINELS[@]}"; do grep -qF -- "$s" <<<"$OUT" && leak=1; done
[ "$leak" -eq 0 ]; chk "...and nothing from gh's error text reaches the terminal" $?
reset; st "s['faults']['set']={'nth':2,'mode':'accepted_error'}; s['faults']['echo_stdin']=True"; prov
leak=0; for s in "${SENTINELS[@]}"; do grep -qF -- "$s" <<<"$OUT" && leak=1; done
[ "$leak" -eq 0 ]; chk "an ambiguous failure that echoes the value leaks nothing either" $?
reset; st "s['faults']['set_delay']=1.0"
tty_sig INT 0.3 "Uploading the three" "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 14 && has "interrupted by signal SIGINT" && has "Rolled back: absence is VERIFIED" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "Ctrl-C during provisioning: the step in flight finishes, the rest is skipped, everything is rolled back and verified (14)" $?
! has "Traceback"; chk "...without a traceback" $?
reset; st "s['faults']['set_delay']=1.0"
tty_sig TERM 0.3 "Uploading the three" "$STG" -- provision --env staging --repo $REPO --pr 160 --source $SRC --target $TIP0 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 14 && has "SIGTERM" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "SIGTERM during provisioning is handled the same way (14)" $?
mkdir -p "$tmp/slow"; printf '#!/bin/sh\nexec sleep 5\n' > "$tmp/slow/gh"; chmod +x "$tmp/slow/gh"
PATH="$tmp/slow:$PATH" python3 -I - "$tool" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ac", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
r = m.gh_put_value(m.CANONICAL_REPO, "ios-hosted-signing-stg", "APPLE_API_KEY_ID", "x", timeout=1)
sys.exit(0 if (not r.ok and r.ambiguous) else 1)
PY
chk "an upload that times out is classified AMBIGUOUS (the secret may exist)" $?
python3 -I - "$tool" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ac", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
for args in (("someone/else", "ios-hosted-signing-stg", "APPLE_API_KEY_ID"), (m.CANONICAL_REPO, "some-other-env", "APPLE_API_KEY_ID"), (m.CANONICAL_REPO, "ios-hosted-signing-stg", "OTHER_SECRET")):
    for fn in (m.gh_put_value, m.gh_remove_name):
        try:
            fn(*args, "x") if fn is m.gh_put_value else fn(*args); sys.exit(1)
        except m.Fatal:
            pass
sys.exit(0)
PY
chk "a write outside the canonical repository, the two signing environments or the three names is impossible (guard in the only write functions)" $?

echo "== verify"
reset; run verify --expect absent
rc_is 0 && has "RESULT: VERIFIED ABSENT"; chk "verify --expect absent at rest: verified (0)" $?
reset; st "s['login']='someone-else'"; run verify --expect absent
rc_is 0; chk "verify needs no operator account and no terminal (0)" $?
reset; provisioned; run verify --expect absent;           rc_is 11 && has "NOT ABSENT"; chk "verify --expect absent with credentials present: 11" $?
reset; st "s['faults']['forbidden']=['organization-secrets']"; run verify --expect absent
rc_is 12 && has "absence is NOT verified"; chk "verify --expect absent with an uninspectable scope: 12 (incomplete), not 0" $?
reset; st "s['faults']['empty']=['dependabot/secrets']"; run verify --expect absent
rc_is 12; chk "an empty API answer is not verified absence (12)" $?
reset; st "s['faults']['truncate']=['actions/secrets']"; run verify --expect absent
rc_is 12; chk "a truncated list is not verified absence (12)" $?
reset; st "${E_PRD}['exists']=False"; run verify --expect absent
rc_is 12; chk "a signing environment that cannot be found is not verified absence (12)" $?
reset; provisioned; run verify --env staging --expect present
rc_is 0 && has "RESULT: PRESENT" && has "does not show that the values are correct"; chk "verify --expect present with all three in the right place: 0" $?
reset; st "${E_STG}[\"items\"].update({'$P8': sec(0.2), '$KID': sec(0.2)})"; run verify --env staging --expect present
rc_is 11 && has "$ISS missing"; chk "only two of three present: 11, the missing name is named" $?
reset; provisioned; st "${E_PRD}[\"items\"].update({'$P8': sec()})"; run verify --env staging --expect present
rc_is 11 && has "UNEXPECTED PLACEMENT"; chk "present, but also in the other environment: 11" $?
reset; provisioned; st "s['repo_actions'].update({'$KID': sec()})"; run verify --env staging --expect present
rc_is 11 && has "UNEXPECTED PLACEMENT"; chk "present, but also at repository scope: 11" $?
reset; provisioned; st "s['faults']['forbidden']=['organization-secrets']"; run verify --env staging --expect present
rc_is 12 && has "INCOMPLETE"; chk "present, but a prohibited scope cannot be inspected: 12" $?
reset; st "${E_STG}[\"items\"].update({'$P8': sec(4.5), '$KID': sec(4.4), '$ISS': sec(4.3)})"; run verify --env staging --expect present
rc_is 11 && has "EXPOSURE LIMIT EXCEEDED"; chk "present past the 4-hour limit: 11, 'run cleanup now'" $?
reset; provisioned; run verify --env staging --expect present --pr 160 --source $SRC --target $TIP0
rc_is 0 && has "unchanged since it was checked" && has "Merging remains the Maintainer's decision"; chk "before the merge, an unchanged promotion re-verifies (0)" $?
reset; provisioned; st "s['refs']['staging']='$TIP1'"; run verify --env staging --expect present --pr 160 --source $SRC --target $TIP0
rc_is 10 && has "STALE"; chk "before the merge, a moved TARGET branch is detected (10)" $?
reset; provisioned; st "s['refs']['development']='$TIP1'; s['prs']['160']['headRefOid']='$TIP1'"; run verify --env staging --expect present --pr 160 --source $SRC --target $TIP0
rc_is 10 && has "STALE"; chk "before the merge, a moved SOURCE head is detected (10)" $?
reset; provisioned; st "s['prs']['160'].update(state='MERGED', mergedAt='2026-01-01T00:00:00Z')"; run verify --env staging --expect present --pr 160 --source $SRC --target $TIP0
rc_is 10; chk "an already-merged promotion no longer verifies as ready (10)" $?
reset; provisioned; st "s['prs']['160']['reviewDecision']='CHANGES_REQUESTED'"; run verify --env staging --expect present --pr 160 --source $SRC --target $TIP0
rc_is 10; chk "a withdrawn approval is detected before the merge (10)" $?
reset; run verify --env staging --expect present --pr 160;  rc_is 2; chk "--pr without --source and --target is a usage error (2)" $?
reset; run verify --expect present;                        rc_is 2; chk "--expect present without --env is a usage error (2)" $?

echo "== no incomplete inspection of ANY scope can produce a global absence result"
SCOPE_PATHS=("environments/$STG/secrets" "environments/$PRD/secrets" "actions/secrets" "dependabot/secrets" "actions/organization-secrets")
for sc in "${SCOPE_PATHS[@]}"; do
  for mode in forbidden empty truncate; do
    reset; st "s['faults']['$mode']=['$sc']"; run verify --expect absent
    rc_is 12 && ! has "VERIFIED ABSENT" && has "NOT INSPECTED" && has "absence is NOT verified"; chk "verify --expect absent, scope '$sc' $mode: incomplete (12), not absent" $?
  done
  reset; st "s['faults']['forbidden']=['$sc']"; run check-promotion --env staging --pr 160
  ! rc_is 0 && ! has "RESULT: READY"; chk "check-promotion, scope '$sc' not inspectable: never READY" $?
done
reset; run verify --expect absent
n=$(grep -c "^  absent " <<<"$OUT"); [ "$n" -eq 5 ] && rc_is 0; chk "a successful global absence result lists exactly the five inspected Actions scopes (both signing environments, repository Actions, repository Dependabot, organization Actions)" $?

echo "== cleanup"
CLEAN=(cleanup --env staging --repo "$REPO")
reset; provisioned; run "${CLEAN[@]}"
rc_is 2 && has "interactive terminal" && [ "$(writes)" -eq 0 ]; chk "without a terminal, cleanup is refused (2) and nothing is deleted" $?
reset; provisioned; st "s['login']='someone-else'"; tty -- "${CLEAN[@]}"
rc_is 12 && has "Authenticated as someone-else" && [ "$(writes)" -eq 0 ]; chk "the wrong GitHub account may not remove (12)" $?
reset; provisioned; tty -- "${CLEAN[@]}"
rc_is 0 && has "CLEANUP COMPLETE" && has "Absence is VERIFIED" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "cleanup removes the three and verifies absence (0)" $?
[ "$(deleted)" = "$P8,$KID,$ISS" ] && [ "$(secrets_in "s['repo_actions']")" = "UNRELATED_REPO_SECRET" ]; chk "...touching only the three designated names (the unrelated secrets remain)" $?
has "did not revoke the Apple key"; chk "...and says that the Apple key itself is not revoked" $?
tty -- "${CLEAN[@]}"
rc_is 0 && has "CLEANUP COMPLETE"; chk "cleanup is safe to repeat: already absent is not an error (0)" $?
reset; provisioned; tty -- "${CLEAN[@]}"; : > "$FAKE_GH_LOG"; tty -- "${CLEAN[@]}"
rc_is 0 && [ "$(deleted)" = "" ]; chk "...and the repeat issues no delete at all" $?
reset; st "${E_STG}[\"items\"].update({'$KID': sec()})"; tty -- "${CLEAN[@]}"
rc_is 0 && [ "$(deleted)" = "$KID" ]; chk "partial provisioning left over: only the name that is there is removed (0)" $?
reset; provisioned; st "s['prs']['160'].update(state='MERGED', mergedAt='x'); s['runs'].append({'id':1,'status':'in_progress','path':'.github/workflows/ios-staging-delivery.yml','html_url':'u'})"; use withdrawn; tty -- "${CLEAN[@]}"; use ok
rc_is 0 && has "CLEANUP COMPLETE"; chk "cleanup does not depend on readiness: merged PR, withdrawn authorization, a run in flight (0)" $?
reset; st "${E_STG}[\"items\"].update({'$P8': sec(9), '$KID': sec(9), '$ISS': sec(9)})"; tty -- "${CLEAN[@]}"
rc_is 0 && has "LIMIT EXCEEDED"; chk "cleanup stays available after the exposure deadline has passed (0)" $?
reset; provisioned; st "s['faults']['delete_fail']=['*']"; tty -- "${CLEAN[@]}"
rc_is 15 && has "CLEANUP INCOMPLETE" && has "STILL PRESENT"; chk "deletes that fail: cleanup incomplete (15), credentials said to be still present" $?
reset; provisioned; st "s['faults']['forbidden']=['environments/$STG/secrets']"; tty -- "${CLEAN[@]}"
rc_is 15 && ! has "CLEANUP COMPLETE" && [ "$(calls secret delete)" -ge 3 ]; chk "cannot list the environment: removes blindly, then refuses to call it verified (15)" $?
for sc in "${SCOPE_PATHS[@]}"; do
  reset; provisioned; st "s['faults']['forbidden']=['$sc']"; tty -- "${CLEAN[@]}"
  rc_is 15 && ! has "CLEANUP COMPLETE" && ! has "VERIFIED ABSENT"; chk "cleanup with scope '$sc' not inspectable: incomplete (15), never reported complete" $?
done
reset; provisioned; st "s['faults']['forbidden']=['organization-secrets']"; tty -- "${CLEAN[@]}"
rc_is 15 && has "absence is NOT verified" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "removed, but a scope cannot be inspected: 15 'not verified', never success" $?
reset; provisioned; st "s['repo_actions'].update({'$P8': sec()})"; tty -- "${CLEAN[@]}"
rc_is 11 && has "present elsewhere" && [ "$(secrets_in "s['repo_actions']")" = "$P8,UNRELATED_REPO_SECRET" ]; chk "a designated name at repository scope is REPORTED, not deleted (11)" $?
reset; provisioned; st "s['faults']['delete_delay']=0.6"; tty_sig INT 0.3 "Removing. Signals are held" -- "${CLEAN[@]}"
rc_is 0 && has "interrupt was received" && [ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ]; chk "Ctrl-C during cleanup: removal is finished and verified first (0)" $?
reset; provisioned; run cleanup --env staging --repo $REPO --dry-run
rc_is 0 && has "PLAN: would remove" && [ "$(writes)" -eq 0 ]; chk "cleanup --dry-run reports the plan and deletes nothing (0)" $?
reset; st "${E_PRD}[\"items\"].update({'$P8': sec(), '$KID': sec(), '$ISS': sec()})"; tty -- cleanup --env production --repo $REPO
rc_is 0 && [ "$(secrets_in "s['envs']['$PRD']['items']")" = "UNRELATED_SECRET" ]; chk "production cleanup is supported (0)" $?
reset; provisioned; st "${E_PRD}[\"items\"].update({'$P8': sec()})"; tty -- "${CLEAN[@]}"
rc_is 11 && [ "$(secrets_in "s['envs']['$PRD']['items']")" = "$P8,UNRELATED_SECRET" ]; chk "cleanup of staging does not remove the name found in production (reported, 11)" $?

echo "== boundaries of the tool itself"
reset; run verify --env production --expect present
rc_is 11; chk "production inspection is supported (verify --env production)" $?
python3 -I - "$tmp/all.log" "$FAKE_GH_LOG" <<'PY'
import json, sys
ok = (["api"], ["pr", "view"], ["secret", "set"], ["secret", "delete"])
bad = []
for path in sys.argv[1:]:
    for line in open(path):
        a = json.loads(line)["argv"]
        if not any(a[:len(p)] == p for p in ok): bad.append(a[:3])
sys.exit(1 if bad else 0)
PY
chk "across the whole run the tool called only 'gh api', 'gh pr view', 'gh secret set' and 'gh secret delete' (it never merges, approves, cancels or dispatches)" $?
python3 -I - "$tmp/all.log" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    a = json.loads(line)["argv"]
    if a[:2] == ["api", "-H"] and any(x in " ".join(a) for x in ("-X", "--method", "--input", "-f ", "-F ")): sys.exit(1)
sys.exit(0)
PY
chk "every 'gh api' call was a plain read (no method, input or field options)" $?
! grep -E -- '--force|--yes|--no-verify|--token|--skip|"-b"|--body|shell=True|os\.system|"run", "cancel"|"pr", "merge"|"workflow", "run"' "$tool" >/dev/null; chk "the source has no force or bypass option, no --body, no shell, and no cancel, merge or dispatch command" $?
[ "$(grep -c 'value\.encode' "$tool")" -eq 1 ] && grep -F 'stdin_bytes=value.encode("utf-8")' "$tool" >/dev/null && [ "$(grep -c 'input=stdin_bytes' "$tool")" -eq 1 ]; chk "credential values are handed to a subprocess in exactly one place: the standard input of 'gh secret set'" $?
! grep -E '^import (requests|urllib|http|socket|ssl)|^from (requests|urllib|http)' "$tool" >/dev/null; chk "the tool has no network client of its own and no non-standard dependency" $?
! grep -E "apple_credentials" "$root/tool/check_staging_authorization.sh" "$root/tool/check_signing_authorization.sh" >/dev/null \
  && ! bash "$root/tool/check_staging_authorization.sh" --print-expected --tools-root "$root" | grep -q apple_credentials \
  && ! bash "$root/tool/check_signing_authorization.sh" --print-expected --tools-root "$root" | grep -q apple_credentials; chk "the tool and its tests are bound by neither authorization gate (they cannot invalidate an authorization)" $?

echo "== no credential value anywhere"
cat "$FAKE_GH_LOG" >> "$tmp/all.log"
leak=0; for s in "${SENTINELS[@]}"; do grep -rqF -- "$s" "$tmp/out" "$tmp/all.log" "$FAKE_GH_STATE" "$tmp/bin" "$tmp/repos" && leak=1 && echo "     leaked: $s"; done
[ "$leak" -eq 0 ]; chk "no synthetic credential value in any transcript, argument log, state file or repository copy of the whole run" $?
[ -z "$(ls -A "$tmp/tmpdir")" ]; chk "the temporary export of the committed gate was removed after every readiness check" $?

echo
echo "passed: $pass, failed: $failed"
[ "$failed" -eq 0 ]
