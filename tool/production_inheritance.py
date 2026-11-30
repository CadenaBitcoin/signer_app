#!/usr/bin/env python3
"""Version inheritance of the iOS PRODUCTION delivery from one specifically accepted staging delivery (DEC-34, DEC-36, DEC-40, PRD-09, PRD-11, PRD-17; step P9).

    tool/production_inheritance.py verify --repo OWNER/NAME --version X.Y.Z+N --accepted-commit SHA --head PRODUCTION_PROMOTION_SHA \
        --content-paths "P1 P2 ..." --authorization URL --out DIR [--git-dir DIR]

The production authorization record (config/release/authorization/production.record, read by tool/check_production_authorization.sh) names ONE accepted staging
delivery (the promotion commit on `staging` it ran on) and the version of that delivery. Nothing is allocated here and nothing is chosen here: the number is the
one Magic allocated for the staging delivery (DEC-32, DEC-33), the latest delivery is never selected, and no other is substituted. The build number is written
into the runner's own pubspec.yaml by the existing mechanism, `tool/magic.py apply`, exactly as the staging delivery does; this tool only proves that mechanism
would yield the inherited version from the promoted commit's pubspec.yaml (floor), and writes nothing to the repository or to GitHub.

It refuses (exit 1, every reason printed) unless
  * the written decision that AUTHORIZES the production delivery (the issue comment the record cites, AUT-01) exists on issue #54 or #71, was written by the designated
    decision account, was never edited, and names the inherited version and the accepted staging commit (the applicability of the decision to THIS delivery);
  * the CTO's separate, written ACCEPTANCE of that staging delivery (UNR-06, DEC-44; the comment G2S-PRODUCTION-ACCEPTANCE cites) satisfies the same authenticity rules, is
    another comment than the authorization and was written before it, names the version (which carries the build number) and the accepted commit, says `ACCEPTANCE:
    ACCEPTED` and cites the functional testing performed or reviewed (`FUNCTIONAL-TESTING: <reference>`). A successful staging delivery alone is no acceptance;
  * the accepted commit is a promotion merge on the first-parent history of the staging side of the promoted commit, and the staging record it carries was
    AUTHORIZED for the staging application and for exactly the inherited version, with its Magic allocation tag magic/X.Y.Z+N;
  * that allocation exists and points at the Magic source commit the staging record names (the number was allocated by Magic, not by anything here);
  * the durable delivery evidence of that staging delivery is in the promoted commit's tree, is internally consistent and names the same commit, version, build and
    staging application, shows a validated and uploaded IPA (`uploaded=yes`, exit codes 0, a delivery UUID), and matches its committed SHA-256 sums;
  * the application content (--content-paths) of the promoted commit is IDENTICAL to that of the accepted staging delivery (DP-02, option A, DEC-40);
  * pubspec.yaml of the promoted commit carries the inherited version name and a floor not above the inherited build number, and `tool/magic.py apply` turns it
    into exactly the inherited version;
  * the version was not DELIVERED (UNR-09, DEC-45): its build number is above the published iOS floor of config/release/published_versions.json when one is recorded, and no
    committed production delivery evidence of it says `uploaded=yes`. A version and a build number identify an accepted release, not a build attempt: an earlier AUTHORIZED
    production promotion of the same version is NOT consumption. It is an earlier ATTEMPT, and a new, freshly authorized promotion may repeat it only after the CTO's written
    RECOVERY statement (G2S-PRODUCTION-RECOVERY): an unedited comment of the designated account that names the version and EVERY earlier attempt (the promotion commits),
    says `RECOVERY: NOT-DELIVERED`, cites how the outcome was reconciled against App Store Connect (`RECOVERY-RECONCILIATION: <reference>`), is another comment than the
    acceptance and the authorization and was written before the latter. Without it an earlier attempt is an UNRESOLVED outcome and nothing is inherited: a missing success
    record is never taken as proof that an upload failed. The accepted content is unchanged by a recovery (DEC-40): a change of application content starts again at
    development.

What it deliberately does NOT do:
  * It does not judge the ADEQUACY of the functional testing (DEC-44): only that the CTO's acceptance is authentic, applies to this very delivery and cites its testing.
    No checklist and no test framework is imposed.
  * It allocates nothing: there is no production-side build-number allocation (DEC-34, DEC-36, DEC-45).
  * The store-side upload history (App Store Connect, which needs the Apple key) is not read here: it is what the CTO's reconciliation rests on and a manual
    prerequisite of the operator. Whether an earlier attempt's run is still in progress or concluded is read by the operator tool before the merge
    (tool/apple_credentials.py check-promotion --env production), and the workflow's concurrency group serializes the runs.
  * It reads GitHub with the read access of the workflow's token only, creates no tag, no release and no number.

Standard library, `gh` and `git` only. The constants of the decision (designated account, association filter, comment form) are those of
tool/staging_inheritance.py, which this tool loads as it is, so that the two cannot drift apart.
"""
import sys
import os

