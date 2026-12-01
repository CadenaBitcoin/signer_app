#!/usr/bin/env bash
# Credential-free tests of the PRODUCTION side of the operator tool tool/apple_credentials.py (Issues #54 and #171, step P9; CTO decisions UNR-02 = DEC-42 and DP-06 = DEC-43).
#
#   tool/test_apple_credentials_production.sh
#
# The staging side is tested by tool/test_apple_credentials.sh, whose fixtures, stand-in `gh` (tool/fixtures/apple_credentials/fake_gh.py) and pseudo-terminal driver this test
# reuses. No real credential, no real GitHub, no network: the stand-in simulates GitHub state, the repositories are real throwaway git, and the synthetic credential values
# below are unique sentinels that are searched for in every output, log and file. The production readiness runs the DELIVERY'S OWN inheritance check
# (tool/production_inheritance.py) on a simulated promotion commit, so these fixtures carry a staging delivery, its committed evidence and a production record.
# It proves the behavior of the LOCAL tool only (nothing about GitHub-hosted runs, Apple or the GitHub setting itself). Exit 0 only if every check passes.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$(python3 -I -c 'import sys; print(sys.executable)')"
python3() { "$PY" "$@"; }
tool="$root/tool/apple_credentials.py"
fx="$root/tool/fixtures/apple_credentials"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/apple-credentials-production-test.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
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
S_P8A="SYNTHETICP8BODYAAAA1234567890abcdef"; S_P8B="SYNTHETICP8BODYBBBB0987654321fedcba"
S_KID="SYNTH0KEY1"; S_ISS="5ec7e700-0000-4000-8000-5ec7e7000001"
SENTINELS=("$S_P8A" "$S_P8B" "$S_KID" "$S_ISS")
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

# ------------------------------------------------------------------ the repositories that stand for the promoted staging tip
# SYNTHETIC DATA. Everything a fixture says (version, delivery evidence, identities, certificate, pin) is fixed here and written by mkprod; NOTHING is read from the real
# production.record, staging.record or pubspec.yaml. What IS taken from this checkout, on purpose, is the IMPLEMENTATION under test: the production gate, the parser and the tools.
FX_VERSION="1.0.5+10005005"; FX_NAME="1.0.5"; FX_BUILD="10005005"
FX_FLOOR="1.0.5+10005002"
FX_TAG="magic/$FX_VERSION"
FX_COMMENT="https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-7218186058"
export GIT_AUTHOR_DATE="2026-11-30T00:00:00Z" GIT_COMMITTER_DATE="2026-11-30T00:00:00Z"
# mkprod NAME MODE -> a repository checked out at the staging tip SRC (the pull request head), with the production tip PTIP as its root
#   ok | withdrawn | badblob | drift (application content changed after the accepted delivery) | noevidence | badaccepted | wrongapp | badversion
#   noacceptance (the record cites no acceptance) | delivered (committed production delivery evidence says uploaded=yes)
#   stgauth (the staging record at the head says AUTHORIZED, not WITHDRAWN)
#   consumed (an earlier AUTHORIZED attempt of this version, no recovery statement) | recovered (the same, and the record cites the CTO's NOT-DELIVERED statement)
mkprod() {
  local d="$tmp/repos/$1" mode="$2" ptip magic acc exp
  mkdir -p "$d"; git -C "$d" init -q -b production
  echo base > "$d/README"; git -C "$d" add -A; git -C "$d" commit -q -m "production tip"
  if [ "$mode" = consumed ] || [ "$mode" = recovered ]; then   # an earlier production promotion already carried an AUTHORIZED record of this version (an earlier ATTEMPT, UNR-09)
    mkdir -p "$d/config/release/authorization"; printf 'G2S-PRODUCTION-STATUS: AUTHORIZED\nG2S-PRODUCTION-VERSION: %s\n' "$FX_VERSION" > "$d/config/release/authorization/production.record"
    git -C "$d" add -A; git -C "$d" commit -q -m "an earlier production promotion"
    git -C "$d" rev-parse HEAD > "$tmp/repos/$1.attempt"
  fi
  ptip="$(git -C "$d" rev-parse HEAD)"
  git -C "$d" checkout -q -b feat
  mkdir -p "$d/lib" "$d/assets" "$d/config/build" "$d/config/release/authorization" "$d/android" "$d/ios" "$d/flutter_plugin"
  echo app > "$d/lib/app.dart"; echo logo > "$d/assets/logo.png"; echo '{}' > "$d/config/build/staging.json"; echo '{}' > "$d/config/build/production.json"; echo x > "$d/android/x"; echo x > "$d/ios/x"; echo x > "$d/flutter_plugin/x"; : > "$d/pubspec.lock"
  printf 'name: fixture\nversion: %s\n' "$FX_FLOOR" > "$d/pubspec.yaml"
  printf '{"schema": "cadena-published-versions/1", "entries": []}\n' > "$d/config/release/published_versions.json"
  magic="$(git -C "$d" rev-parse HEAD~0 2>/dev/null)"
  printf 'G2S-STAGING-STATUS: AUTHORIZED\nG2S-STAGING-VERSION: %s\nG2S-STAGING-BUNDLE-ID: com.app.cadenabitcoin.staging\nG2S-STAGING-MAGIC-TAG: %s\nG2S-STAGING-MAGIC-COMMIT: %s\n' "$FX_VERSION" "$FX_TAG" "$ptip" > "$d/config/release/authorization/staging.record"
  git -C "$d" add -A; git -C "$d" commit -q -m "feature"
  git -C "$d" checkout -q -b stg "$ptip"; git -C "$d" merge -q --no-ff feat -m "Merge pull request #1 from CadenaBitcoin/development"
  acc="$(git -C "$d" rev-parse HEAD)"
  # after the delivery: the implementation under test, the evidence, the withdrawn staging record, the production record
  tar -C "$root" --exclude=__pycache__ -c tool .github/workflows | tar -x -C "$d"
  cp "$tool" "$d/tool/apple_credentials.py"
  rm -rf "$d/tool/test_apple_credentials.sh" "$d/tool/test_apple_credentials_production.sh" "$d/tool/fixtures/apple_credentials"
  printf 'G2S-STAGING-STATUS: %s\nG2S-STAGING-VERSION: %s\n' "$([ "$mode" = stgauth ] && echo AUTHORIZED || echo WITHDRAWN)" "$FX_VERSION" > "$d/config/release/authorization/staging.record"
  [ "$mode" != drift ] || echo "application changed after the accepted delivery" > "$d/lib/app.dart"
  python3 -I - "$d" "$mode" "$acc" "$ptip" <<'PY'
import hashlib, os, sys
d, mode, acc, magic = sys.argv[1:5]
if mode == "delivered":   # the committed production delivery evidence of an earlier, successful upload of this very version
    p = os.path.join(d, "docs/release-records/evidence/production-1.0.5-10005005/delivery/delivery-record.txt"); os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "w").write("environment=production\nuploaded=yes\n")
