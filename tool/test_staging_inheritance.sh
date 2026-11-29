#!/usr/bin/env bash
# Credential-free tests of tool/staging_inheritance.py (version inheritance of the iOS staging delivery, DEC-33; docs/IOS_STAGING_DELIVERY.md).
#
#   tool/test_staging_inheritance.sh
#
# A stand-in for `gh` (tool/fixtures/staging_inheritance/fake_gh.py) answers the READ calls from a scenario; the source comparison runs on a real throwaway git
# repository. No network, no token, no build. What this proves: which Magic builds are eligible, what is refused and why, and that a source difference or a
# newer build is REPORTED and never refuses. It does not prove GitHub's behavior or the aapt2 reading of a real APK (the workflow does that, with tool/verify_artifact.sh).
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$(python3 -I -c 'import sys; print(sys.executable)')"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/staging-inherit-test.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
printf '#!/bin/sh\nexec "%s" -I "%s/tool/fixtures/staging_inheritance/fake_gh.py" "$@"\n' "$PY" "$root" > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" PYTHONDONTWRITEBYTECODE=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
exec "$PY" -I - "$root" "$tmp" <<'PY'
import hashlib, json, os, shutil, subprocess, sys
root, tmp = sys.argv[1], sys.argv[2]
tool = os.path.join(root, "tool", "staging_inheritance.py")
passed = failed = 0


def t(desc, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print("ok   " + desc)
    else:
        failed += 1
        print("FAIL " + desc + ("   " + str(detail) if detail else ""))


def sh(args, cwd=None):
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True, stdin=subprocess.DEVNULL)


# a throwaway repository: the APK source, then a later promoted source
repo = os.path.join(tmp, "repo"); os.makedirs(repo)
sh(["git", "init", "-q", "-b", "development"], repo)
open(os.path.join(repo, "README"), "w").write("base\n"); sh(["git", "add", "-A"], repo); sh(["git", "commit", "-q", "-m", "base (an earlier promotion)"], repo)
for d in ("lib", "config/build"):
    os.makedirs(os.path.join(repo, d))
open(os.path.join(repo, "lib/a.dart"), "w").write("a\n"); open(os.path.join(repo, "pubspec.yaml"), "w").write("version: 1.0.5+10005002\n")
sh(["git", "add", "-A"], repo); sh(["git", "commit", "-q", "-m", "magic source"], repo)
APK_COMMIT = sh(["git", "rev-parse", "HEAD"], repo).stdout.strip()
open(os.path.join(repo, "docs.md"), "w").write("doc\n"); sh(["git", "add", "-A"], repo); sh(["git", "commit", "-q", "-m", "docs only"], repo)
DOCS_COMMIT = sh(["git", "rev-parse", "HEAD"], repo).stdout.strip()
open(os.path.join(repo, "lib/a.dart"), "w").write("a2\n"); open(os.path.join(repo, "lib/b.dart"), "w").write("b\n")
sh(["git", "add", "-A"], repo); sh(["git", "commit", "-q", "-m", "feature"], repo)
FEATURE_COMMIT = sh(["git", "rev-parse", "HEAD"], repo).stdout.strip()

REPO = "CadenaBitcoin/signer_app"
TAG = "magic/1.0.5+10005004"; VERSION = "1.0.5+10005004"; STEM = "cadena-signer-staging-1.0.5-10005004"
CONTENT = "lib ios flutter_plugin pubspec.yaml pubspec.lock config/build android"
AUTH = "https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-4242"
APK_BYTES = b"not a real apk, only bytes"; APK_SHA = hashlib.sha256(APK_BYTES).hexdigest()
n = [0]