if not sys.flags.isolated:
    os.execv(sys.executable, [sys.executable, "-I", os.path.abspath(__file__)] + sys.argv[1:])
sys.dont_write_bytecode = True

import argparse  # noqa: E402
import contextlib  # noqa: E402
import hashlib  # noqa: E402
import importlib.util  # noqa: E402
import io  # noqa: E402
import json  # noqa: E402
import re  # noqa: E402
import shutil  # noqa: E402
import subprocess  # noqa: E402
import tempfile  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, filename))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


stg = _load("staging_inheritance_tool", "staging_inheritance.py")  # the decision account, the comment form and the allocation authority (magic) are used as they are
magic = stg.magic
bm = _load("build_manifest_tool", "build_manifest.py")  # the published-version ledger reader

RE_SHA = stg.RE_SHA
RE_HEX64 = stg.RE_HEX64
RE_VERSION = stg.RE_VERSION
RE_UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
STAGING_BUNDLE_ID = "com.app.cadenabitcoin.staging"
STAGING_RECORD = "config/release/authorization/staging.record"
PRODUCTION_RECORD = "config/release/authorization/production.record"
LEDGER = "config/release/published_versions.json"
# The application content that identity is judged over. It is the list of tool/check_production_authorization.sh (CONTENT_PATHS); the workflow passes that list, and
# a shorter one is refused here, so that a workflow cannot weaken the comparison (FW-DEFECT-08: the staging gate's list lacks `assets`).
REQUIRED_CONTENT_PATHS = ("lib", "ios", "flutter_plugin", "pubspec.yaml", "pubspec.lock", "config/build", "android", "assets")
RE_REC_KV = r"^%s: (.*)$"
MIN_REFERENCE = 8   # the shortest reference to the functional testing or to the reconciliation that is taken for one (not a judgment of it)


def git_bytes(git_dir, args):
    p = subprocess.run(["git", "-C", git_dir] + args, capture_output=True, stdin=subprocess.DEVNULL)
    return p.returncode, p.stdout


def git_text(git_dir, args):
    rc, out = git_bytes(git_dir, args)
    return rc, out.decode("utf-8", "replace")


def record_line(gd, head, key):
    """(count, value) of the line G2S-PRODUCTION-<key> of the production record at the promoted commit. The gate (strict parser) is the arbiter of the record; this
    reads the same line the same way as the staging record is read here, and treats anything but exactly one line as absent."""
    rc, txt = git_text(gd, ["show", "%s:%s" % (head, PRODUCTION_RECORD)])
    if rc != 0:
        return 0, None
    ms = re.findall(RE_REC_KV % ("G2S-PRODUCTION-" + key), txt.replace("\r", ""), re.M)
    return len(ms), (ms[0].strip() if len(ms) == 1 else None)


def names_version(body, version):
    """The whole version, not a prefix of a longer one (1.0.5+1000500 is inside 1.0.5+10005004)."""
    return re.search(r"(?<![0-9A-Za-z+.])" + re.escape(version) + r"(?![0-9A-Za-z])", body) is not None


def names_commit(body, sha):
    """At least 12 characters of the commit."""
    return any(len(t) >= 12 and sha.startswith(t) for t in re.findall(r"(?<![0-9A-Za-z])[0-9a-f]{12,40}(?![0-9A-Za-z])", body))


def marker_lines(body, key):
    return re.findall(r"^[ \t]*%s:[ \t]*(.*?)[ \t\r]*$" % re.escape(key), body, re.M)


def kv_lines(text):
    """key=value lines into a dict; None when a key repeats (an ambiguous record is no evidence)."""
    d = {}
    for line in text.splitlines():
        if "=" not in line:
            continue
        k, v = line.split("=", 1)
        if k in d:
            return None
        d[k] = v
    return d