ver, name, bld = "1.0.5+10005005", "1.0.5", "10005005"
ev = os.path.join(d, "docs/release-records/evidence/staging-%s-%s" % (name, bld))
kv = lambda x: "".join("%s=%s\n" % t for t in x.items())
files = {
    "delivery/delivery-record.txt": kv({"environment": "staging", "promotion_commit": acc if mode != "badaccepted" else "0" * 40, "authorized_version": ver, "inherited_from_magic_tag": "magic/" + ver,
        "magic_apk_source_commit": magic, "bundle_id": "com.app.cadenabitcoin.staging", "version": name, "build": bld, "ipa_sha256": "19" * 32, "uploaded": "yes", "validate_exit": "0", "upload_exit": "0",
        "delivery_uuid": "ba96a2e7-1f89-4ea7-8c64-3e4006533e8e"}),
    "delivery/upload-result.txt": kv({"ipa_sha256": "19" * 32, "bundle_id": "com.app.cadenabitcoin.staging", "version": name, "build": bld, "validate_exit": "0", "upload_exit": "0", "uploaded": "yes"}),
    "delivery/v1-identity.txt": kv({"CFBundleIdentifier": "com.app.cadenabitcoin.staging", "CFBundleShortVersionString": name, "CFBundleVersion": bld}),
}
if mode != "noevidence":
    sums = ""
    for rel, text in sorted(files.items()):
        p = os.path.join(ev, rel); os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "w").write(text)
        sums += "%s  ./%s\n" % (hashlib.sha256(text.encode()).hexdigest(), rel)
    open(os.path.join(ev, "SHA256SUMS.evidence.txt"), "w").write(sums)
PY
  exp="$(bash "$d/tool/check_production_authorization.sh" --print-expected --tools-root "$d")"
  python3 -I - "$d/config/release/authorization/production.record" "$mode" "$FX_VERSION" "$exp" "$acc" "$FX_COMMENT" <<'PY'
import sys
path, mode, ver, exp, acc, comment = sys.argv[1:7]
acceptance = comment.rsplit("-", 1)[0] + "-7218186057"
recovery = comment.rsplit("-", 1)[0] + "-7218186059"
blobs = dict(l.split(": ", 1) for l in exp.splitlines())
lines = [
    ("STATUS", "WITHDRAWN" if mode == "withdrawn" else "AUTHORIZED"),
    ("OPERATION", "sign-verify-and-upload"),
    ("VERSION", "9.9.9+1" if mode == "badversion" else ver),
    ("ACCEPTED-STAGING-COMMIT", acc),
    ("BUNDLE-ID", "com.app.cadenabitcoin"),
    ("TEAM-ID", "FIXTURE001"),
    ("APP-APPLE-ID", "6839776198" if mode == "wrongapp" else "6753348211"),
    ("CERT-SHA256", "b" * 64),
    ("DLC-WALLET-SHA256", "c" * 64),
    ("WORKFLOW-BLOB", blobs["G2S-PRODUCTION-WORKFLOW-BLOB"]),
    ("GATE-BLOB", blobs["G2S-PRODUCTION-GATE-BLOB"]),
    ("TOOL-BLOBS", blobs["G2S-PRODUCTION-TOOL-BLOBS"]),
    ("AUTHORIZATION", comment),
]
if mode != "noacceptance":
    lines.append(("ACCEPTANCE", acceptance))
if mode == "recovered":
    lines.append(("RECOVERY", recovery))
open(path, "w").write("".join("G2S-PRODUCTION-%s: %s\n" % kv for kv in lines))
PY
  [ "$mode" != badblob ] || echo "# a later change to a bound tool" >> "$d/tool/verify_ipa.py"
  git -C "$d" add -A; git -C "$d" commit -q -m "after the delivery ($mode)"
  echo "$acc" > "$tmp/repos/$1.acc"; echo "$ptip" > "$tmp/repos/$1.ptip"; git -C "$d" rev-parse HEAD > "$tmp/repos/$1.src"
}
MODES="ok withdrawn badblob drift noevidence badaccepted consumed recovered wrongapp badversion noacceptance delivered stgauth"
for m in $MODES; do mkprod "$m" "$m"; [ -d "$tmp/repos/$m/.git" ] || { echo "FAIL setup: repository $m was not built"; exit 1; }; done
TIP1="$(printf 'c%.0s' $(seq 1 40))"

CUR=ok
use() { CUR="$1"; SRC="$(cat "$tmp/repos/$1.src")"; PTIP="$(cat "$tmp/repos/$1.ptip")"; ACC="$(cat "$tmp/repos/$1.acc")"; ATTEMPT="$(cat "$tmp/repos/$1.attempt" 2>/dev/null || printf '%040d' 0)"; }
use ok

