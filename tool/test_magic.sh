#!/usr/bin/env bash
# Credential-free tests of Magic: tool/magic.py and .github/workflows/magic.yml (docs/60-operations/magic-runbook.adoc).
#
#   tool/test_magic.sh
#
# A stand-in for `gh` (tool/fixtures/magic/fake_gh.py) simulates the repository's tags and releases under a file lock, so concurrent allocators race
# the way concurrent workflow runs do. No network, no token, no Flutter build: what these tests prove is the allocation, the version applied to the
# runner's pubspec.yaml, the publication and the shape of the workflow. They do not prove GitHub's own behavior (for example its permission model) or
# the Android build, which the existing build and verification tools already do. Exit 0 only if every check passes.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$(python3 -I -c 'import sys; print(sys.executable)')"   # one real interpreter: a version-manager shim would slow every one of the processes below
python3() { "$PY" "$@"; }
tool="$root/tool/magic.py"; wf="$root/.github/workflows/magic.yml"; fx="$root/tool/fixtures/magic"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/magic-test.XXXXXX")"
# A run that ends before its summary (an `exit`, an abort) is a failure, never a pass: the trap keeps the exit status only of a run that completed.
complete=0
trap 'rc=$?; rm -rf "$tmp"; [ "$complete" -eq 1 ] || { echo "FAIL the test run ended before its summary (status $rc)"; exit 1; }; exit "$rc"' EXIT
pass=0; failed=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { failed=$((failed + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || echo "     $2"; }
chk() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1" "${3:-}"; fi; }
# A block of Python assertions. A traceback, a non-zero exit, a block that does not run to its end (an early sys.exit, an abort) and a block that
# runs no assertion at all are failures of THIS run, not a silent absence of assertions: an end marker is appended to the block, and its absence is noticed.
# $pyt_ok is the number of `ok` lines of the last block.
END_MARK="--end-of-python-block--"; pyt_ok=0
pyt() {
  local out rc n_bad
  out="$( { cat; printf '\nprint("%s")\n' "$END_MARK"; } | python3 -I - "$@" 2>&1 )"; rc=$?
  printf '%s\n' "$out" | grep -vxF -- "$END_MARK"
  pyt_ok="$(grep -c '^ok   ' <<<"$out")"; n_bad="$(grep -c '^FAIL ' <<<"$out")"
  pass=$((pass + pyt_ok)); failed=$((failed + n_bad))
  [ "$rc" -eq 0 ] || bad "a Python test block exited with status $rc" "$(tail -3 <<<"$out" | tr '\n' ' ')"
  grep -qxF -- "$END_MARK" <<<"$out" || bad "a Python test block did not run to its end"
  [ $((pyt_ok + n_bad)) -gt 0 ] || bad "a Python test block ran no assertion"
}
# The helpers below run inside $( ) or as statements whose status nothing reads: a helper that fails records a fault, and a run with a fault fails.
faults="$tmp/helper_faults"
fault() { printf '%s\n' "$*" >> "$faults"; }

mkdir -p "$tmp/bin"
printf '#!/bin/sh\nexec "%s" -I "%s/fake_gh.py" "$@"\n' "$PY" "$fx" > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" FAKE_GH_STATE="$tmp/state.json" FAKE_GH_LOG="$tmp/log" PYTHONDONTWRITEBYTECODE=1
REPO=CadenaBitcoin/signer_app
SHA1="$(printf 'a%.0s' $(seq 1 40))"; SHA2="$(printf 'b%.0s' $(seq 1 40))"; SHA3="$(printf 'c%.0s' $(seq 1 40))"
cat > "$tmp/prelude.py" <<'EOF'
import importlib.util, json, os, sys, types
spec = importlib.util.spec_from_file_location("magic", sys.argv[1]); M = importlib.util.module_from_spec(spec); spec.loader.exec_module(M)
def t(desc, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + desc + ("" if cond else "   " + str(detail)))
def refused(fn, *a, **kw):
    try:
        fn(*a, **kw)
    except M.Refused:
        return True
    return False
EOF
reset() { echo "{\"repo\": \"$REPO\", \"refs\": {}, \"releases\": {}, \"faults\": {}}" > "$FAKE_GH_STATE"; : > "$FAKE_GH_LOG"; }
st() { python3 -I - "$FAKE_GH_STATE" "$1" <<'PY' || fault "st failed: $1"
import json, sys
s = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(s, open(sys.argv[1], "w"))
PY
}
jq_() { python3 -I - "$FAKE_GH_STATE" "$1" <<'PY' || fault "jq_ failed: $1"
import json, sys
s = json.load(open(sys.argv[1])); print(eval(sys.argv[2]))
PY
}
calls() { python3 -I - "$FAKE_GH_LOG" "$@" <<'PY' || fault "calls failed: $*"
import json, sys
w = sys.argv[2:]; print(sum(1 for l in open(sys.argv[1]) if json.loads(l)[:len(w)] == w))
PY
}
OUT=""; RC=0
mag() { OUT="$(python3 -I "$tool" "$@" 2>&1)"; RC=$?; }
has() { grep -qF -- "$1" <<<"$OUT"; }
pubspec() { printf 'name: signer\ndescription: x\n\n# the version\nversion: %s  # reviewed\nenvironment:\n  sdk: ^3.9.2\n' "$1" > "$tmp/pubspec.yaml"; }
allocate() { GITHUB_OUTPUT="$tmp/gh_output" mag allocate --repo "$REPO" --sha "$1" --pubspec "$tmp/pubspec.yaml"; }

echo "== the harness detects its own failures (Issue #203)"
# Each case runs the real `pyt` or helper on a synthetic block in a subshell with its own counters, so nothing reaches the counters of this run.
sel() { ( pass=0; failed=0; pyt <<<"$1" >/dev/null 2>&1; echo "$pass $failed" ); }
sel_failed() { local p f; read -r p f <<<"$(sel "$1")"; echo "${f:-none}"; }
[ "$(sel 'print("ok   one")')" = "1 0" ]; chk "a block of passing assertions counts as passes and no failure" $?
[ "$(sel $'print("ok   one")\nprint("FAIL two")')" = "1 1" ]; chk "an assertion that FAILS is still counted as a failure (the intentional negative cases are unchanged)" $?
[ "$(sel_failed $'print("ok   one")\nraise RuntimeError("boom")')" -ge 1 ]; chk "an uncaught exception after some passes is a failure" $?
[ "$(sel_failed 'print(sys.argv)')" -ge 1 ]; chk "the original defect, a block that uses sys without importing it (NameError), is a failure" $?
[ "$(sel_failed $'import sys\nprint("ok   one")\nsys.exit(0)')" -ge 1 ]; chk "a block that stops early with status 0 is a failure (it did not run to its end)" $?
[ "$(sel_failed 'pass')" -ge 1 ]; chk "a block that runs no assertion is a failure" $?
echo '{}' > "$tmp/selftest_state.json"
( faults="$tmp/selftest_faults"; : > "$faults"; FAKE_GH_STATE="$tmp/selftest_state.json"; jq_ "1/0" >/dev/null 2>&1; [ -s "$faults" ] ); chk "a failing jq_ records a helper fault" $?
( faults="$tmp/selftest_faults2"; : > "$faults"; FAKE_GH_STATE="$tmp/selftest_state.json"; st "raise RuntimeError('x')" >/dev/null 2>&1; [ -s "$faults" ] ); chk "a failing st records a helper fault" $?
( faults="$tmp/selftest_faults3"; : > "$faults"; FAKE_GH_LOG="$tmp/no-such-log"; calls release >/dev/null 2>&1; [ -s "$faults" ] ); chk "a failing calls records a helper fault" $?
# A copy of this script that ends right before this section must NOT pass: the trap turns an unfinished run into a failure.
sed -e "s|^root=.*|root='$root'|" -e 's|^echo "== the harness detects its own failures.*|exit 0|' "${BASH_SOURCE[0]}" > "$tmp/truncated.sh"
bash "$tmp/truncated.sh" >"$tmp/truncated.out" 2>&1; rc_trunc=$?
[ "$rc_trunc" -ne 0 ] && grep -qF "ended before its summary" "$tmp/truncated.out"; chk "a run that ends early (exit 0 before the summary) fails instead of passing" $? "status $rc_trunc"

echo "== the numbering (DEC-30)"
pyt "$tool" "$tmp/prelude.py" <<'PY'
import sys
exec(open(sys.argv[2]).read())
nb, base = M.next_build, M.base_of
t("DEC-30 example: version 2.1.34, revision 65 is build 20134065", base(2, 1, 34) + 65 == 20134065)
t("the demonstrated 1.0.5, revision 2 is 10005002", base(1, 0, 5) + 2 == 10005002)
t("first allocation after pubspec 1.0.5+10005002 is 10005003", nb((1, 0, 5), 10005002, []) == 10005003)
t("consecutive allocations continue: after 10005003 and 10005004 comes 10005005", nb((1, 0, 5), 10005002, [10005003, 10005004]) == 10005005)
t("existing allocations above the pubspec number win", nb((1, 0, 5), 10005002, [10005009]) == 10005010)
t("a pubspec number above the allocations wins (a reviewed change declared it)", nb((1, 0, 5), 10005010, [10005003]) == 10005011)
t("a new patch version restarts at revision 1, above every earlier build", nb((1, 0, 6), 10005002, [10005003]) == 10006001)
t("a new version declared as 1.0.6+10006000 starts at 10006001", nb((1, 0, 6), 10006000, []) == 10006001)
t("a legacy 7-digit pubspec build (1.0.4+1000035) starts the DEC-30 sequence of its version", nb((1, 0, 4), 1000035, []) == 10004001)
t("allocations of other versions do not count", nb((1, 0, 5), 10005002, [10006050, 10004999]) == 10005003)
t("every number is above the highest published Android versionCode (1000035)", nb((1, 0, 5), 10005002, []) > 1000035)
t("a version whose 999 revisions are consumed is refused", refused(nb, (1, 0, 5), 10005999, []))
t("a pubspec build above the band of its own version is refused", refused(nb, (1, 0, 5), 10006001, []))
t("minor 100, major 10 and major 0 are outside the established numbering", refused(base, 1, 100, 0) and refused(base, 10, 0, 0) and refused(base, 0, 1, 0))
refs = ["refs/tags/magic/1.0.5+10005003", "refs/tags/magic/junk", "refs/tags/magic/1.0.5+x", "refs/tags/other/1.0.5+10005009", "refs/heads/magic/1.0.5+10005010"]
t("only well-formed Magic tags are allocations", M.consumed_from_refs(refs) == [10005003])
PY
[ "$pyt_ok" -ge 15 ]; chk "the DEC-30 numbering section really ran its assertions (at least 15 ok lines, got $pyt_ok)" $?

echo "== apply: only the build number of this runner's pubspec.yaml"
pubspec "1.0.5+10005002"; cp "$tmp/pubspec.yaml" "$tmp/pubspec.orig"
mag apply --build 10005003 --pubspec "$tmp/pubspec.yaml"
rc=$RC; d="$(diff "$tmp/pubspec.orig" "$tmp/pubspec.yaml")"
[ "$rc" -eq 0 ] && [ "$(grep -c '^[<>]' <<<"$d")" -eq 2 ] && grep -q '^> version: 1.0.5+10005003  # reviewed$' <<<"$d"; chk "exactly one line changes: the build number; the version name, the comment and every other line are untouched" $?
mag apply --build 10006001 --pubspec "$tmp/pubspec.yaml"
[ "$RC" -ne 0 ] && grep -q '+10005003' "$tmp/pubspec.yaml"; chk "a build number of another version is refused and the file is unchanged" $?
printf 'version: 1.0.5+1\nversion: 1.0.5+2\n' > "$tmp/two.yaml"; mag apply --build 10005003 --pubspec "$tmp/two.yaml"
[ "$RC" -ne 0 ]; chk "a pubspec.yaml without exactly one version line is refused" $?
printf 'version: 1.0.5\n' > "$tmp/nobuild.yaml"; mag apply --build 10005003 --pubspec "$tmp/nobuild.yaml"
[ "$RC" -ne 0 ]; chk "a version without a build number is refused" $?

echo "== allocate: persistence, consecutive numbers, source identification"
reset; pubspec "1.0.5+10005002"; rm -f "$tmp/gh_output"
allocate "$SHA1"
[ "$RC" -eq 0 ] && has "allocated magic/1.0.5+10005003"; chk "the first allocation is 10005003, the number after the last consumed one (0)" $?
[ "$(jq_ "s['refs']['refs/tags/magic/1.0.5+10005003']")" = "$SHA1" ]; chk "the tag is created and points at the exact source commit" $?
grep -qx 'build=10005003' "$tmp/gh_output" && grep -qx 'tag=magic/1.0.5+10005003' "$tmp/gh_output" && grep -qx "source=$SHA1" "$tmp/gh_output" && grep -qx 'version=1.0.5' "$tmp/gh_output"; chk "the version, build, tag and source are handed to the next jobs" $?
allocate "$SHA2"
[ "$RC" -eq 0 ] && has "allocated magic/1.0.5+10005004" && [ "$(jq_ "s['refs']['refs/tags/magic/1.0.5+10005003']")" = "$SHA1" ]; chk "the next run continues from the persisted state (10005004); the earlier tag is untouched" $?
[ "$(jq_ "len(s['releases'])")" = "0" ]; chk "an allocation alone creates no release: allocated is not delivered" $?
allocate "$SHA3"
[ "$RC" -eq 0 ] && has "allocated magic/1.0.5+10005005"; chk "numbers of builds that never delivered stay consumed: the third run takes 10005005, not a reused number" $?
[ "$(calls api -X POST)" -eq 3 ] && [ "$(calls release)" -eq 0 ]; chk "allocation only reads the tag list and creates one tag per run" $?

echo "== allocate: concurrent runs"
reset; pubspec "1.0.5+10005002"
st "s['faults']['inject_before_create'] = ['magic/1.0.5+10005003']"
allocate "$SHA1"
[ "$RC" -eq 0 ] && has "was taken by a concurrent run" && has "allocated magic/1.0.5+10005004" && [ "$(jq_ "s['refs']['refs/tags/magic/1.0.5+10005003']")" = "ffffffffffffffffffffffffffffffffffffffff" ]; chk "a number taken between listing and creating is not overwritten: the run takes the next one" $?
reset; pubspec "1.0.5+10005002"
for i in 1 2 3 4 5 6 7 8; do
  ( GITHUB_OUTPUT="$tmp/par_$i" python3 -I "$tool" allocate --repo "$REPO" --sha "$(python3 -c "print('$i' * 40)")" --pubspec "$tmp/pubspec.yaml" > "$tmp/par_out_$i" 2>&1; echo $? > "$tmp/par_rc_$i" ) &
done
wait
rcs="$(cat "$tmp"/par_rc_* | sort | uniq -c | tr -s ' ' | tr '\n' ';')"
nums="$(jq_ "','.join(sorted(r.split('+')[1] for r in s['refs']))")"
[ "$rcs" = " 8 0;" ] && [ "$nums" = "10005003,10005004,10005005,10005006,10005007,10005008,10005009,10005010" ]; chk "eight simultaneous runs get eight different, consecutive numbers (rc: $rcs numbers: $nums)" $?
[ -z "$(cat "$tmp"/par_[0-9] | grep '^build=' | sort | uniq -d)" ] && [ "$(cat "$tmp"/par_[0-9] | grep -c '^build=')" -eq 8 ]; chk "no two runs were told the same number (each run's own output lists a different build)" $?

echo "== allocate: fail closed"
reset; pubspec "1.0.5+10005002"; st "s['faults']['list_fail'] = True"; allocate "$SHA1"
[ "$RC" -ne 0 ] && has "nothing is allocated" && [ "$(jq_ "len(s['refs'])")" = "0" ] && [ "$(calls api -X POST)" -eq 0 ]; chk "if the existing allocations cannot be listed, nothing is created" $?
reset; st "s['faults']['create_fail'] = True"; allocate "$SHA1"
[ "$RC" -ne 0 ] && [ "$(calls api -X POST)" -eq 1 ]; chk "a creation error other than 'already exists' stops at once (no blind retry)" $?
reset; st "s['faults']['wrong_target'] = True"; allocate "$SHA1"
[ "$RC" -ne 0 ] && has "cannot be trusted"; chk "a tag that does not point at the source commit is not accepted as an allocation" $?
reset; allocate "not-a-sha"; [ "$RC" -ne 0 ] && [ "$(calls api)" -eq 0 ]; chk "a malformed source commit is refused before GitHub is called" $?
reset; pubspec "1.0.5+10005999"; allocate "$SHA1"; [ "$RC" -ne 0 ] && has "consumed"; chk "an exhausted version is refused" $?

echo "== publish"
APK="$tmp/app.apk"; head -c 4096 /dev/urandom > "$APK"; printf 'variant=android-staging-apk\ncommit=%s\n' "$SHA1" > "$tmp/evidence.txt"
manifest() { # TAG-VERSION BUILD  [python expression mutating m]
  python3 -I - "$APK" "$SHA1" "$1" "$2" "${3:-pass}" > "$tmp/manifest.json" <<'PY' || fault "manifest failed: $*"
import hashlib, json, sys
apk, sha, name, build, mutate = sys.argv[1:6]
m = {"schema": "cadena-build-manifest/2", "variant": "android-staging-apk", "platform": "android", "kind": "apk", "environment": "staging",
     "source": {"commit": sha, "origin": "MANUALLY GENERATED"}, "ci": {"workflow": "Magic"},
     "version": {"pubspec": "%s+%s" % (name, build), "name": name, "platform_build_number": int(build)},
     "application": {"id": "com.cadenabitcoin.mobile.signer.staging", "display_name": "Cadena Signer STAGING"},
     "artifact": {"sha256": hashlib.sha256(open(apk, "rb").read()).hexdigest()},
     "signing": {"status": "debug", "signer_cert_sha256": "ab" * 32}, "distribution": {"distributable": False, "binary_retained": False}}
exec(mutate)
print(json.dumps(m))
PY
}
publish() { mag publish --repo "$REPO" --tag "$1" --sha "$SHA1" --apk "$APK" --manifest "$tmp/manifest.json" --evidence "$tmp/evidence.txt" --run-url "https://example.invalid/run/1"; }
reset; pubspec "1.0.5+10005002"; allocate "$SHA1"; manifest 1.0.5 10005003
publish magic/1.0.5+10005003
[ "$RC" -eq 0 ] && has "published pre-release magic/1.0.5+10005003"; chk "a verified build is published (0)" $?
[ "$(jq_ "s['releases']['magic/1.0.5+10005003']['draft']")" = "False" ] && [ "$(jq_ "s['releases']['magic/1.0.5+10005003']['prerelease']")" = "True" ]; chk "it is a PRE-release, and public only after every asset was uploaded (created as a draft, then published)" $?
python3 -I - "$FAKE_GH_LOG" <<'PY'
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1])]
create = [c for c in calls if c[:2] == ["release", "create"]]
edit = [c for c in calls if c[:2] == ["release", "edit"]]
ok = len(create) == 1 and "--draft" in create[0] and "--verify-tag" in create[0] and len(edit) == 1 and calls.index(create[0]) < calls.index(edit[0])
sys.exit(0 if ok else 1)
PY
chk "the release is created with --draft and --verify-tag, and published by a separate step afterwards" $?
[ "$(jq_ "sorted(a['name'] for a in s['releases']['magic/1.0.5+10005003']['assets'])")" = "['SHA256SUMS.txt', 'cadena-signer-staging-1.0.5-10005003.apk', 'cadena-signer-staging-1.0.5-10005003.evidence.txt', 'cadena-signer-staging-1.0.5-10005003.manifest.json']" ]; chk "assets: the APK, its build manifest, its evidence and SHA256SUMS.txt" $?
apk_sha="$(sha256sum "$APK" | cut -d' ' -f1)"
[ "$(jq_ "[a['sha256'] for a in s['releases']['magic/1.0.5+10005003']['assets'] if a['name'].endswith('.apk')][0]")" = "$apk_sha" ]; chk "the published APK is byte-identical to the verified one" $?
[ "$(jq_ "'NOT PRODUCTION' in s['releases']['magic/1.0.5+10005003']['title'] and 'STAGING' in s['releases']['magic/1.0.5+10005003']['title']")" = "True" ]; chk "the title says STAGING and NOT PRODUCTION" $?
n="$(jq_ "s['releases']['magic/1.0.5+10005003']['notes']")"
grep -qF "$SHA1" <<<"$n" && grep -qF "10005003" <<<"$n" && grep -qF "$apk_sha" <<<"$n" && grep -qF "$(printf 'ab%.0s' $(seq 1 32))" <<<"$n" && grep -qF "NOT production" <<<"$n" && grep -qF "uninstall" <<<"$n"; chk "the notes carry the source commit, build number, APK digest, signer certificate and the installation limitation" $?
snap="$(jq_ "s['releases']['magic/1.0.5+10005003']")"
publish magic/1.0.5+10005003
[ "$RC" -ne 0 ] && has "never replaced" && [ "$(jq_ "s['releases']['magic/1.0.5+10005003']")" = "$snap" ]; chk "a published release is never replaced or edited by a second publish" $?

