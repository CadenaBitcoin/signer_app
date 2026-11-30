#!/usr/bin/env python3
"""Version inheritance of the iOS staging delivery from a selected, successfully published Magic build (DEC-33, DEC-36, AUT-01, AUT-10, DEL-05, EVD-06).

    tool/staging_inheritance.py verify --repo OWNER/NAME --tag magic/X.Y.Z+N --commit SHA --version X.Y.Z+N --apk-sha256 HEX \
        --head PROMOTED_SHA --content-paths "P1 P2 ..." --authorization URL --decided-by NAME [--decided-by NAME ...] \
        --out DIR --apk-out FILE [--git-dir DIR]

The staging authorization record names ONE Magic build (its tag, its source commit, the SHA-256 of its APK) and the version of that build. Nothing is
allocated here and nothing is chosen here: the latest build is never selected, and another build is never substituted. This tool only decides whether
the named build is eligible, and reports what differs. It reads GitHub with the read access of the workflow's token and writes nothing to the repository.

It refuses (exit 1, every reason printed) unless
  * the written decision (the issue comment the record cites, AUT-01) exists on issue #54 or #71, was written by a member or the owner whose name the
    record's decision lines carry, was never edited, and names this exact tag (and so its version);
  * the tag exists, is a lightweight Magic tag and points at the recorded source commit (the allocation was made for that commit);
  * a PUBLISHED release (not a draft) exists for the tag, a pre-release, with exactly the four assets Magic publishes;
  * the APK, downloaded, has the recorded SHA-256, the one of the manifest and the one of SHA256SUMS.txt, and the manifest (cadena-build-manifest/1) names
    the same tag, version, build number, source commit, staging application and debug signing as the allocation (tool/magic.py check_manifest, the very check
    that published it), and the build evidence names the same tag and commit.
It never refuses because the source of the APK differs from the promoted source, nor because newer Magic builds exist (EXC-13, DEL-05): both are REPORTED, in the
run summary and in the evidence file, and a warning is raised. An APK built from an earlier source proves nothing about the promoted source on Android.
The version and build number of the APK itself are read from the APK by tool/verify_artifact.sh in the workflow step that follows (aapt2), against the same version.

Standard library, `gh` and `git` only.
"""
import sys
import os

if not sys.flags.isolated:
    os.execv(sys.executable, [sys.executable, "-I", os.path.abspath(__file__)] + sys.argv[1:])
sys.dont_write_bytecode = True

import argparse  # noqa: E402
import importlib.util  # noqa: E402
import json  # noqa: E402
import re  # noqa: E402
import subprocess  # noqa: E402

_spec = importlib.util.spec_from_file_location("magic_tool", os.path.join(os.path.dirname(os.path.abspath(__file__)), "magic.py"))
magic = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(magic)  # the allocation authority: its tag form, its manifest check and its gh wrapper are used as they are, not copied

RE_SHA = magic.RE_SHA
RE_HEX64 = re.compile(r"^[0-9a-f]{64}$")
RE_VERSION = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$")
RE_AUTH_URL = re.compile(r"^https://github\.com/CadenaBitcoin/signer_app/issues/(54|71)#issuecomment-([0-9]+)$")
RE_NAME = re.compile(r"^[A-Za-z0-9._-]+$")
# What GitHub reports as the author's association depends on the TOKEN that reads the comment: the designated account is MEMBER for a user's token and COLLABORATOR for
# the workflow's GITHUB_TOKEN (first live run 46255626195). The association is therefore only a coarse filter; the identity that decides is the exact account name below.
DECIDER_ASSOCIATIONS = ("OWNER", "MEMBER", "COLLABORATOR")
# The ONE account that may take the decision: the CTO-controlled release-authority account of GOVERNANCE.md. A record pull request is prepared by another maintainer
# account, so what that pull request writes into its decision lines cannot designate the decider; this constant, bound with the tool, does. Changing it is a
# reviewed change of a bound file.
DECIDER_ACCOUNTS = ("CadenaWizard",)
RE_REC_STATUS = re.compile(r"^G2S-STAGING-STATUS: (.*)$", re.M)
RE_REC_VERSION = re.compile(r"^G2S-STAGING-VERSION: (.*)$", re.M)
RECORD = "config/release/authorization/staging.record"
MAX_LISTED_FILES = 60