# ------------------------------------------------------------------ simulated GitHub state
st() { python3 -I - "$FAKE_GH_STATE" "$1" <<'PY'
import json, sys, datetime
def ago(h): return (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=h)).strftime("%Y-%m-%dT%H:%M:%SZ")
def sec(h=0.1, **kw): return dict(updated_at=ago(h), **kw)
s = json.load(open(sys.argv[1])); exec(sys.argv[2], globals()); json.dump(s, open(sys.argv[1], "w"))
PY
}
reset() { # the resting state: a ready promotion PR #161 of staging into production, nothing provisioned, unrelated secrets present
  cat "$FAKE_GH_LOG" >> "$tmp/all.log" 2>/dev/null; : > "$FAKE_GH_LOG"
  python3 -I - "$FAKE_GH_STATE" "$SRC" "$PTIP" "$PTIP" "$ACC" "$FX_VERSION" "$ATTEMPT" <<'PY'
import json, sys, datetime
path, src, tip, magic, acc, ver, attempt = sys.argv[1:8]
def at(minutes): return (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")
now = at(0)
iss = "https://api.github.com/repos/CadenaBitcoin/signer_app/issues/54"
def written(body, minutes): return {"issue_url": iss, "user": {"login": "CadenaWizard"}, "author_association": "MEMBER", "created_at": at(minutes), "updated_at": at(minutes), "body": body}
def env(branch): return {"exists": True, "reviewers": 2, "admin_bypass": False, "custom": True, "protected": False, "branches": [branch], "items": {"UNRELATED_SECRET": {"updated_at": now}}}
state = {
  "login": "CadenaWizard", "repo": "CadenaBitcoin/signer_app",
  "envs": {"ios-hosted-signing-stg": env("staging"), "ios-hosted-signing": env("production")},
  "repo_actions": {"UNRELATED_REPO_SECRET": {"updated_at": now}}, "repo_dependabot": {}, "org_actions": {},
  "runs": [], "refs": {"production": tip, "staging": src},
  "comments": {"7218186058": written("Decision: deliver version %s, the staging delivery %s, to the production application." % (ver, acc[:12]), 0),
               "7218186057": written("ACCEPTANCE: ACCEPTED\nStaging delivery %s, version %s.\nFUNCTIONAL-TESTING: manual review of the staging build (synthetic reference)\n" % (acc[:12], ver), 60),
               "7218186059": written("RECOVERY: NOT-DELIVERED\nVersion %s, earlier attempt %s.\nRECOVERY-RECONCILIATION: App Store Connect build list checked (synthetic reference)\n" % (ver, attempt[:12]), 30)},
  "tags": {"magic/" + ver: magic},
  "prs": {"161": {"number": 161, "state": "OPEN", "isDraft": False, "baseRefName": "production", "headRefName": "staging", "headRefOid": src,
                  "isCrossRepository": False, "reviewDecision": "APPROVED", "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", "mergedAt": None,
                  "statusCheckRollup": [{"__typename": "CheckRun", "name": "ci", "status": "COMPLETED", "conclusion": "SUCCESS"}]}},
  "faults": {}, "set_calls": 0, "pr_views": 0}
json.dump(state, open(path, "w"))
PY
}
E_STG='s["envs"]["ios-hosted-signing-stg"]'; E_PRD='s["envs"]["ios-hosted-signing"]'
provisioned() { st "${E_PRD}[\"items\"].update({'$P8': sec(0.2), '$KID': sec(0.2), '$ISS': sec(0.2)})"; }

# ------------------------------------------------------------------ running the tool
OUT=""; RC=0; N=0
save_out() { N=$((N + 1)); printf '%s\n' "$OUT" > "$tmp/out/$N"; }
run() { OUT="$(cd "$tmp/repos/$CUR" && python3 -I "$tmp/repos/$CUR/tool/apple_credentials.py" "$@" </dev/null 2>&1)"; RC=$?; save_out; }
tty() { # SENDS(space separated, may be empty) -- tool arguments
  local -a sends=(); while [ "$1" != "--" ]; do sends+=(--send "$1"); shift; done; shift
  OUT="$(cd "$tmp/repos/$CUR" && python3 -I "$fx/pty_drive.py" "${sends[@]}" -- "$PY" -I "$tmp/repos/$CUR/tool/apple_credentials.py" "$@" 2>&1)"; RC=$?; save_out
}
calls() { python3 -I - "$FAKE_GH_LOG" "$@" <<'PY'
import json, sys
words = sys.argv[2:]; n = 0
for line in open(sys.argv[1]):
    if json.loads(line)["argv"][:len(words)] == words: n += 1
print(n)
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
echo "== the CTO's custody (UNR-02, DEC-42) and the environment branches (DP-06, DEC-43), as constants of the tool"
python3 -I - "$tool" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
sys.exit(0 if re.search(r'^OPERATOR_LOGINS = \("CadenaWizard",\)$', src, re.M) else 1)
PY
chk "the only account that may provision or remove is the CTO's (CadenaWizard): custody and provisioning authority are not delegated" $?
grep -F 'ENV_BRANCH = {"staging": "staging", "production": "production"}' "$tool" >/dev/null; chk "the deployment branch of each signing environment is its own branch: staging only, production only (DP-06)" $?
grep -F 'adding an operator is a reviewed change of OPERATOR_LOGINS' "$tool" >/dev/null; chk "the source states that delegation is envisioned and not implemented" $?

echo "== status: both environments, the DP-06 setting observed"
reset; run status
rc_is 0 && has "Environment ios-hosted-signing-stg (staging), observed:" && has "Environment ios-hosted-signing (production), observed:" && has "deployment branches ['production'] (expected exactly ['production'])"; chk "status reports the production environment with the branch the CTO decided (0)" $?
reset; st "${E_PRD}['branches']=['development']"; run status
rc_is 0 && has "DIFFERS" && has "deployment branches ['development'] (expected exactly ['production'])"; chk "until the CTO changes the GitHub setting, status reports the old branch as a difference (the tool changes nothing)" $?
[ "$(writes)" -eq 0 ]; chk "status performs no write" $?

echo "== check-promotion --env production"
reset; run check-promotion --env production --pr 161
rc_is 0 && has "RESULT: READY (automatic conditions only)" && has "NOT the authorization gate" && has "BINDING: env=production pr=161 source=$SRC target=$PTIP"; chk "an approved, authorized, unchanged promotion of staging into production is READY (0), bound to the checked commits" $?
has "no candidate file is executed" && has "record bundle ID is 'com.app.cadenabitcoin'" && has "record Apple application is '6753348211'" && has "bound implementation identity WORKFLOW-BLOB matches" \
  && has "record version 1.0.5+10005005 is INHERITED from the accepted staging delivery" && has "ACCEPTED-STAGING-COMMIT, TEAM-ID, APP-APPLE-ID, CERT-SHA256, DLC-WALLET-SHA256, AUTHORIZATION, ACCEPTANCE are each present exactly once"; chk "the production gate and record were really read: identity, application, inherited version, bound blobs, required lines" $?
has "the delivery's own inheritance check (tool/production_inheritance.py) accepts the version 1.0.5+10005005 of the accepted staging delivery ${ACC:0:12}"; chk "the delivery's own inheritance check ran on the simulated promotion and accepted it" $?
has "MANUAL 1" && has "MANUAL 2" && has "MANUAL 3" && has "MANUAL 4" && has "DEC-42" && has "deployment branch of ios-hosted-signing is \`production\`" && has "UNR-06" && has "UNR-09"; chk "the production manual prerequisites are listed apart: written decision and acceptance, App Store Connect state, custody and removal, the environment setting" $?
[ "$(writes)" -eq 0 ]; chk "check-promotion performs no write" $?
[ -z "$(ls -A "$tmp/tmpdir")" ]; chk "the simulation left no temporary directory behind" $?
before="$(git -C "$tmp/repos/ok" count-objects -v | tr '\n' ' ')$(git -C "$tmp/repos/ok" for-each-ref | wc -l)"; reset; run check-promotion --env production --pr 161; after="$(git -C "$tmp/repos/ok" count-objects -v | tr '\n' ' ')$(git -C "$tmp/repos/ok" for-each-ref | wc -l)"
[ "$before" = "$after" ]; chk "the repository was not touched by the simulation (no new object, no new ref)" $?
for mode in withdrawn badblob drift noevidence badaccepted consumed wrongapp badversion noacceptance delivered; do
  use "$mode"; reset; run check-promotion --env production --pr 161
  case "$mode" in
    withdrawn) why="says 'WITHDRAWN'" ;;
    badblob) why="does NOT match the files at the source commit" ;;
    drift) why="inheritance: the application content of the promoted commit differs from the accepted staging delivery" ;;
    noevidence) why="inheritance: the staging delivery evidence is missing" ;;
    badaccepted) why="inheritance: the delivery record disagrees with the accepted delivery: promotion_commit is" ;;
    consumed) why="that attempt's outcome is UNRESOLVED" ;;
    noacceptance) why="no single G2S-PRODUCTION-ACCEPTANCE line: a successful staging delivery alone is no functional acceptance" ;;
    delivered) why="was already DELIVERED to the production application" ;;
    wrongapp) why="record Apple application is '6839776198' (expected the production application 6753348211" ;;
    badversion) why="is of another version name than pubspec.yaml" ;;
  esac
  rc_is 10 && has "$why" && has "RESULT: NOT READY" && ! has "RESULT: READY"; chk "readiness refuses ($mode) (10): $why" $?