def scenario(**o):
    """Build a fresh, valid scenario; every keyword overrides one part. Returns (scenario path, out dir, apk path)."""
    n[0] += 1
    d = os.path.join(tmp, "s%d" % n[0]); assets = os.path.join(d, "assets"); os.makedirs(assets)
    commit = o.get("magic_commit", APK_COMMIT)
    manifest = {"schema": "cadena-build-manifest/1", "platform": "android", "kind": "apk", "environment": "staging",
                "application": {"id": "com.cadenabitcoin.mobile.signer.staging"}, "source": {"commit": commit},
                "version": {"name": "1.0.5", "platform_build_number": 10005004, "pubspec": VERSION},
                "artifact": {"sha256": o.get("manifest_apk_sha", hashlib.sha256(o.get("apk_bytes", APK_BYTES)).hexdigest())},
                "signing": {"status": o.get("signing", "debug"), "signer_cert_sha256": "ab" * 32}}
    files = {STEM + ".apk": o.get("apk_bytes", APK_BYTES), STEM + ".manifest.json": json.dumps(manifest).encode(),
             STEM + ".evidence.txt": ("magic_tag=%s\ncommit=%s\nvariant=android-staging-apk\n" % (o.get("evidence_tag", TAG), o.get("evidence_commit", commit))).encode()}
    for k, v in files.items():
        open(os.path.join(assets, k), "wb").write(v)
    sums = "".join("%s  %s\n" % (hashlib.sha256(v).hexdigest(), k) for k, v in files.items())
    if "sums_apk_sha" in o:
        sums = sums.replace(hashlib.sha256(files[STEM + ".apk"]).hexdigest(), o["sums_apk_sha"])
    open(os.path.join(assets, "SHA256SUMS.txt"), "w").write(sums)
    names = [STEM + ".apk", STEM + ".manifest.json", STEM + ".evidence.txt", "SHA256SUMS.txt"] if "assets" not in o else o["assets"]
    release = {"tagName": TAG, "isDraft": o.get("draft", False), "isPrerelease": o.get("prerelease", True), "assets": [{"name": x, "state": "uploaded"} for x in names]}
    comment = {"issue_url": "https://api.github.com/repos/%s/issues/%s" % (REPO, o.get("comment_issue", "54")), "user": {"login": o.get("login", "CadenaWizard")},
               "author_association": o.get("assoc", "MEMBER"), "created_at": "2026-11-29T10:00:00Z", "updated_at": o.get("updated", "2026-11-29T10:00:00Z"),
               "body": o.get("body", "I authorize the delivery of %s, build %s." % (TAG, VERSION))}
    sc = {"repo": REPO, "assets_dir": assets, "tags": {} if o.get("no_tag") else {TAG: o.get("tag_target", commit)},
          "release": None if o.get("no_release") else release, "comment": None if o.get("no_comment") else comment,
          "published_tags": o.get("published", [TAG, "magic/1.0.5+10005003"]), "download_fails": o.get("download_fails", False), "releases_list_fails": o.get("list_fails", False)}
    p = os.path.join(d, "scenario.json"); json.dump(sc, open(p, "w"))
    return p, os.path.join(d, "out"), os.path.join(d, "apk", "selected.apk")


def run(sc=None, head=FEATURE_COMMIT, **kw):
    p, out, apk = sc or scenario()
    args = {"repo": REPO, "tag": TAG, "commit": APK_COMMIT, "version": VERSION, "apk-sha256": APK_SHA, "head": head, "content-paths": CONTENT, "authorization": AUTH,
            "out": out, "apk-out": apk, "git-dir": repo}
    args.update({k.replace("_", "-"): v for k, v in kw.items()})
    cmd = ["python3", "-I", tool, "verify"]
    for k, v in args.items():
        if k == "decided-by":
            continue
        cmd += ["--" + k, v]
    for who in (args.get("decided-by") or ["CadenaWizard"] * 4):
        cmd += ["--decided-by", who]
    env = dict(os.environ, FAKE_GH_SCENARIO=p, GITHUB_OUTPUT=os.path.join(os.path.dirname(p), "gh_output"), GITHUB_STEP_SUMMARY=os.path.join(os.path.dirname(p), "summary.md"))
    r = subprocess.run([sys.executable, "-I", tool] + cmd[3:], capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL)
    return r, out, os.path.dirname(p)