def main(argv=None):
    p = argparse.ArgumentParser(prog="tool/production_inheritance.py", allow_abbrev=False)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("verify")
    for k in ("repo", "version", "accepted-commit", "head", "content-paths", "authorization", "out"):
        s.add_argument("--" + k, required=True)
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

    gd = a.git_dir
    # ---- the shape of what the record names ---------------------------------------------------------------------------------------------------------
    if not (magic.RE_REPO.match(a.repo) and RE_SHA.match(a.accepted_commit) and RE_SHA.match(a.head) and RE_VERSION.match(a.version)):
        print("NOT ELIGIBLE: the repository, the commits or the version are malformed")
        return 1
    name, build = a.version.split("+", 1)
    tag = "magic/" + a.version
    paths = a.content_paths.split()
    missing = [x for x in REQUIRED_CONTENT_PATHS if x not in paths]
    if missing:
        print("NOT ELIGIBLE: the application content paths given lack %s: the identity of the source is judged over the complete list of the production gate" % ", ".join(missing))
        return 1
    have = all(git_bytes(gd, ["cat-file", "-e", c + "^{commit}"])[0] == 0 for c in (a.accepted_commit, a.head))
    if not have:
        print("NOT ELIGIBLE: the accepted staging commit or the promoted commit is not in this checkout (the checkout needs the full history)")
        return 1

    # ---- the promotion: head merges the staging side; the accepted delivery is a promotion on that side's first-parent history -----------------------------
    rc, hdr = git_text(gd, ["cat-file", "commit", a.head])
    parents = [l.split()[1] for l in hdr.split("\n\n", 1)[0].splitlines() if l.startswith("parent ")]
    p2 = parents[1] if len(parents) == 2 else None
    if p2 is None:
        no("the promoted commit %s has %d parent(s); a production promotion is a merge commit with exactly two" % (a.head, len(parents)))
    else:
        rc, fp = git_text(gd, ["rev-list", "--first-parent", p2])
        rc2, ahdr = git_text(gd, ["cat-file", "commit", a.accepted_commit])
        aparents = [l for l in ahdr.split("\n\n", 1)[0].splitlines() if l.startswith("parent ")]
        if rc != 0 or a.accepted_commit not in fp.split():
            no("the accepted staging commit %s is not on the first-parent history of the merged staging side %s" % (a.accepted_commit, p2))
        elif len(aparents) != 2:
            no("the accepted staging commit %s has %d parent(s); a staging delivery runs on a promotion merge commit with exactly two" % (a.accepted_commit, len(aparents)))
        else:
            yes("the accepted staging commit %s is a promotion on the history of the merged staging side %s" % (a.accepted_commit, p2))

    # ---- the release identity of the staging delivery: the staging record it ran on --------------------------------------------------------------------
    rc, srec = git_text(gd, ["show", "%s:%s" % (a.accepted_commit, STAGING_RECORD)])
    magic_commit = ""
    if rc != 0:
        no("the accepted staging commit has no %s: it is not a staging delivery" % STAGING_RECORD)
    else:
        def sfield(key):
            ms = re.findall(RE_REC_KV % ("G2S-STAGING-" + key), srec, re.M)
            return ms[0].strip() if len(ms) == 1 else None
        for key, want in (("STATUS", "AUTHORIZED"), ("BUNDLE-ID", STAGING_BUNDLE_ID), ("VERSION", a.version), ("MAGIC-TAG", tag)):
            got = sfield(key)
            if got == want:
                yes("the staging record of the accepted delivery says %s = %s" % (key, want))
            else:
                no("the staging record of the accepted delivery says %s = %r, expected %r" % (key, got, want))
        magic_commit = sfield("MAGIC-COMMIT") or ""
        if not RE_SHA.match(magic_commit):
            no("the staging record of the accepted delivery names no valid Magic source commit")
            magic_commit = ""

    # ---- the allocation: the number was allocated by Magic; nothing is allocated here -----------------------------------------------------------------
    target = magic.tag_target(a.repo, tag)
    if target is None:
        no("the allocation tag %s does not exist: a number that Magic never allocated is not inherited, and none is allocated here" % tag)
    elif magic_commit and target != magic_commit:
        no("the allocation tag %s points at %s, the staging record names %s as the Magic source" % (tag, target, magic_commit))
    elif magic_commit:
        yes("the allocation tag %s points at the Magic source commit %s of the staging delivery" % (tag, target))

    # ---- AUT-01: the written decisions. Three comments, three decisions: the acceptance of the staging delivery (UNR-06), the recovery statement (UNR-09, only when an
    # ---- earlier attempt exists) and the authorization of this production delivery. Each is authentic (the designated account, never edited, on issue #54 or #71) --------
    def decision_comment(what, url):
        """The comment a record line cites, when it is AUTHENTIC; None (a reason printed) otherwise. Authenticity only: what it says is judged by the caller."""
        mu = stg.RE_AUTH_URL.match(url or "")
        if not mu:
            no("the %s is not a comment of issue #54 or #71" % ("authorization" if what == "decision" else what))
            return None
        issue, cid = mu.group(1), mu.group(2)
        rc, out, err = magic.gh(["api", "repos/%s/issues/comments/%s" % (a.repo, cid)])
        try:
            c = json.loads(out) if rc == 0 else None
        except ValueError:
            c = None
        if not c:
            no("the written %s (comment %s) cannot be read: %s" % (what, cid, (err.strip().splitlines() or ["no answer"])[-1]))
            return None
        good = True
        if not str(c.get("issue_url", "")).endswith("/issues/" + issue):
            no("the %s comment %s is not on issue #%s" % (what, cid, issue))
            good = False
        login = (c.get("user") or {}).get("login", "")
        if c.get("author_association") not in stg.DECIDER_ASSOCIATIONS:
            no("the %s comment %s was written by '%s' (%s), who is neither an owner, a member nor a collaborator" % (what, cid, login, c.get("author_association")))
            good = False
        elif login not in stg.DECIDER_ACCOUNTS:
            no("the %s comment %s was written by '%s', not by the designated decision account (%s)" % (what, cid, login, ", ".join(stg.DECIDER_ACCOUNTS)))
            good = False
        else:
            yes("the %s comment %s was written by %s (%s)" % (what, cid, login, c.get("author_association")))
        if c.get("created_at") != c.get("updated_at"):
            no("the %s comment %s was edited after it was written (%s, then %s): a new comment is the decision" % (what, cid, c.get("created_at"), c.get("updated_at")))
            good = False
        c["_cid"] = cid
        c["_good"] = good
        return c

    auth_c = decision_comment("decision", a.authorization)
    if auth_c:
        body = auth_c.get("body") or ""
        if names_version(body, a.version):
            yes("the decision comment names the version %s" % a.version)
        else:
            no("the decision comment %s does not name the inherited version %s" % (auth_c["_cid"], a.version))
        if names_commit(body, a.accepted_commit):
            yes("the decision comment names the accepted staging delivery %s" % a.accepted_commit[:12])
        else:
            no("the decision comment %s does not name the accepted staging delivery %s (at least 12 characters of its commit)" % (auth_c["_cid"], a.accepted_commit))

    # ---- UNR-06, DEC-44: the CTO's own, separate acceptance of THIS staging delivery -----------------------------------------------------------------------------
    n_acc, acc_url = record_line(gd, a.head, "ACCEPTANCE")
    acc_c = None
    if n_acc != 1:
        no("the production record of the promoted commit has no single G2S-PRODUCTION-ACCEPTANCE line: a successful staging delivery alone is no functional acceptance (DEC-44)")
    else:
        acc_c = decision_comment("acceptance", acc_url)
    if acc_c:
        body = acc_c.get("body") or ""
        if names_version(body, a.version):
            yes("the acceptance comment names the version %s (and so its build number)" % a.version)
        else:
            no("the acceptance comment %s does not name the version and build number %s of the staging release" % (acc_c["_cid"], a.version))
        if names_commit(body, a.accepted_commit):
            yes("the acceptance comment names the accepted staging delivery %s" % a.accepted_commit[:12])
        else:
            no("the acceptance comment %s does not name the commit of the accepted staging delivery %s (at least 12 characters)" % (acc_c["_cid"], a.accepted_commit))
        marks = marker_lines(body, "ACCEPTANCE")
        if marks == ["ACCEPTED"]:
            yes("the acceptance comment says ACCEPTANCE: ACCEPTED")
        else:
            no("the acceptance comment %s carries no single line 'ACCEPTANCE: ACCEPTED' (found %s)" % (acc_c["_cid"], marks if marks else "none"))
        refs = marker_lines(body, "FUNCTIONAL-TESTING")
        if len(refs) == 1 and len(refs[0]) >= MIN_REFERENCE:
            yes("the acceptance comment cites the functional testing performed or reviewed (its adequacy is the CTO's decision and is not judged here)")
        else:
            no("the acceptance comment %s carries no single line 'FUNCTIONAL-TESTING: <reference>' of at least %d characters" % (acc_c["_cid"], MIN_REFERENCE))
        if auth_c:
            if acc_c["_cid"] == auth_c["_cid"]:
                no("the acceptance and the authorization are the same comment: they are separate decisions (DEC-44)")
            elif not (acc_c.get("created_at") and auth_c.get("created_at") and acc_c["created_at"] < auth_c["created_at"]):
                no("the acceptance comment %s (%s) was not written before the authorization comment %s (%s): the acceptance comes first" % (
                    acc_c["_cid"], acc_c.get("created_at"), auth_c["_cid"], auth_c.get("created_at")))
            else:
                yes("the acceptance was written before, and apart from, the authorization of the production delivery")

    # ---- the durable delivery evidence of the staging delivery, in the promoted commit's tree -------------------------------------------------------------
    ev_dir = "docs/release-records/evidence/staging-%s-%s" % (name, build)
    ev = {}
    for rel in ("delivery/delivery-record.txt", "delivery/upload-result.txt", "delivery/v1-identity.txt", "SHA256SUMS.evidence.txt"):
        rc, data = git_bytes(gd, ["show", "%s:%s/%s" % (a.head, ev_dir, rel)])
        ev[rel] = data if rc == 0 else None
    absent = [k for k, v in ev.items() if v is None]
    if absent:
        no("the staging delivery evidence is missing from the promoted commit (%s/: %s): a delivery without its durable evidence is not inherited" % (ev_dir, ", ".join(absent)))
    else:
        dr = kv_lines(ev["delivery/delivery-record.txt"].decode("utf-8", "replace"))
        ur = kv_lines(ev["delivery/upload-result.txt"].decode("utf-8", "replace"))
        v1 = kv_lines(ev["delivery/v1-identity.txt"].decode("utf-8", "replace"))
        if dr is None or ur is None or v1 is None:
            no("the delivery evidence repeats a key: an ambiguous record is no evidence")
        else:
            want = [("environment", "staging"), ("promotion_commit", a.accepted_commit), ("authorized_version", a.version), ("inherited_from_magic_tag", tag),
                    ("bundle_id", STAGING_BUNDLE_ID), ("version", name), ("build", build), ("uploaded", "yes"), ("validate_exit", "0"), ("upload_exit", "0")]
            if magic_commit:
                want.append(("magic_apk_source_commit", magic_commit))
            bad = [(k, dr.get(k), w) for k, w in want if dr.get(k) != w]
            if bad:
                no("the delivery record disagrees with the accepted delivery: " + "; ".join("%s is %r, expected %r" % b for b in bad))
            else:
                yes("the delivery record names the accepted commit, the version, the Magic tag, the staging application and a validated, uploaded IPA")
            if not RE_UUID.match(dr.get("delivery_uuid", "")):
                no("the delivery record carries no Apple delivery UUID")
            if not RE_HEX64.match(dr.get("ipa_sha256", "")):
                no("the delivery record carries no IPA SHA-256")
            elif ur.get("ipa_sha256") != dr.get("ipa_sha256") or ur.get("uploaded") != "yes" or ur.get("bundle_id") != STAGING_BUNDLE_ID or ur.get("version") != name or ur.get("build") != build:
                no("the upload result disagrees with the delivery record (IPA digest, upload, application, version or build)")
            else:
                yes("the upload result agrees with the delivery record")
            if (v1.get("CFBundleIdentifier"), v1.get("CFBundleShortVersionString"), v1.get("CFBundleVersion")) != (STAGING_BUNDLE_ID, name, build):
                no("the identity read from the signed IPA (%s, %s, %s) is not the staging application at version %s" % (
                    v1.get("CFBundleIdentifier"), v1.get("CFBundleShortVersionString"), v1.get("CFBundleVersion"), a.version))
            else:
                yes("the identity read from the signed IPA is the staging application at the inherited version")
        sums = {}
        for line in ev["SHA256SUMS.evidence.txt"].decode("utf-8", "replace").splitlines():
            parts = line.split("  ", 1)
            if len(parts) == 2:
                sums[parts[1]] = parts[0]
        wrong = [rel for rel in ("delivery/delivery-record.txt", "delivery/upload-result.txt", "delivery/v1-identity.txt")
                 if sums.get("./" + rel) != hashlib.sha256(ev[rel]).hexdigest()]
        if wrong:
            no("the committed evidence does not match its SHA-256 sums (%s): it was altered or its sums are missing" % ", ".join(wrong))
        else:
            yes("the committed delivery evidence matches its SHA-256 sums")

    # ---- the source: IDENTICAL application content (DP-02, option A, DEC-40) ------------------------------------------------------------------------------
    rc, out = git_text(gd, ["diff", "--name-status", a.accepted_commit, a.head, "--"] + paths)
    if rc not in (0, 1):
        no("the application content of the accepted delivery and of the promoted commit cannot be compared")
        changed, relation = [], "unknown"
    else:
        changed = [l for l in out.splitlines() if l.strip()]
        relation = "identical" if not changed else "different"
        if changed:
            no("the application content of the promoted commit differs from the accepted staging delivery in %d file(s) (%s): only identical content is promoted" % (len(changed), a.content_paths))
        else:
            yes("the application content (%s) of the promoted commit is IDENTICAL to the accepted staging delivery" % a.content_paths)

    # ---- the version on the runner: the floor of pubspec.yaml, and the mechanism that applies the inherited number --------------------------------------------
    rc, pub = git_text(gd, ["show", "%s:pubspec.yaml" % a.head])
    tmpd = tempfile.mkdtemp(prefix="production-inheritance.")
    try:
        if rc != 0:
            no("pubspec.yaml of the promoted commit cannot be read")
        else:
            pp = os.path.join(tmpd, "pubspec.yaml")
            with open(pp, "w", encoding="utf-8", newline="") as f:
                f.write(pub)
            try:
                _lines, _i, xyz, floor = magic.read_pubspec(pp)
                if "%d.%d.%d" % xyz != name:
                    no("pubspec.yaml of the promoted commit is at version %d.%d.%d, the inherited version is %s" % (*xyz, a.version))
                elif floor > int(build):
                    no("pubspec.yaml of the promoted commit declares build %d, above the inherited build %s: the numbers of a version are never lowered" % (floor, build))
                else:
                    ns = argparse.Namespace(build=int(build), pubspec=pp)
                    with contextlib.redirect_stdout(io.StringIO()):
                        magic.cmd_apply(ns)
                    now = magic.read_pubspec(pp)
                    if "%d.%d.%d+%d" % (*now[2], now[3]) == a.version:
                        yes("tool/magic.py apply turns the floor %s+%d of pubspec.yaml into the inherited version %s on the runner (nothing is allocated)" % (name, floor, a.version))
                    else:
                        no("the runner-side application of the build number does not yield the inherited version")
            except magic.Refused as e:
                no("the inherited number cannot be applied to pubspec.yaml: %s" % e)
    finally:
        shutil.rmtree(tmpd, ignore_errors=True)

    # ---- delivered, attempted, recovered (UNR-09, DEC-45): a version and build number identify an accepted RELEASE, not an attempt ----------------------------------
    attempts = []
    if p2 is not None:
        prev = parents[0]
        rc, prior = git_text(gd, ["log", "--first-parent", "--format=%H", prev, "--", PRODUCTION_RECORD])
        if rc != 0:
            no("the earlier production promotions cannot be established (git log of %s before %s failed)" % (PRODUCTION_RECORD, a.head))
        else:
            for c in prior.split():
                rc2, rec = git_text(gd, ["show", "%s:%s" % (c, PRODUCTION_RECORD)])
                st_ = re.search(RE_REC_KV % "G2S-PRODUCTION-STATUS", rec, re.M) if rc2 == 0 else None
                ver_ = re.search(RE_REC_KV % "G2S-PRODUCTION-VERSION", rec, re.M) if rc2 == 0 else None
                if st_ and ver_ and st_.group(1).strip() == "AUTHORIZED" and ver_.group(1).strip() == a.version:
                    attempts.append(c)
            legacy = "docs/release-records/ios-%s-%s.md" % (name, build)
            rc3, lrec = git_text(gd, ["show", "%s:%s" % (prev, legacy)])
            if rc3 == 0 and re.search(r"^G2S-STATUS: AUTHORIZED$", lrec, re.M):
                no("the version %s was authorized by the older production record %s, whose outcome this mechanism does not know: it is not repeated here" % (a.version, legacy))
    # What was DELIVERED is never replaced: the committed production delivery evidence of this version (the operator commits it after a delivery, as for staging) and the published floor.
    pev = "docs/release-records/evidence/production-%s-%s/delivery/delivery-record.txt" % (name, build)
    rc, pdr = git_text(gd, ["show", "%s:%s" % (a.head, pev)])
    if rc == 0:
        pkv = kv_lines(pdr)
        if pkv is None:
            no("the committed production delivery record %s repeats a key: an ambiguous record is no evidence" % pev)
        elif pkv.get("uploaded") == "yes":
            no("the version %s was already DELIVERED to the production application (%s says uploaded=yes): a delivered artifact is never replaced" % (a.version, pev))
        else:
            yes("the committed production delivery record of an earlier attempt says uploaded=%s: not a delivery" % pkv.get("uploaded"))
    rec_c = None
    n_rec, rec_url = record_line(gd, a.head, "RECOVERY")
    if not attempts:
        if n_rec:
            no("the record cites a recovery statement, but no earlier production promotion carried an AUTHORIZED record of %s: there is nothing to recover and the line is removed" % a.version)
        elif p2 is not None:
            yes("no earlier production promotion carried an AUTHORIZED record of %s: this is the first attempt" % a.version)
    else:
        shown = ", ".join(c[:12] for c in attempts)
        if n_rec != 1:
            no("an earlier production promotion carried an AUTHORIZED record of %s (%s): that attempt's outcome is UNRESOLVED and nothing is inherited until the CTO has "
               "reconciled it against App Store Connect and recorded it in writing (G2S-PRODUCTION-RECOVERY; Chapter 3, UNR-09, DEC-45). A missing success record is not "
               "proof that an upload failed" % (a.version, shown))
        else:
            rec_c = decision_comment("recovery", rec_url)
        if rec_c:
            body = rec_c.get("body") or ""
            if names_version(body, a.version):
                yes("the recovery comment names the version %s" % a.version)
            else:
                no("the recovery comment %s does not name the version %s" % (rec_c["_cid"], a.version))
            lost = [c for c in attempts if not names_commit(body, c)]
            if lost:
                no("the recovery comment %s does not name every earlier attempt (at least 12 characters of the promotion commit): %s" % (rec_c["_cid"], ", ".join(c[:12] for c in lost)))
            else:
                yes("the recovery comment names every earlier attempt (%s)" % shown)
            marks = marker_lines(body, "RECOVERY")
            if marks == ["NOT-DELIVERED"]:
                yes("the recovery comment says RECOVERY: NOT-DELIVERED")
            else:
                no("the recovery comment %s carries no single line 'RECOVERY: NOT-DELIVERED' (found %s)" % (rec_c["_cid"], marks if marks else "none"))
            refs = marker_lines(body, "RECOVERY-RECONCILIATION")
            if len(refs) == 1 and len(refs[0]) >= MIN_REFERENCE:
                yes("the recovery comment cites the reconciliation of the outcome against App Store Connect")
            else:
                no("the recovery comment %s carries no single line 'RECOVERY-RECONCILIATION: <reference>' of at least %d characters" % (rec_c["_cid"], MIN_REFERENCE))
            others = [c for c in (acc_c, auth_c) if c]
            if any(c["_cid"] == rec_c["_cid"] for c in others):
                no("the recovery statement is the same comment as the acceptance or the authorization: each is a decision of its own")
            elif auth_c and not (rec_c.get("created_at") and auth_c.get("created_at") and rec_c["created_at"] < auth_c["created_at"]):
                no("the recovery comment %s was not written before the authorization comment %s: the statement comes first" % (rec_c["_cid"], auth_c["_cid"]))
            else:
                yes("an earlier attempt of %s (%s) is repeated by a freshly authorized promotion of the SAME accepted content, after the CTO's written recovery statement" % (a.version, shown))
    rc, led = git_text(gd, ["show", "%s:%s" % (a.head, LEDGER)])
    ledger_note = "no ledger"
    if rc != 0:
        no("%s cannot be read from the promoted commit" % LEDGER)
    else:
        ld = tempfile.mkdtemp(prefix="production-inheritance-ledger.")
        try:
            os.makedirs(os.path.join(ld, "config", "release"))
            with open(os.path.join(ld, LEDGER), "w", encoding="utf-8") as f:
                f.write(led)
            try:
                floor_ios = bm.floor_for(bm.load_ledger(ld), "ios")
            except SystemExit:
                floor_ios = False
            if floor_ios is False:
                no("%s cannot be read or has an unexpected form" % LEDGER)
            elif floor_ios is None:
                ledger_note = "no iOS floor is recorded"
                notes.append("%s records no iOS build number, so no published iOS floor is enforced; the store-side upload history (App Store Connect) is not read here "
                             "and stays a manual prerequisite of the operator (PRD-09, UNR-09)" % LEDGER)
            elif int(build) <= floor_ios:
                no("the build number %s is not above the published iOS floor %d of %s" % (build, floor_ios, LEDGER))
            else:
                ledger_note = "above the published iOS floor %d" % floor_ios
                yes("the build number %s is above the published iOS floor %d" % (build, floor_ios))
        finally:
            shutil.rmtree(ld, ignore_errors=True)

    # ---- the record of it all ----------------------------------------------------------------------------------------------------------------------
    os.makedirs(a.out, exist_ok=True)
    lines = [
        "environment=production",
        "inherited_version=%s" % a.version,
        "inherited_build_number=%s" % build,
        "accepted_staging_commit=%s" % a.accepted_commit,
        "magic_allocation_tag=%s" % tag,
        "magic_source_commit=%s" % (magic_commit or "unknown"),
        "promoted_commit=%s" % a.head,
        "promoted_source_relation=%s" % relation,
        "changed_application_files=%d" % len(changed),
        "staging_evidence=%s/" % ev_dir,
        "published_ios_floor=%s" % ledger_note,
        "decision=%s" % a.authorization,
        "acceptance=%s" % (acc_url if n_acc == 1 else "none"),
        "acceptance_policy=the authenticity and applicability of the CTO's written acceptance are verified; the adequacy of the functional testing is not evaluated (DEC-44)",
        "recovery=%s" % (rec_url if n_rec == 1 else "none"),
        "earlier_attempts=%d" % len(attempts),
        "allocation=none (the number is the one Magic allocated for the staging delivery; production allocates nothing)",
        "eligible=%s" % ("yes" if not problems else "no"),
    ]
    lines += ["changed_file=%s" % l.replace("\t", " ") for l in changed[:60]]
    with open(os.path.join(a.out, "inheritance.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    summary = ["### Production version inheritance: accepted staging delivery `%s`" % a.accepted_commit[:12], "",
               "| | |", "|---|---|",
               "| Inherited version | `%s` |" % a.version,
               "| Magic allocation | `%s` (nothing allocated here) |" % tag,
               "| Promoted source commit | `%s` |" % a.head,
               "| Application content vs the accepted delivery | **%s** |" % relation,
               "| CTO acceptance of the staging delivery | %s (authenticity and applicability verified; adequacy not judged, `DEC-44`) |" % ("cited" if n_acc == 1 else "**none**"),
               "| Earlier attempts of this version | %d%s |" % (len(attempts), " (recovery statement cited, `DEC-45`)" if attempts and n_rec == 1 else ""),
               "| Eligible | **%s** |" % ("yes" if not problems else "NO"), ""]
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
            f.write("source_relation=%s\nmagic_tag=%s\nmagic_commit=%s\n" % (relation, tag, magic_commit))
    print("\n".join(l for l in lines if not l.startswith("eligible=") and not l.startswith("changed_file=")))
    if problems:
        print("The accepted staging delivery is NOT eligible for inheritance (%d reason(s) above). Nothing is inherited." % len(problems))
        return 1
    print("ELIGIBLE: version %s of the accepted staging delivery %s; promoted source %s is %s" % (a.version, a.accepted_commit[:12], a.head[:12], relation))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except magic.Refused as e:
        print("NOT ELIGIBLE: %s" % e)
        sys.exit(1)