done
use noacceptance; reset; run check-promotion --env production --pr 161
has "record lines missing or unreadable: ACCEPTANCE"; chk "the record-line check of the readiness itself names the missing ACCEPTANCE line (a second line of defence beside the inheritance check)" $?
use ok

echo "== the CTO's acceptance (UNR-06, DEC-44) and the recovery of an earlier attempt (UNR-09, DEC-45)"
reset; run check-promotion --env production --pr 161
has "the delivery's own inheritance check (tool/production_inheritance.py) accepts" && has "record lines ACCEPTED-STAGING-COMMIT, TEAM-ID, APP-APPLE-ID, CERT-SHA256, DLC-WALLET-SHA256, AUTHORIZATION, ACCEPTANCE are each present exactly once" \
  && has "no earlier production promotion carried an AUTHORIZED record of 1.0.5+10005005: this is the first attempt" && has "the CTO's OWN, separate and earlier acceptance"; chk "a valid acceptance is recognized, and the first attempt says so; the manual item names the separate acceptance" $?
for cs in "acceptance by another account|s['comments']['7218186057']['user']['login']='sziller'|the acceptance comment 7218186057 was written by 'sziller'" \
          "acceptance edited|s['comments']['7218186057']['updated_at']='2030-01-01T00:00:00Z'|the acceptance comment 7218186057 was edited after it was written" \
          "acceptance without the testing reference|s['comments']['7218186057']['body']='ACCEPTANCE: ACCEPTED\\nversion 1.0.5+10005005 ${ACC:0:12}'|carries no single line 'FUNCTIONAL-TESTING" \
          "acceptance after the authorization|s['comments']['7218186057']['created_at']='2030-01-01T00:00:00Z'; s['comments']['7218186057']['updated_at']='2030-01-01T00:00:00Z'|was not written before the authorization comment" \
          "acceptance comment missing|del s['comments']['7218186057']|the written acceptance (comment 7218186057) cannot be read"; do
  IFS='|' read -r what code expect <<<"$cs"
  reset; st "$code"; run check-promotion --env production --pr 161
  rc_is 10 && has "$expect" && ! has "RESULT: READY"; chk "readiness: $what is refused (10)" $?
done
use consumed; reset; run check-promotion --env production --pr 161
rc_is 10 && has "that attempt's outcome is UNRESOLVED" && has "A missing success record is not proof that an upload failed"; chk "an earlier authorized attempt without a recovery statement is an unresolved outcome: not ready (10)" $?
use recovered; reset; st "s['runs'].append({'id': 77, 'status': 'completed', 'conclusion': 'failure', 'head_sha': '$ATTEMPT', 'path': '.github/workflows/ios-production-delivery.yml', 'html_url': 'u'})"; run check-promotion --env production --pr 161
rc_is 0 && has "RESULT: READY" && has "concluded failure; whether anything reached Apple is for the CTO's reconciliation" && has "record line RECOVERY is present exactly once"; chk "RECOVERY of an operational failure: the same version and build are ready again after the CTO's written NOT-DELIVERED statement (0)" $?
reset; run check-promotion --env production --pr 161
! rc_is 0 && has "no run of the production delivery workflow is listed for the earlier attempt"; chk "an earlier attempt whose run cannot be found is unresolved, not assumed failed" $?
reset; st "s['runs'].append({'id': 78, 'status': 'completed', 'conclusion': 'success', 'head_sha': '$ATTEMPT', 'path': '.github/workflows/ios-production-delivery.yml', 'html_url': 'u'})"; run check-promotion --env production --pr 161
rc_is 10 && has "concluded SUCCESS: the upload is its last step" && has "never replaced" && ! has "RESULT: READY"; chk "an earlier attempt whose run SUCCEEDED delivered: the version is never replaced (10)" $?
reset; st "s['runs'].append({'id': 79, 'status': 'in_progress', 'head_sha': '$ATTEMPT', 'path': '.github/workflows/ios-production-delivery.yml', 'html_url': 'u'})"; run check-promotion --env production --pr 161
rc_is 10 && has "its outcome is UNRESOLVED, no retry while it is in progress" && ! has "RESULT: READY"; chk "an earlier attempt that is still in progress prevents a retry (10)" $?
reset; st "s['runs'].append({'id': 80, 'status': 'completed', 'conclusion': 'failure', 'head_sha': '$ATTEMPT', 'path': '.github/workflows/ios-production-delivery.yml', 'html_url': 'u'}); s['comments']['7218186059']['body']='RECOVERY: NOT-DELIVERED\\nversion 1.0.5+10005005\\nRECOVERY-RECONCILIATION: App Store Connect checked'"; run check-promotion --env production --pr 161
rc_is 10 && has "does not name every earlier attempt"; chk "a recovery statement that does not name the earlier attempt is refused (10)" $?
use ok