def refused(desc, reason, **o):
    kw = {k: o.pop(k) for k in list(o) if k in ("head", "tag", "commit", "version", "apk_sha256", "authorization", "decided_by")}
    r, out, d = run(scenario(**o), **kw)
    t("refused: " + desc, r.returncode == 1 and reason in r.stdout and "NOT eligible" in r.stdout or r.returncode == 1 and reason in r.stdout, (r.returncode, r.stdout[-600:], r.stderr[-300:]))


print("== the eligible build")
r, out, d = run(head=APK_COMMIT)
t("the selected build is eligible when everything matches", r.returncode == 0 and "ELIGIBLE: " + TAG in r.stdout, r.stdout[-500:] + r.stderr[-300:])
ev = open(os.path.join(out, "inheritance.txt")).read()
t("the evidence names the tag, the version, the source commit, the APK digest, the promoted commit and the decision", all(x in ev for x in (
    "selected_magic_tag=" + TAG, "inherited_version=" + VERSION, "apk_source_commit=" + APK_COMMIT, "apk_sha256=" + APK_SHA, "promoted_commit=" + APK_COMMIT, "decision=" + AUTH, "eligible=yes")))
t("an identical source is reported as identical", "promoted_source_relation=identical" in ev and "changed_application_files=0" in ev)
t("the downloaded APK is the one named (kept outside the evidence directory)", open(os.path.join(d, "apk", "selected.apk"), "rb").read() == APK_BYTES and not os.path.exists(os.path.join(out, STEM + ".apk")))
t("the step summary and the outputs are written", "Version inheritance" in open(os.path.join(d, "summary.md")).read() and "source_relation=identical" in open(os.path.join(d, "gh_output")).read())

print("== a source difference and newer builds are REPORTED, never a refusal (EXC-13, DEL-05)")
r, out, d = run(head=FEATURE_COMMIT)
ev = open(os.path.join(out, "inheritance.txt")).read()
t("a later promoted source with changed application files is still eligible", r.returncode == 0, r.stdout[-500:])
t("the difference is reported: relation, count, files, ancestry", "promoted_source_relation=different" in ev and "changed_application_files=2" in ev and "changed_file=M lib/a.dart" in ev and "changed_file=A lib/b.dart" in ev and "apk_source_is_ancestor_of_promoted=yes" in ev, ev)
t("a warning says the Android build does not show the promoted source was tested", "::warning title=Magic APK source differs" in r.stdout and "does NOT show" in r.stdout and "WARNING" in open(os.path.join(d, "summary.md")).read())
r, out, d = run(head=DOCS_COMMIT)
t("a difference only outside the application content (documentation) is not a difference", r.returncode == 0 and "promoted_source_relation=identical" in open(os.path.join(out, "inheritance.txt")).read())
r, out, d = run(scenario(published=[TAG, "magic/1.0.5+10005005", "magic/1.0.6+10006001", "magic/1.0.5+10005003", "v9"]), head=APK_COMMIT)
ev = open(os.path.join(out, "inheritance.txt")).read()
t("newer successful builds are reported and the selected build is still the one inherited", r.returncode == 0 and "newer_successful_magic_builds=magic/1.0.5+10005005,magic/1.0.6+10006001" in ev and "inherited_version=" + VERSION in ev and "::warning title=Newer Magic builds exist" in r.stdout)
r, out, d = run(scenario(list_fails=True), head=APK_COMMIT)
t("an unreadable list of builds is a warning, not a refusal", r.returncode == 0 and "could not be read" in r.stdout)