echo "== publish: earlier successful builds survive later failures"
allocate "$SHA1"; manifest 1.0.5 10005004; publish magic/1.0.5+10005004
[ "$RC" -eq 0 ] && [ "$(jq_ "s['releases']['magic/1.0.5+10005003']")" = "$snap" ] && [ "$(jq_ "len(s['releases'])")" = "2" ]; chk "a later successful build is added; the earlier APK stays available and unchanged" $?
allocate "$SHA1"; manifest 1.0.5 10005005; st "s['faults']['asset_upload_fail'] = True"; publish magic/1.0.5+10005005
[ "$RC" -ne 0 ] && [ "$(jq_ "s['releases']['magic/1.0.5+10005005']['draft']")" = "True" ] && [ "$(jq_ "s['releases']['magic/1.0.5+10005003']")" = "$snap" ]; chk "a failed upload leaves only an UNPUBLISHED draft; the earlier release is unchanged" $?
st "s['faults'] = {}"; publish magic/1.0.5+10005005
[ "$RC" -eq 0 ] && [ "$(jq_ "s['releases']['magic/1.0.5+10005005']['draft']")" = "False" ] && [ "$(jq_ "len(s['releases']['magic/1.0.5+10005005']['assets'])")" = "4" ]; chk "a repeated publish replaces the leftover draft of the failed attempt and completes (0)" $?
allocate "$SHA1"; manifest 1.0.5 10005006; st "s['faults']['edit_fail'] = True"; publish magic/1.0.5+10005006
[ "$RC" -ne 0 ] && [ "$(jq_ "s['releases']['magic/1.0.5+10005006']['draft']")" = "True" ]; chk "if the final publication step fails, the release stays an unpublished draft" $?