echo "== the written decision, the allocation and the pull request"
for cs in "decision by another maintainer|s['comments']['7218186058']['user']['login']='sziller'|not by the designated decision account" \
          "decision edited|s['comments']['7218186058']['updated_at']='2030-01-01T00:00:00Z'|was edited after it was written" \
          "decision names another version|s['comments']['7218186058']['body']='deliver version 1.0.5+10005006 ${ACC:0:12}'|does not name the inherited version" \
          "decision names no accepted delivery|s['comments']['7218186058']['body']='deliver version 1.0.5+10005005'|does not name the accepted staging delivery" \
          "decision by an outsider|s['comments']['7218186058']['author_association']='NONE'|neither an owner, a member nor a collaborator" \
          "tag missing|s['tags']={}|does not exist: a number that Magic never allocated" \
          "tag moved|s['tags']['magic/1.0.5+10005005']='$TIP1'|points at" \
          "draft|s['prs']['161']['isDraft']=True|is a draft" \
          "wrong target (staging)|s['prs']['161']['baseRefName']='staging'|target branch is 'staging' (expected 'production')" \
          "wrong source (development)|s['prs']['161']['headRefName']='development'|(expected 'staging')" \
          "head is not the staging tip|s['refs']['staging']='$TIP1'|is NOT the current tip of staging" \
          "not approved|s['prs']['161']['reviewDecision']='REVIEW_REQUIRED'|review decision is" \
          "failing check|s['prs']['161']['statusCheckRollup'][0]['conclusion']='FAILURE'|not successful" \
          "fork|s['prs']['161']['isCrossRepository']=True|(expected 'staging')"; do
  IFS='|' read -r what code expect <<<"$cs"
  reset; st "$code"; run check-promotion --env production --pr 161
  has "$expect" && ! rc_is 0 && ! has "RESULT: READY"; chk "readiness: $what is not ready" $?
done
for a in COLLABORATOR OWNER MEMBER; do
  reset; st "s['comments']['7218186058']['author_association']='$a'"; run check-promotion --env production --pr 161
  rc_is 0 && has "RESULT: READY"; chk "readiness: the designated account reported as $a is accepted (the workflow token reports COLLABORATOR)" $?
done

echo "== the intentionally refused staging delivery of the head commit (activation, DEC-46): excused narrowly, and nothing else"
# The head of a production promotion is the tip of `staging`; the push that made it started the staging delivery, which a WITHDRAWN staging record refuses at its authorization job.
# That one red check is permanent. The tool excuses exactly it, in a production promotion only, after reading the run, its jobs, the job's log and the staging record at the head.
GATE_JOB='Authorization gate (reads the staging record and the source of this push; no secret)'
printf "NOT AUTHORIZED: G2S-STAGING-STATUS is 'WITHDRAWN', expected 'AUTHORIZED'\n" > "$tmp/refusal.txt"
URL=https://github.com/CadenaBitcoin/signer_app/actions/runs/777001/job
refused() { # the rollup of PR 161 gets the failed gate job of a staging push at the head commit and its skipped siblings; the run, its jobs and the log are readable
  st "
s['prs']['161']['statusCheckRollup'] += [
  {'__typename':'CheckRun','name':'$GATE_JOB','workflowName':'iOS staging delivery','status':'COMPLETED','conclusion':'FAILURE','detailsUrl':'$URL/888001'},
  {'__typename':'CheckRun','name':'Sign (staging)','workflowName':'iOS staging delivery','status':'COMPLETED','conclusion':'SKIPPED','detailsUrl':'$URL/888002'}]
s['run_objs']={'777001':{'id':777001,'head_sha':'$SRC','event':'push','head_branch':'staging','path':'.github/workflows/ios-staging-delivery.yml','status':'completed','conclusion':'failure'}}
s['run_jobs']={'777001':[{'id':888001,'run_id':777001,'name':'$GATE_JOB','conclusion':'failure'},{'id':888002,'run_id':777001,'name':'Sign (staging)','conclusion':'skipped'},{'id':888003,'run_id':777001,'name':'Build (staging)','conclusion':'skipped'}]}
s['job_logs']={'888001':'2026-11-30T17:15:11Z ' + open('$tmp/refusal.txt').read() + '2026-11-30T17:15:11Z ##[error]Process completed with exit code 1.\n'}"
}
use ok; reset; refused; run check-promotion --env production --pr 161
rc_is 0 && has "RESULT: READY" && has "not counted as a failure: the check '$GATE_JOB'" && has "stayed skipped" && has "all successful except the excused one"; chk "the refused staging delivery gate of the head commit is the one failure that does not block readiness (and it is shown, not hidden)" $?
for cs in "another failed check beside it (the compilation)|s['prs']['161']['statusCheckRollup'].append({'__typename':'CheckRun','name':'Build unsigned iOS app (CI validation)','status':'COMPLETED','conclusion':'FAILURE'})|not successful: Build unsigned iOS app (CI validation)" \
          "a failed security check beside it|s['prs']['161']['statusCheckRollup'].append({'__typename':'CheckRun','name':'iOS signing security tests','status':'COMPLETED','conclusion':'FAILURE'})|not successful: iOS signing security tests" \
          "a check still running beside it|s['prs']['161']['statusCheckRollup'].append({'__typename':'CheckRun','name':'Analyze (rust)','status':'IN_PROGRESS','conclusion':None})|not successful: Analyze (rust)" \
          "the gate job cancelled, not failed|s['prs']['161']['statusCheckRollup'][1]['conclusion']='CANCELLED'|did not conclude with FAILURE" \
          "a second failed gate check (only one is excused)|s['prs']['161']['statusCheckRollup'].append(dict(s['prs']['161']['statusCheckRollup'][1], detailsUrl='$URL/888009'))|not successful: Authorization gate" \
          "the check named differently|s['prs']['161']['statusCheckRollup'][1]['name']='Authorization gate (production)'|not successful: Authorization gate (production)" \
          "the check points at another repository|s['prs']['161']['statusCheckRollup'][1]['detailsUrl']='https://github.com/Other/repo/actions/runs/777001/job/888001'|does not point at a job of a run of this repository" \
          "the run is of another commit|s['run_objs']['777001']['head_sha']='$TIP1'|is not a run of the head commit" \
          "the run is not a push|s['run_objs']['777001']['event']='pull_request'|is not a push to staging" \
          "the run is of another branch|s['run_objs']['777001']['head_branch']='development'|is not a push to staging" \
          "the run is of another workflow|s['run_objs']['777001']['path']='.github/workflows/ios-production-delivery.yml'|is not a push to staging" \
          "the run did not fail|s['run_objs']['777001']['conclusion']='success'|did not conclude with failure" \
          "the run cannot be read|del s['run_objs']['777001']|cannot be read" \
          "the jobs cannot be read|del s['run_jobs']['777001']|jobs of the run 777001 cannot be read" \
          "the job is not in the run|s['run_jobs']['777001'][0]['id']=999999|is not the failed authorization job" \
          "a sibling job did something (succeeded)|s['run_jobs']['777001'][1]['conclusion']='success'|did not stay skipped" \
          "a sibling job failed|s['run_jobs']['777001'][2]['conclusion']='failure'|did not stay skipped" \
          "the refusal was for another reason|s['job_logs']['888001']='NOT AUTHORIZED: G2S-STAGING-TOOL-BLOBS is stale\n'|does not show the refusal for the WITHDRAWN staging record" \
          "the log is not there|del s['job_logs']['888001']|log of the job 888001 cannot be read" \
          "the log is not readable (forbidden)|s['faults']['forbidden']=['actions/jobs']|log of the job 888001 cannot be read"; do
  IFS='|' read -r what code expect <<<"$cs"
  use ok; reset; refused; st "$code"; run check-promotion --env production --pr 161
  has "$expect" && ! rc_is 0 && ! has "RESULT: READY"; chk "readiness stays blocked: $what" $?