print("== what is refused (every reason is printed)")
refused("no release exists: an allocation without a published APK is never inherited", "no release exists for " + TAG, no_release=True)
refused("a draft release", "draft or belongs to another tag", draft=True)
refused("a release that is not a pre-release", "not a pre-release", prerelease=False)
refused("a release with a missing asset", "release assets are", assets=[STEM + ".apk", "SHA256SUMS.txt"])
refused("a release with an extra asset", "release assets are", assets=[STEM + ".apk", STEM + ".manifest.json", STEM + ".evidence.txt", "SHA256SUMS.txt", "extra.zip"])
refused("the tag does not exist", "does not exist", no_tag=True, no_release=True)
refused("the tag points at another commit than the record names", "points at " + DOCS_COMMIT, tag_target=DOCS_COMMIT)
refused("the record's APK digest is not the published APK's", "the record names", apk_sha256="0" * 64)
refused("SHA256SUMS.txt disagrees with the APK", "SHA256SUMS.txt names", sums_apk_sha="1" * 64)
refused("the manifest names another APK digest", "manifest: artifact SHA-256", manifest_apk_sha="2" * 64)
refused("the manifest names another source commit", "manifest: source commit", magic_commit=DOCS_COMMIT, tag_target=APK_COMMIT)
refused("the manifest says the APK is signed otherwise than Magic signs", "manifest: signing status", signing="release")
refused("the build evidence names another tag", "the build evidence names", evidence_tag="magic/1.0.5+10005003")
refused("the assets cannot be downloaded", "cannot be downloaded", download_fails=True)
refused("the recorded version is not the tag's", "is not the version of the selected tag", version="1.0.5+10005003")
refused("the tag is not a Magic tag", "is not a Magic allocation tag", tag="v1.0.5")
refused("the source commit of the APK is not in this checkout", "not in this checkout", commit="f" * 40, tag_target="f" * 40, magic_commit="f" * 40)

print("== AUT-01: the written decision")
refused("the decision comment does not exist", "cannot be read", no_comment=True)
refused("it was written by someone who is not the decider the record names", "not by the designated decision account", login="mallory")
refused("it was written by another maintainer account (a member, but not the designated decider), even when the record's lines name that account",
        "not the designated decision account", login="sziller", decided_by=["sziller"] * 4)
refused("the lines name another maintainer account while the comment is by the designated one", "not the designated decision account", decided_by=["sziller"] * 4)
refused("it was written by an outsider (no membership)", "neither an owner, a member nor a collaborator", assoc="NONE")
refused("it was written by a contributor", "neither an owner, a member nor a collaborator", assoc="CONTRIBUTOR")
refused("it was written by a first-time contributor", "neither an owner, a member nor a collaborator", assoc="FIRST_TIME_CONTRIBUTOR")
refused("it was edited after it was written", "edited after it was written", updated="2026-11-29T11:00:00Z")
refused("it names another build", "does not name the selected build", body="I authorize 1.0.5+10005003 (magic/1.0.5+10005003).")
refused("it names a longer number that merely starts like the tag", "does not name the selected build", body="deliver magic/1.0.5+100050045 only")
refused("it names a shorter number that is inside the tag", "does not name the selected build", body="deliver magic/1.0.5+1000500 only")
refused("it names the version without the tag", "does not name the selected build", body="deliver 1.0.5+10005004 only")
r, out, d = run(scenario(body="Decision: deliver (magic/1.0.5+10005004)."))
t("the tag followed by punctuation is named", r.returncode == 0, r.stdout[-300:])
refused("it is on another issue", "is not on issue #54", comment_issue="99")
refused("the authorization URL is not a comment of #54 or #71", "not a comment of issue", authorization="https://example.com/x")
refused("the decision lines name different people", "must all name the same decider", decided_by=["CadenaWizard", "CadenaWizard", "CadenaWizard", "other"])
r, out, d = run(scenario(), authorization="https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-1", decided_by=["CadenaWizard"] * 4)
t("a decision on issue #71 is as valid as one on #54 when the comment is on #71", r.returncode == 1 and "is not on issue #71" in r.stdout)
r, out, d = run(scenario(comment_issue="71"), authorization="https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-1")
t("... and eligible when it really is on #71", r.returncode == 0, r.stdout[-400:])
r, out, d = run(scenario(assoc="OWNER"))
t("the designated account as OWNER is accepted", r.returncode == 0, r.stdout[-400:])
r, out, d = run(scenario(assoc="MEMBER"))
t("the designated account as MEMBER (a user's token) is accepted", r.returncode == 0, r.stdout[-400:])
r, out, d = run(scenario(assoc="COLLABORATOR"))
t("the designated account as COLLABORATOR (the workflow's GITHUB_TOKEN, run 46255626195) is accepted", r.returncode == 0 and "written by CadenaWizard (COLLABORATOR)" in r.stdout, r.stdout[-400:])
for who_ in ("OWNER", "MEMBER", "COLLABORATOR"):
    refused("an arbitrary %s is refused: the exact designated account is still required" % who_, "not by the designated decision account", login="mallory", assoc=who_)
    refused("another maintainer account as %s is refused even when the record's lines name it" % who_, "not the designated decision account", login="sziller", assoc=who_, decided_by=["sziller"] * 4)