echo "== publish: nothing is published unless the build matches its allocation"
st "s['faults'] = {}"
for c in "another APK|pass|apk" "wrong source commit|m['source']['commit']='$SHA2'" "production application ID|m['application']['id']='com.cadenabitcoin.mobile.signer'" "wrong version name|m['version']['name']='1.0.6'" \
         "wrong build number|m['version']['platform_build_number']=10005002" "pubspec version differs|m['version']['pubspec']='1.0.5+10005002'" "iOS|m['platform']='ios'" "AAB|m['kind']='aab'" \
         "production environment|m['environment']='production'" "signed for release|m['signing']['status']='release'" "wrong artifact digest|m['artifact']['sha256']='0'*64"; do
  IFS='|' read -r label mut extra <<<"$c"
  allocate "$SHA1"; tag="$(grep '^tag=' "$tmp/gh_output" | tail -1 | cut -d= -f2)"; n=${tag#*+}
  if [ "$extra" = apk ]; then manifest 1.0.5 "$n"; cp "$APK" "$tmp/app.good"; head -c 64 /dev/urandom >> "$APK"
  else manifest 1.0.5 "$n" "$mut"; fi
  before="$(calls release create)"; publish "$tag"
  [ "$RC" -ne 0 ] && [ "$(calls release create)" -eq "$before" ] && [ "$(jq_ "'$tag' in s['releases']")" = "False" ]; chk "refused, no release created: $label" $?
  [ "$extra" != apk ] || cp "$tmp/app.good" "$APK"
done
allocate "$SHA1"; tag="$(grep '^tag=' "$tmp/gh_output" | tail -1 | cut -d= -f2)"; manifest 1.0.5 "${tag#*+}"; st "s['refs']['refs/tags/$tag'] = '$SHA2'"; publish "$tag"
[ "$RC" -ne 0 ] && has "does not point at"; chk "refused: the tag points at another commit than the one built" $?
manifest 1.0.5 10009999; publish magic/1.0.5+10009999
[ "$RC" -ne 0 ] && [ "$(jq_ "'magic/1.0.5+10009999' in s['releases']")" = "False" ]; chk "refused: no allocation exists for the tag" $?
publish "release/1.0.5+10005003"; [ "$RC" -ne 0 ] && has "not a Magic tag"; chk "refused: a tag outside the Magic namespace" $?
mag publish --repo "$REPO" --tag "$tag" --sha "$SHA1" --apk "$tmp/missing.apk" --manifest "$tmp/manifest.json" --evidence "$tmp/evidence.txt"; [ "$RC" -ne 0 ]; chk "refused: a missing file" $?

echo "== the workflow"
pyt "$wf" <<'PY'
import re, sys
import yaml
path = sys.argv[1]
text = open(path).read()
doc = yaml.safe_load(text)
def t(desc, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + desc + ("" if cond else "   " + str(detail)))
on = doc.get("on", doc.get(True))
jobs = doc["jobs"]
steps = lambda j: jobs[j]["steps"]
runs = lambda j: "\n".join(s.get("run", "") for s in steps(j))
t("the workflow is named Magic", doc["name"] == "Magic")
t("the only trigger is workflow_dispatch, without inputs", list(on) == ["workflow_dispatch"] and not (on["workflow_dispatch"] or {}).get("inputs"), on)
t("the default permission is contents: read", doc["permissions"] == {"contents": "read"})
t("only allocate and publish have write access, and only to contents", {j for j, v in jobs.items() if "permissions" in v} == {"allocate", "publish"}
  and jobs["allocate"]["permissions"] == {"contents": "write"} and jobs["publish"]["permissions"] == {"contents": "write"})
t("the build job, which runs the third-party build, has no write permission and no token", "permissions" not in jobs["build"] and "GH_TOKEN" not in str(jobs["build"]) and "github.token" not in str(jobs["build"]) and "secrets." not in text)
t("the token is only handed to the steps that call GitHub (allocate: 3, publish: 1)", sum(1 for j in jobs for s in steps(j) if "GH_TOKEN" in (s.get("env") or {})) == 3
  and all("GH_TOKEN" in (s.get("env") or {}) for s in steps("publish") if "magic.py publish" in s.get("run", "")))
t("one run at a time, never cancelled by another", doc["concurrency"] == {"group": "magic", "cancel-in-progress": False})
t("build needs allocate; publish needs both and runs only after a successful build", jobs["build"]["needs"] == "allocate" and sorted(jobs["publish"]["needs"]) == ["allocate", "build"] and "if" not in jobs["publish"])
t("every action is pinned to a full commit SHA", all(re.search(r"@[0-9a-f]{40}( |$)", s["uses"]) for j in jobs for s in steps(j) if "uses" in s))
t("the number is allocated only in allocate, and published only in publish", "magic.py allocate" in runs("allocate") and "magic.py allocate" not in runs("build") + runs("publish")
  and "magic.py publish" in runs("publish") and "magic.py publish" not in runs("allocate") + runs("build"))
t("allocate applies the manual-run rule: workflow of development, current tip", "plan_build_variants.sh workflow_dispatch" in runs("allocate") and "compare/development" in runs("allocate"))
order = [s.get("name", "") for s in steps("build")]
t("the allocated build number is applied before anything is compiled or verified", order.index("Apply the allocated build number (this runner only)") < min(i for i, n in enumerate(order) if n.startswith("Build (")))
b = runs("build")
t("the build is the one of the Android job of build-variants.yml: release, staging flavor, staging configuration", 'flutter build apk --release --flavor "$BUILD_ENV" --dart-define-from-file="$BUILD_CONFIG_FILE"' in b and doc["env"]["BUILD_ENV"] == "staging" and doc["env"]["BUILD_CONFIG_FILE"] == "config/build/staging.json")
t("it reuses the artifact verification, the manifest and the version check", all(x in b for x in ("tool/verify_artifact.sh apk", "tool/build_manifest.py create", "tool/build_manifest.py verify", "tool/verify_version.sh", "tool/verify_build_config.sh")))
t("the publish job verifies the handed-over APK and manifest again", "verify_artifact.sh apk" in runs("publish") and "build_manifest.py verify" in runs("publish") and "magic.py apply" in runs("publish"))
t("no version override flag and no commit, push, tag or branch command in any step", not re.search(r"--build-number|--build-name|git (commit|push|tag|branch|checkout -b)|git config", text.replace("# ", "#")))
t("the repository is never modified: no step but the runner-local apply touches pubspec.yaml", len(re.findall(r"magic\.py apply", text)) == 2)
PY

echo "== nothing can start Magic or a delivery by accident"
pyt "$root" <<'PY'
import glob, os, re, sys
import yaml
def t(desc, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + desc + ("" if cond else "   " + str(detail)))
docs = {os.path.basename(p): yaml.safe_load(open(p)) for p in glob.glob(os.path.join(sys.argv[1], ".github/workflows/*.yml"))}
on = lambda d: d.get("on", d.get(True)) or {}
bad = {n: sorted(set(on(d)) & {"release", "create", "delete", "schedule", "workflow_run", "pull_request_target", "repository_dispatch", "registry_package", "page_build"}) for n, d in docs.items()}
t("no workflow is triggered by a release, a tag or branch creation, a schedule or another workflow, so the tags and releases of Magic start nothing", not any(bad.values()), bad)
t("no workflow has a tag filter", not any("tags" in (on(d).get("push") or {}) or "tags-ignore" in (on(d).get("push") or {}) for d in docs.values()))
pushes = {n: (on(d).get("push") or {}).get("branches") for n, d in docs.items() if "push" in on(d)}
t("every push trigger names its branches, and none names development", all(isinstance(b, list) and "development" not in b for b in pushes.values()), pushes)
t("a merge into development starts nothing in Magic or in any delivery workflow", all(("development" not in (b or [])) for b in pushes.values()) and "push" not in on(docs["magic.yml"]))
t("the delivery workflows start only on a push: staging for staging, production for production, and the retired manual hosted-signing workflow is gone", pushes.get("ios-staging-delivery.yml") == ["staging"] and pushes.get("ios-production-delivery.yml") == ["production"] and "ios-hosted-signing.yml" not in docs)
t("the existing promotion-triggered builds are left in place", pushes.get("build-variants.yml") == ["staging", "production"] and pushes.get("android-ci-validation.yml") == ["staging"])
t("only Magic is named Magic", [n for n, d in docs.items() if d.get("name") == "Magic"] == ["magic.yml"])
PY
if command -v actionlint >/dev/null 2>&1; then actionlint "$wf" >"$tmp/actionlint.out" 2>&1; chk "actionlint accepts the workflow" $? "$(head -5 "$tmp/actionlint.out")"; else echo "skip actionlint is not installed"; fi

[ ! -s "$faults" ]; chk "no test helper failed silently (a failed helper makes the checks that used it untrustworthy)" $? "$(head -5 "$faults" 2>/dev/null | tr '\n' ';')"

echo
echo "passed: $pass, failed: $failed"
complete=1
[ "$failed" -eq 0 ]