done
use stgauth; reset; refused; run check-promotion --env production --pr 161
has "does not say WITHDRAWN (it says AUTHORIZED)" && ! rc_is 0 && ! has "RESULT: READY" && has "not successful: Authorization gate"; chk "readiness stays blocked: the staging record at the head commit says AUTHORIZED, not WITHDRAWN" $?
use ok; reset; refused; run check-promotion --env staging --pr 161
has "not successful: Authorization gate" && ! has "not counted as a failure" && ! rc_is 0; chk "the exception exists for a production promotion only: a staging promotion gets no excuse" $?
use ok; reset; run check-promotion --env production --pr 161
rc_is 0 && has "RESULT: READY" && ! has "not counted as a failure"; chk "without such a check nothing is excused or mentioned" $?
echo "== the merge state UNSTABLE (GitHub's word for any non-passing check) is accepted for the excused refusal alone"
use ok; reset; refused; st "s['prs']['161']['mergeStateStatus']='UNSTABLE'"; run check-promotion --env production --pr 161
rc_is 0 && has "RESULT: READY" && has "merge state is MERGEABLE / UNSTABLE, accepted: its only cause is the excused staging refusal" && has "not counted as a failure"; chk "READY: an approved, mergeable production promotion that is UNSTABLE only because of the excused staging refusal" $?
for cs in "UNSTABLE without any excused check (all checks successful)|s['prs']['161']['mergeStateStatus']='UNSTABLE'; s['prs']['161']['statusCheckRollup']=[c for c in s['prs']['161']['statusCheckRollup'] if c['conclusion']=='SUCCESS']|merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" \
          "UNSTABLE with another failed check beside the excused one|s['prs']['161']['mergeStateStatus']='UNSTABLE'; s['prs']['161']['statusCheckRollup'].append({'__typename':'CheckRun','name':'Build unsigned iOS app (CI validation)','status':'COMPLETED','conclusion':'FAILURE'})|merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" \
          "UNSTABLE with a check still running beside the excused one|s['prs']['161']['mergeStateStatus']='UNSTABLE'; s['prs']['161']['statusCheckRollup'].append({'__typename':'CheckRun','name':'Analyze (rust)','status':'IN_PROGRESS','conclusion':None})|merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" \
          "UNSTABLE but not approved|s['prs']['161']['mergeStateStatus']='UNSTABLE'; s['prs']['161']['reviewDecision']='REVIEW_REQUIRED'|merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" \
          "UNSTABLE but changes requested|s['prs']['161']['mergeStateStatus']='UNSTABLE'; s['prs']['161']['reviewDecision']='CHANGES_REQUESTED'|merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" \
          "UNSTABLE but in conflict|s['prs']['161']['mergeStateStatus']='UNSTABLE'; s['prs']['161']['mergeable']='CONFLICTING'|merge state is CONFLICTING / UNSTABLE (expected MERGEABLE / CLEAN)" \
          "UNSTABLE with an excuse that does not hold (the run is of another commit)|s['prs']['161']['mergeStateStatus']='UNSTABLE'; s['run_objs']['777001']['head_sha']='$TIP1'|merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" \
          "BLOCKED beside the excused refusal|s['prs']['161']['mergeStateStatus']='BLOCKED'|merge state is MERGEABLE / BLOCKED (expected MERGEABLE / CLEAN)" \
          "BEHIND beside the excused refusal|s['prs']['161']['mergeStateStatus']='BEHIND'|merge state is MERGEABLE / BEHIND (expected MERGEABLE / CLEAN)" \
          "DIRTY beside the excused refusal|s['prs']['161']['mergeStateStatus']='DIRTY'|merge state is MERGEABLE / DIRTY (expected MERGEABLE / CLEAN)" \
          "HAS_HOOKS beside the excused refusal|s['prs']['161']['mergeStateStatus']='HAS_HOOKS'|merge state is MERGEABLE / HAS_HOOKS (expected MERGEABLE / CLEAN)" \
          "UNKNOWN beside the excused refusal|s['prs']['161']['mergeStateStatus']='UNKNOWN'|merge state is MERGEABLE / UNKNOWN (expected MERGEABLE / CLEAN)"; do
  IFS='|' read -r what code expect <<<"$cs"
  use ok; reset; refused; st "$code"; run check-promotion --env production --pr 161
  has "$expect" && ! rc_is 0 && ! has "RESULT: READY"; chk "readiness stays blocked: $what" $?
done
use stgauth; reset; refused; st "s['prs']['161']['mergeStateStatus']='UNSTABLE'"; run check-promotion --env production --pr 161
has "merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" && ! rc_is 0 && ! has "RESULT: READY"; chk "readiness stays blocked: UNSTABLE with the staging record AUTHORIZED at the head commit" $?
use ok; reset; refused; st "s['prs']['161']['mergeStateStatus']='UNSTABLE'"; run check-promotion --env staging --pr 161
has "merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" && ! rc_is 0 && ! has "RESULT: READY"; chk "UNSTABLE is accepted for a production promotion only: a staging promotion gets no such allowance" $?
use ok; reset; st "s['prs']['161']['mergeStateStatus']='UNSTABLE'"; run check-promotion --env production --pr 161
has "merge state is MERGEABLE / UNSTABLE (expected MERGEABLE / CLEAN)" && ! rc_is 0 && ! has "RESULT: READY"; chk "UNSTABLE alone, with every check successful, is not accepted" $?