refused("the designated account as COLLABORATOR but an EDITED comment is refused", "edited after it was written", assoc="COLLABORATOR", updated="2026-11-29T11:00:00Z")
refused("the designated account as COLLABORATOR but a comment that names another build is refused", "does not name the selected build", assoc="COLLABORATOR", body="deliver magic/1.0.5+10005003")
refused("the designated account as COLLABORATOR but on another issue is refused", "is not on issue #54", assoc="COLLABORATOR", comment_issue="99")

print("== consumption: a version that already reached staging under an AUTHORIZED record is spent, whatever the outcome")
REC = "config/release/authorization/staging.record"


def staging_history(name, *records):
    """A throwaway `staging`: one commit per earlier promotion (each carrying the given record text), then the promotion being judged. Returns (directory, head)."""
    d = os.path.join(tmp, name); os.makedirs(d)
    sh(["git", "init", "-q", "-b", "staging"], d)
    open(os.path.join(d, "README"), "w").write("base\n"); sh(["git", "add", "-A"], d); sh(["git", "commit", "-q", "-m", "base"], d)
    for i, rec in enumerate(records):
        os.makedirs(os.path.join(d, "config/release/authorization"), exist_ok=True)
        open(os.path.join(d, REC), "w").write(rec); sh(["git", "add", "-A"], d); sh(["git", "commit", "-q", "-m", "promotion %d" % i], d)
    open(os.path.join(d, "promoted"), "w").write("now\n"); sh(["git", "add", "-A"], d); sh(["git", "commit", "-q", "-m", "this promotion"], d)
    return d, sh(["git", "rev-parse", "HEAD"], d).stdout.strip()


def record_text(status, version):
    return "G2S-STAGING-STATUS: %s\nG2S-STAGING-VERSION: %s\n" % (status, version)


for desc, recs, ok_ in (
        ("the same version delivered earlier (AUTHORIZED record on staging) is consumed", [record_text("AUTHORIZED", VERSION)], False),
        ("... even after a later withdrawal commit (a FAILED or finished attempt stays consumed)", [record_text("AUTHORIZED", VERSION), record_text("WITHDRAWN", VERSION)], False),
        ("an earlier AUTHORIZED record of another version does not consume this one", [record_text("AUTHORIZED", "1.0.5+10005002"), record_text("WITHDRAWN", "1.0.5+10005002")], True),
        ("an earlier WITHDRAWN record of this version (never authorized on staging) does not consume it", [record_text("WITHDRAWN", VERSION)], True),
        ("a staging that never carried a record has nothing consumed", [], True)):
    gd, gh_ = staging_history("hist%d" % n[0], *recs); n[0] += 1
    r, out, d = run(scenario(), head=gh_, git_dir=gd)
    if ok_:
        t(desc, "ok: no earlier promotion of " + VERSION in r.stdout and "consumed" not in r.stdout, r.stdout[-400:])  # (the APK commit is not in these histories: that other reason is not the subject)
    else:
        t(desc, r.returncode == 1 and "is consumed, whatever the outcome" in r.stdout, r.stdout[-400:])

print("== the tool never allocates, publishes or writes to the repository")
src = open(tool).read()
t("no allocation, publication, tag creation or release edit is called", not any(x in src for x in ("cmd_allocate", "cmd_publish", "create_tag", '"release", "create"', '"release", "edit"', '"-X", "POST"', "release delete")))
t("it reads Magic's own tag form and manifest check (one authority)", "magic.check_manifest" in src and "magic.RE_TAG" in src and "def check_manifest" not in src)

print()
print("%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