def sha256_of(path):
    return magic.sha256_of(path)


def stem_of(tag):
    m = magic.RE_TAG.match(tag)
    return "cadena-signer-staging-%s.%s.%s-%s" % m.group(1, 2, 3, 4), (int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4)))


def git(git_dir, args):
    p = subprocess.run(["git", "-C", git_dir] + args, capture_output=True, stdin=subprocess.DEVNULL)
    return p.returncode, p.stdout.decode("utf-8", "replace")


def main(argv=None):
    p = argparse.ArgumentParser(prog="tool/staging_inheritance.py", allow_abbrev=False)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("verify")
    for k in ("repo", "tag", "commit", "version", "apk-sha256", "head", "content-paths", "authorization", "out", "apk-out"):
        s.add_argument("--" + k, required=True)
    s.add_argument("--decided-by", action="append", required=True)
    s.add_argument("--git-dir", default=".")
    a = p.parse_args(argv)
    return verify(a)


def verify(a):
    problems = []
    notes = []

    def no(msg):
        problems.append(msg)
        print("NOT ELIGIBLE: " + msg)

    def yes(msg):
        print("ok: " + msg)

    # ---- the shape of what the record names ---------------------------------------------------------------------------------------------------------
    if not (magic.RE_REPO.match(a.repo) and RE_SHA.match(a.commit) and RE_SHA.match(a.head) and RE_HEX64.match(a.apk_sha256) and RE_VERSION.match(a.version)):
        print("NOT ELIGIBLE: the repository, the commits, the APK digest or the version are malformed")
        return 1
    m_tag = magic.RE_TAG.match(a.tag)
    if not m_tag:
        print("NOT ELIGIBLE: %r is not a Magic allocation tag (magic/X.Y.Z+N)" % a.tag)
        return 1
    stem, key = stem_of(a.tag)
    if a.tag != "magic/" + a.version:
        no("the recorded version %s is not the version of the selected tag %s" % (a.version, a.tag))
    else:
        yes("the recorded version %s is the version of the selected tag %s" % (a.version, a.tag))
    names = sorted(set(a.decided_by))
    if len(names) != 1 or not RE_NAME.match(names[0]):
        no("the record's decision lines must all name the same decider")
        names = []
    elif names[0] not in DECIDER_ACCOUNTS:
        no("the record's decision lines name '%s', which is not the designated decision account (%s)" % (names[0], ", ".join(DECIDER_ACCOUNTS)))
        names = []

    # ---- AUT-01: the written decision ---------------------------------------------------------------------------------------------------------------
    mu = RE_AUTH_URL.match(a.authorization)
    if not mu:
        no("the authorization is not a comment of issue #54 or #71")
    else:
        issue, cid = mu.group(1), mu.group(2)
        rc, out, err = magic.gh(["api", "repos/%s/issues/comments/%s" % (a.repo, cid)])
        try:
            c = json.loads(out) if rc == 0 else None
        except ValueError:
            c = None
        if not c:
            no("the written decision (comment %s) cannot be read: %s" % (cid, (err.strip().splitlines() or ["no answer"])[-1]))
        else:
            if not str(c.get("issue_url", "")).endswith("/issues/" + issue):
                no("the decision comment %s is not on issue #%s" % (cid, issue))
            login = (c.get("user") or {}).get("login", "")
            if c.get("author_association") not in DECIDER_ASSOCIATIONS:
                no("the decision comment %s was written by '%s' (%s), who is neither an owner, a member nor a collaborator" % (cid, login, c.get("author_association")))
            elif login not in DECIDER_ACCOUNTS:
                no("the decision comment %s was written by '%s', not by the designated decision account (%s)" % (cid, login, ", ".join(DECIDER_ACCOUNTS)))
            elif names and login != names[0]:
                no("the decision comment %s was written by '%s', the record's decision lines name '%s'" % (cid, login, names[0]))
            else:
                yes("the decision comment %s was written by %s (%s)" % (cid, login, c.get("author_association")))
            if c.get("created_at") != c.get("updated_at"):
                no("the decision comment %s was edited after it was written (%s, then %s): a new comment is the decision" % (cid, c.get("created_at"), c.get("updated_at")))
            body = c.get("body") or ""
            # The whole tag, not a prefix of a longer one (magic/1.0.5+1000500 is inside magic/1.0.5+10005004): neither side may continue with a letter, digit or slash.
            if re.search(r"(?<![0-9A-Za-z/])" + re.escape(a.tag) + r"(?![0-9A-Za-z])", body):
                yes("the decision comment names %s (version %s)" % (a.tag, a.version))
            else:
                no("the decision comment %s does not name the selected build %s" % (cid, a.tag))

    # ---- consumption: a version that already reached `staging` under an AUTHORIZED record is spent, whatever the outcome ----------------------------------
    # Each earlier promotion is a commit on the first-parent line of `staging` before this one (RELEASE_POLICY.md 7.3: consumed when the promotion reaches staging).
    # A failed delivery is therefore as consumed as a delivered one: the next attempt needs a NEW Magic build, a new decision and a new record.
    rc, prior = git(a.git_dir, ["log", "--first-parent", "--format=%H", a.head + "^1", "--", RECORD])
    if rc != 0:
        no("the earlier promotions of this version cannot be established (git log of %s before %s failed)" % (RECORD, a.head))
    else:
        spent = []
        for c in prior.split():
            rc2, rec = git(a.git_dir, ["show", "%s:%s" % (c, RECORD)])
            st_, ver_ = RE_REC_STATUS.search(rec) if rc2 == 0 else None, RE_REC_VERSION.search(rec) if rc2 == 0 else None
            if st_ and ver_ and st_.group(1).strip() == "AUTHORIZED" and ver_.group(1).strip() == a.version:
                spent.append(c)
        if spent:
            no("the version %s already reached staging under an AUTHORIZED record (promotion %s): it is consumed, whatever the outcome; select a NEW Magic build" % (a.version, spent[0]))
        else:
            yes("no earlier promotion of %s reached staging under an AUTHORIZED record" % a.version)

    # ---- the allocation: the tag at the recorded source commit ------------------------------------------------------------------------------------
    target = magic.tag_target(a.repo, a.tag)
    if target is None:
        no("the tag %s does not exist (or is not a lightweight tag of a commit)" % a.tag)
    elif target != a.commit:
        no("the tag %s points at %s, the record names %s as the source of the APK" % (a.tag, target, a.commit))
    else:
        yes("the tag %s points at the recorded source commit %s" % (a.tag, a.commit))

    # ---- the release: published, with exactly Magic's assets --------------------------------------------------------------------------------------
    want = {stem + ".apk", stem + ".manifest.json", stem + ".evidence.txt", "SHA256SUMS.txt"}
    rc, out, err = magic.gh(["release", "view", a.tag, "--repo", a.repo, "--json", "tagName,isDraft,isPrerelease,assets"])
    rel = None
    if rc == 0:
        try:
            rel = json.loads(out)
        except ValueError:
            rel = None
    if not rel:
        no("no release exists for %s: an allocation without a published APK is never inherited" % a.tag)
    else:
        if rel.get("tagName") != a.tag or rel.get("isDraft") is not False:
            no("the release of %s is a draft or belongs to another tag: only a published build is inherited" % a.tag)
        elif rel.get("isPrerelease") is not True:
            no("the release of %s is not a pre-release, which is how Magic publishes" % a.tag)
        else:
            yes("%s is a published pre-release" % a.tag)
        have = {x.get("name") for x in rel.get("assets", []) if x.get("state") == "uploaded"}
        if have != want:
            no("the release assets are %s, Magic publishes exactly %s" % (sorted(have), sorted(want)))
        else:
            yes("the release holds exactly Magic's four assets")

    # ---- the evidence and the APK, read from the release -----------------------------------------------------------------------------------------
    os.makedirs(a.out, exist_ok=True)
    apk_dir = os.path.dirname(os.path.abspath(a.apk_out)) or "."
    os.makedirs(apk_dir, exist_ok=True)
    manifest_ok = False
    if rel:
        rc, _o, err = magic.gh(["release", "download", a.tag, "--repo", a.repo, "--dir", a.out, "--clobber",
                                "--pattern", stem + ".manifest.json", "--pattern", stem + ".evidence.txt", "--pattern", "SHA256SUMS.txt"])
        rc2, _o2, err2 = magic.gh(["release", "download", a.tag, "--repo", a.repo, "--dir", apk_dir, "--clobber", "--pattern", stem + ".apk"])
        apk_dl = os.path.join(apk_dir, stem + ".apk")
        manifest_p, evidence_p, sums_p = (os.path.join(a.out, stem + ".manifest.json"), os.path.join(a.out, stem + ".evidence.txt"), os.path.join(a.out, "SHA256SUMS.txt"))
        if rc != 0 or rc2 != 0 or not all(os.path.isfile(x) for x in (apk_dl, manifest_p, evidence_p, sums_p)):
            no("the release assets of %s cannot be downloaded: %s" % (a.tag, ((err or err2).strip().splitlines() or ["incomplete"])[-1]))
        else:
            if os.path.abspath(apk_dl) != os.path.abspath(a.apk_out):
                os.replace(apk_dl, a.apk_out)
            apk_sha = sha256_of(a.apk_out)
            if apk_sha != a.apk_sha256:
                no("the APK has SHA-256 %s, the record names %s" % (apk_sha, a.apk_sha256))
            else:
                yes("the APK has the recorded SHA-256 %s" % apk_sha)
            sums = {}
            with open(sums_p, encoding="utf-8") as f:
                for line in f:
                    parts = line.rstrip("\n").split("  ", 1)
                    if len(parts) == 2:
                        sums[parts[1]] = parts[0]
            if sums.get(stem + ".apk") != apk_sha:
                no("SHA256SUMS.txt names %s for the APK, the APK has %s" % (sums.get(stem + ".apk"), apk_sha))
            else:
                yes("SHA256SUMS.txt agrees")
            for nm, path in ((stem + ".manifest.json", manifest_p), (stem + ".evidence.txt", evidence_p)):
                if sums.get(nm) != sha256_of(path):
                    no("SHA256SUMS.txt does not match the downloaded %s" % nm)
            try:
                with open(manifest_p, encoding="utf-8") as f:
                    manifest = json.load(f)
                probs, _name, _build = magic.check_manifest(manifest, a.tag, a.commit, a.apk_out)
                for x in probs:
                    no("manifest: " + x)
                manifest_ok = not probs
                if manifest_ok:
                    yes("the build manifest names the allocation: %s at %s, staging application, debug signing, the APK's digest" % (a.tag, a.commit))
            except (ValueError, OSError) as e:
                no("the build manifest cannot be read: %s" % e)
            with open(evidence_p, encoding="utf-8", errors="replace") as f:
                ev = dict(l.rstrip("\n").split("=", 1) for l in f if "=" in l)
            if ev.get("magic_tag") != a.tag or ev.get("commit") != a.commit:
                no("the build evidence names tag %r and commit %r" % (ev.get("magic_tag"), ev.get("commit")))
            else:
                yes("the build evidence names the same tag and source commit")

    # ---- the source of the APK against the promoted source (reported, never a refusal: EXC-13) ----------------------------------------------
    relation, changed, ancestor = "unknown", [], "unknown"
    paths = a.content_paths.split()
    have_both = all(git(a.git_dir, ["cat-file", "-e", c + "^{commit}"])[0] == 0 for c in (a.commit, a.head))
    if not have_both:
        no("the source commit of the APK or the promoted commit is not in this checkout: the sources cannot be compared (the checkout needs the full history)")
    else:
        rc, out = git(a.git_dir, ["diff", "--name-status", a.commit, a.head, "--"] + paths)
        if rc not in (0, 1):
            no("the application source of the APK and the promoted source cannot be compared")
        else:
            changed = [l for l in out.splitlines() if l.strip()]
            relation = "identical" if not changed else "different"
            ancestor = "yes" if git(a.git_dir, ["merge-base", "--is-ancestor", a.commit, a.head])[0] == 0 else "no"

    # ---- newer successful builds (reported, never a refusal) -------------------------------------------------------------------------------------
    newer = []
    rc, out, err = magic.gh(["api", "--paginate", "repos/%s/releases" % a.repo, "--jq", '.[] | select(.draft == false) | .tag_name'])
    if rc != 0:
        notes.append("the list of published Magic builds could not be read, so newer builds are not reported: %s" % ((err.strip().splitlines() or ["no answer"])[-1]))
    else:
        for t in out.split():
            mt = magic.RE_TAG.match(t)
            if mt and tuple(int(mt.group(i)) for i in (1, 2, 3, 4)) > key:
                newer.append(t)
        newer.sort()

    # ---- the record of it all ----------------------------------------------------------------------------------------------------------------------
    evid = os.path.join(a.out, "inheritance.txt")
    lines = [
        "selected_magic_tag=%s" % a.tag,
        "selected_magic_release=https://github.com/%s/releases/tag/%s" % (a.repo, a.tag),
        "inherited_version=%s" % a.version,
        "apk_source_commit=%s" % a.commit,
        "apk_sha256=%s" % a.apk_sha256,
        "promoted_commit=%s" % a.head,
        "promoted_source_relation=%s" % relation,
        "apk_source_is_ancestor_of_promoted=%s" % ancestor,
        "changed_application_files=%d" % len(changed),
        "newer_successful_magic_builds=%s" % (",".join(newer) if newer else "none"),
        "decision=%s" % a.authorization,
        "eligible=%s" % ("yes" if not problems else "no"),
    ]
    lines += ["changed_file=%s" % l.replace("\t", " ") for l in changed[:MAX_LISTED_FILES]]
    if len(changed) > MAX_LISTED_FILES:
        lines.append("changed_file_list_truncated=%d more" % (len(changed) - MAX_LISTED_FILES))
    with open(evid, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")

    summary = ["### Version inheritance: selected Magic build `%s`" % a.tag, "",
               "| | |", "|---|---|",
               "| Inherited version | `%s` |" % a.version,
               "| Magic APK source commit | `%s` |" % a.commit,
               "| Promoted source commit | `%s` |" % a.head,
               "| APK SHA-256 | `%s` |" % a.apk_sha256,
               "| Source relation (%s) | **%s** |" % (a.content_paths, relation),
               "| Newer successful Magic builds | %s |" % (", ".join("`%s`" % t for t in newer) if newer else "none"),
               "| Eligible | **%s** |" % ("yes" if not problems else "NO"), ""]
    if relation == "different":
        warn = ("The Android APK %s was built from an EARLIER source than the promoted one: %d application file(s) differ. The Android build does NOT show that the promoted "
                "source was tested on Android. The iOS build inherits only the version and build number (DEC-33, EXC-13)." % (a.tag, len(changed)))
        print("::warning title=Magic APK source differs from the promoted source::" + warn)
        summary += ["> **WARNING: " + warn + "**", ""]
        summary += ["Changed (`git diff --name-status`):", "```"] + [l.replace("\t", " ") for l in changed[:MAX_LISTED_FILES]] + ["```", ""]
    elif relation == "identical":
        summary += ["The application source of the Magic APK and the promoted source are identical.", ""]
    if newer:
        w = "newer successful Magic build(s) exist: %s. The selected build %s is inherited as authorized; no other build is substituted." % (", ".join(newer), a.tag)
        print("::warning title=Newer Magic builds exist::" + w)
        summary += ["> **NOTE: " + w + "**", ""]
    for n in notes:
        print("::warning::" + n)
        summary += ["> " + n, ""]
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a", encoding="utf-8") as f:
            f.write("\n".join(summary) + "\n")
    out_path = os.environ.get("GITHUB_OUTPUT")
    if out_path:
        with open(out_path, "a", encoding="utf-8") as f:
            f.write("source_relation=%s\nnewer_builds=%d\n" % (relation, len(newer)))
    print("\n".join(lines[:12]))
    if problems:
        print("The selected build is NOT eligible (%d reason(s) above). Nothing is inherited." % len(problems))
        return 1
    print("ELIGIBLE: %s (version %s, source %s); promoted source %s is %s" % (a.tag, a.version, a.commit, a.head, relation))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except magic.Refused as e:
        print("NOT ELIGIBLE: %s" % e)
        sys.exit(1)