grep -F "STAGING_REFUSAL_JOB = \"$GATE_JOB\"" "$tool" >/dev/null && python3 -I - "$root/.github/workflows/ios-staging-delivery.yml" "$GATE_JOB" <<'PY'
import sys, yaml
j = yaml.safe_load(open(sys.argv[1]))["jobs"]["authorize"]["name"]
sys.exit(0 if j == sys.argv[2] else 1)
PY
chk "the job name the tool excuses is the name of the staging workflow's authorize job (they cannot drift apart unnoticed)" $?
printf 'G2S-STAGING-STATUS: WITHDRAWN\nG2S-STAGING-OPERATION: sign-verify-and-upload\n' > "$tmp/withdrawn.record"
gate_says="$(bash "$root/tool/check_staging_authorization.sh" --record "$tmp/withdrawn.record" --head "$(git -C "$root" rev-parse HEAD)" --remote https://example.invalid/x.git --bundle-id com.app.cadenabitcoin.staging --team-id D65458CPDP --tools-root "$root" --repo "$root" 2>&1)"
line="$(sed -n 's/^STAGING_REFUSAL_LINE = "\(.*\)"  .*$/\1/p' "$tool")"
[ -n "$line" ] && printf '%s\n' "$gate_says" | grep -Fx -- "$line" >/dev/null; chk "the refusal line the tool looks for is, word for word, what the REAL staging gate writes for a WITHDRAWN record" $?

echo "== the production signing environment (DP-06) and the credentials"
for cs in "branch still development (the GitHub setting has not been changed)|${E_PRD}['branches']=['development']|deployment branches ['development'] (expected exactly ['production'])" \
          "extra branch|${E_PRD}['branches']=['production','development']|deployment branches" \
          "no reviewers|${E_PRD}['reviewers']=0|0 required reviewer" \
          "admin bypass|${E_PRD}['admin_bypass']=True|administrators can bypass" \
          "unrestricted|${E_PRD}['custom']=False|not restricted to a custom branch list"; do
  IFS='|' read -r what code expect <<<"$cs"
  reset; st "$code"; run check-promotion --env production --pr 161
  rc_is 10 && has "$expect" && ! has "RESULT: READY"; chk "readiness: $what -> not ready (10)" $?
done
reset; st "${E_STG}['reviewers']=0; ${E_STG}['branches']=['development']"; run check-promotion --env production --pr 161
rc_is 0 && has "RESULT: READY"; chk "the STAGING environment's protection does not affect production readiness (and the staging tests are unchanged)" $?
reset; st "${E_PRD}[\"items\"].update({'$P8': sec()})"; run check-promotion --env production --pr 161
rc_is 11 && has "is already present in" && has "RESULT: NOT READY"; chk "a designated name already in the production environment: unexpected state (11), never overwritten" $?
reset; st "${E_STG}[\"items\"].update({'$P8': sec()})"; run check-promotion --env production --pr 161
rc_is 11 && has "environment ios-hosted-signing-stg (staging)"; chk "a designated name in the STAGING environment blocks production too (11): one credential at a time" $?
reset; st "s['runs'].append({'id': 8, 'status': 'queued', 'path': '.github/workflows/ios-production-delivery.yml', 'html_url': 'u'})"; run check-promotion --env production --pr 161
rc_is 10 && has "conflicting signing-workflow run"; chk "a queued run of the production delivery workflow blocks readiness (10)" $?
reset; st "s['runs'].append({'id': 9, 'status': 'in_progress', 'path': '.github/workflows/ios-staging-delivery.yml', 'html_url': 'u'})"; run check-promotion --env production --pr 161
rc_is 10 && has "conflicting signing-workflow run"; chk "a running staging delivery blocks production readiness too (10)" $?

echo "== readiness executes no candidate code"
cp -R "$tmp/repos/ok" "$tmp/repos/dirty"; echo "# changed locally" >> "$tmp/repos/dirty/tool/production_inheritance.py"; CUR=dirty
reset; run check-promotion --env production --pr 161
rc_is 10 && has "tool/production_inheritance.py of this checkout is not byte-identical to the one at the candidate commit" && has "will NOT execute the candidate's code"; chk "a locally modified inheritance tool is refused (10): the tool never falls back to running a copy that is not the candidate's" $?
cp -R "$tmp/repos/ok" "$tmp/repos/dirty2"; echo "# changed locally" >> "$tmp/repos/dirty2/tool/check_production_authorization.sh"; CUR=dirty2
reset; run check-promotion --env production --pr 161
rc_is 10 && has "tool/check_production_authorization.sh of this checkout is not byte-identical"; chk "a locally modified production gate is refused (10)" $?
use ok

echo "== provision --env production"
reset; run provision --env production --repo $REPO --pr 161 --dry-run
rc_is 0 && has "DRY RUN: would upload APPLE_API_KEY_P8, APPLE_API_KEY_ID, APPLE_API_ISSUER_ID into ios-hosted-signing only" && [ "$(writes)" -eq 0 ]; chk "a dry run on a ready promotion reports the plan for ios-hosted-signing only (0), reads no key, writes nothing" $?
reset; run provision --env production --repo $REPO --pr 161
rc_is 2; chk "without a terminal, production provisioning is refused (2)" $?
reset; st "s['login']='mallory'"; run provision --env production --repo $REPO --pr 161 --dry-run
rc_is 0 && has "provisioning and removal are performed by CadenaWizard" && [ "$(writes)" -eq 0 ]; chk "another account is told, in a dry run, that a real run would be refused" $?
reset; st "s['login']='mallory'"; tty -- provision --env production --repo $REPO --pr 161 --source $SRC --target $PTIP --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 12 && [ "$(writes)" -eq 0 ]; chk "another account (not the CTO's) is refused (12) on a terminal: custody is the CTO's alone" $?
use withdrawn; reset; tty -- provision --env production --repo $REPO --pr 161 --source $SRC --target $PTIP --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "Nothing was uploaded. No credential was read" && [ "$(writes)" -eq 0 ]; chk "a withdrawn production authorization refuses provisioning (10), no write" $?
use ok; reset; st "${E_PRD}['branches']=['development']"; tty -- provision --env production --repo $REPO --pr 161 --source $SRC --target $PTIP --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "expected exactly ['production']" && [ "$(writes)" -eq 0 ]; chk "while the environment still permits the branch development, provisioning is refused (10): the setting must be changed first, by the CTO" $?
reset; tty -- provision --env production --repo $REPO --pr 161 --source $SRC --target $TIP1 --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "STALE" && [ "$(writes)" -eq 0 ]; chk "a stale target commit refuses provisioning (10)" $?
reset; tty "$STG" -- provision --env production --repo $REPO --pr 161 --source $SRC --target $PTIP --p8-file /nonexistent/never-read --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "Not confirmed" && [ "$(writes)" -eq 0 ]; chk "confirming the STAGING environment's name does not confirm production (10), and no key file is read" $?
reset; st "s['faults']['drift']={'after_pr_views':2,'path':['refs','production'],'value':'$TIP1'}"
tty "$PRD" -- provision --env production --repo $REPO --pr 161 --source $SRC --target $PTIP --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && has "changed while the values were being read" && [ "$(writes)" -eq 0 ]; chk "the production branch moving after the check, before the first upload: refused (10), nothing uploaded" $?
reset; st "s['faults']['drift']={'after_pr_views':2,'path':['refs','staging'],'value':'$TIP1'}"
tty "$PRD" -- provision --env production --repo $REPO --pr 161 --source $SRC --target $PTIP --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && [ "$(writes)" -eq 0 ]; chk "the staging branch (the source) moving: refused (10), nothing uploaded" $?
reset; st "s['faults']['drift']={'after_pr_views':1,'path':['runs'],'value':[{'id':9,'status':'queued','path':'.github/workflows/ios-production-delivery.yml','html_url':'u'}]}"
tty "$PRD" -- provision --env production --repo $REPO --pr 161 --source $SRC --target $PTIP --p8-file "$P8FILE" --key-id-file "$KIDFILE" --issuer-id-file "$ISSFILE"
rc_is 10 && [ "$(writes)" -eq 0 ]; chk "a production delivery run appearing after the check: refused (10), nothing uploaded" $?

echo "== provision: success, exact operations, confidentiality; then status, verify, cleanup and verified absence"
reset; tty "$PRD" "$S_KID" "$S_ISS" -- provision --env production --repo $REPO --pr 161 --source $SRC --target $PTIP --p8-file "$P8FILE"
rc_is 0 && has "PROVISIONED" && has "EXPOSURE: began" && has "AUDIT "; chk "interactive production provisioning with hidden prompts succeeds (0)" $?
[ "$(secrets_in "s['envs']['$PRD']['items']")" = "$ISS,$KID,$P8,UNRELATED_SECRET" ]; chk "exactly the three designated names are now in ios-hosted-signing, beside the unrelated one" $?
[ "$(secrets_in "s['envs']['$STG']['items']")" = "UNRELATED_SECRET" ] && [ "$(secrets_in "s['repo_actions']")" = "UNRELATED_REPO_SECRET" ]; chk "nothing was placed in the staging environment or at repository scope" $?
python3 -I - "$FAKE_GH_LOG" "$REPO" "$PRD" "$want_p8" "$want_kid" "$want_iss" <<'PY'
import json, sys
log, repo, env, p8, kid, iss = sys.argv[1:7]
sets = [json.loads(l) for l in open(log) if json.loads(l)["argv"][:2] == ["secret", "set"]]
want = [(["secret", "set", n, "--env", env, "--repo", repo], h) for n, h in (("APPLE_API_KEY_P8", p8), ("APPLE_API_KEY_ID", kid), ("APPLE_API_ISSUER_ID", iss))]
sys.exit(0 if [(e["argv"], e["stdin_sha256"]) for e in sets] == want and not any(e["debug_env"] for e in map(json.loads, open(log))) else 1)
PY
chk "three 'gh secret set' calls, in order, into ios-hosted-signing, with no value in any argument, each carrying exactly the right value on standard input" $?
[ "$(calls secret delete)" -eq 0 ]; chk "nothing was deleted" $?
leak=0; for s in "${SENTINELS[@]}"; do grep -rqF -- "$s" "$tmp/out" "$FAKE_GH_LOG" "$FAKE_GH_STATE" && leak=1; done
[ "$leak" -eq 0 ]; chk "no credential value appears in the terminal transcript, in the argument log, or in the state" $?
has "op=provision" && has "result=provisioned" && has "operator=CadenaWizard" && has "env=ios-hosted-signing"; chk "the audit line names the operator, the production environment, the operation and the result" $?
run verify --env production --expect present --pr 161 --source $SRC --target $PTIP
rc_is 0 && has "RESULT: PRESENT" && has "The promotion is unchanged since it was checked" && has "bound implementation identity WORKFLOW-BLOB matches"; chk "verify --env production --expect present --pr ... re-checks the promotion with the credentials in place (0)" $?
run status
rc_is 0 && has "PRESENT" && has "EXPOSURE: began"; chk "status shows the presence and the exposure start" $?
run verify --expect absent
rc_is 11 && has "RESULT: NOT ABSENT"; chk "verify --expect absent says NOT ABSENT while they are present (11)" $?
st "${E_STG}[\"items\"].update({'KEEP_ME': sec()})"
tty -- cleanup --env production --repo $REPO
rc_is 0 && has "CLEANUP COMPLETE" && has "Absence is VERIFIED"; chk "production cleanup removes the three and verifies absence (0)" $?
[ "$(secrets_in "s['envs']['$PRD']['items']")" = "UNRELATED_SECRET" ] && [ "$(secrets_in "s['envs']['$STG']['items']")" = "KEEP_ME,UNRELATED_SECRET" ]; chk "only the designated names of ios-hosted-signing were removed: unrelated secrets and the other environment are untouched" $?
[ "$(calls secret delete)" -eq 3 ]; chk "exactly three deletions" $?
run verify --expect absent
rc_is 0 && has "RESULT: VERIFIED ABSENT"; chk "independent verification of absence (verify --expect absent): VERIFIED ABSENT from both signing environments and every other scope (0)" $?
reset; provisioned; run cleanup --env production --repo $REPO --dry-run
rc_is 0 && has "PLAN: would remove" && [ "$(calls secret delete)" -eq 0 ]; chk "a cleanup dry run only reports the plan" $?

echo "== the staging side is unchanged by this package"
use ok; CUR=ok
git -C "$tmp/repos/ok" show HEAD:tool/check_staging_authorization.sh | cmp -s - "$root/tool/check_staging_authorization.sh"; chk "the staging gate used by the fixtures is the committed one (this package does not touch it)" $?

echo "== no credential value anywhere"
cat "$FAKE_GH_LOG" >> "$tmp/all.log"
leak=0; for s in "${SENTINELS[@]}"; do grep -rqF -- "$s" "$tmp/out" "$tmp/all.log" "$FAKE_GH_STATE" "$tmp/bin" "$tmp/repos" && leak=1 && echo "     leaked: $s"; done
[ "$leak" -eq 0 ]; chk "no synthetic credential value in any transcript, argument log, state file or repository copy of the whole run" $?
[ -z "$(ls -A "$tmp/tmpdir")" ]; chk "no temporary export, record copy or simulation directory remained after any command" $?

echo
echo "passed: $pass, failed: $failed"
[ "$failed" -eq 0 ]
