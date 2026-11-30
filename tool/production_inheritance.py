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
  * the written decision (the issue comment the record cites, AUT-01) exists on issue #54 or #71, was written by the designated decision account, was never
    edited, and names the inherited version and the accepted staging commit (the applicability of the decision to THIS delivery);
  * the accepted commit is a promotion merge on the first-parent history of the staging side of the promoted commit, and the staging record it carries was
    AUTHORIZED for the staging application and for exactly the inherited version, with its Magic allocation tag magic/X.Y.Z+N;
  * that allocation exists and points at the Magic source commit the staging record names (the number was allocated by Magic, not by anything here);
  * the durable delivery evidence of that staging delivery is in the promoted commit's tree, is internally consistent and names the same commit, version, build and
    staging application, shows a validated and uploaded IPA (`uploaded=yes`, exit codes 0, a delivery UUID), and matches its committed SHA-256 sums;
  * the application content (--content-paths) of the promoted commit is IDENTICAL to that of the accepted staging delivery (DP-02, option A, DEC-40);
  * pubspec.yaml of the promoted commit carries the inherited version name and a floor not above the inherited build number, and `tool/magic.py apply` turns it
    into exactly the inherited version;
  * the version is not consumed on the production side: no earlier production promotion carried an AUTHORIZED production record (or the older production release
    record) of it, and its build number is above the published iOS floor of config/release/published_versions.json when one is recorded.

What it deliberately does NOT do:
  * It evaluates no acceptance criteria. Which validation makes a staging delivery acceptable for production (UNR-06, UNR-08) is not established; the production
    gate fails closed until it is (DEC-41), and this tool says so in its evidence. It establishes identity, authenticity, applicability and consistency only.
  * It decides nothing of UNR-09. A number that an AUTHORIZED production promotion already carried is consumed, whatever the outcome: that is the conservative
    default of Chapter 3, unchanged. When a number is consumed per distribution channel, partial delivery and any retry are not decided here, and the store-side
    upload history (App Store Connect, which needs the Apple key) is not read here: it remains a manual prerequisite of the operator.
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


def git_bytes(git_dir, args):
    p = subprocess.run(["git", "-C", git_dir] + args, capture_output=True, stdin=subprocess.DEVNULL)
    return p.returncode, p.stdout


def git_text(git_dir, args):
    rc, out = git_bytes(git_dir, args)
    return rc, out.decode("utf-8", "replace")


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

    # ---- AUT-01: the written decision, and that it applies to THIS delivery ---------------------------------------------------------------------------
    mu = stg.RE_AUTH_URL.match(a.authorization)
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
            if c.get("author_association") not in stg.DECIDER_ASSOCIATIONS:
                no("the decision comment %s was written by '%s' (%s), who is neither an owner, a member nor a collaborator" % (cid, login, c.get("author_association")))
            elif login not in stg.DECIDER_ACCOUNTS:
                no("the decision comment %s was written by '%s', not by the designated decision account (%s)" % (cid, login, ", ".join(stg.DECIDER_ACCOUNTS)))
            else:
                yes("the decision comment %s was written by %s (%s)" % (cid, login, c.get("author_association")))
            if c.get("created_at") != c.get("updated_at"):
                no("the decision comment %s was edited after it was written (%s, then %s): a new comment is the decision" % (cid, c.get("created_at"), c.get("updated_at")))
            body = c.get("body") or ""
            # The whole version, not a prefix of a longer one (1.0.5+1000500 is inside 1.0.5+10005004).
            if re.search(r"(?<![0-9A-Za-z+.])" + re.escape(a.version) + r"(?![0-9A-Za-z])", body):
                yes("the decision comment names the version %s" % a.version)
            else:
                no("the decision comment %s does not name the inherited version %s" % (cid, a.version))
            if any(len(t) >= 12 and a.accepted_commit.startswith(t) for t in re.findall(r"(?<![0-9A-Za-z])[0-9a-f]{12,40}(?![0-9A-Za-z])", body)):
                yes("the decision comment names the accepted staging delivery %s" % a.accepted_commit[:12])
            else:
                no("the decision comment %s does not name the accepted staging delivery %s (at least 12 characters of its commit)" % (cid, a.accepted_commit))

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

    # ---- consumption (PRD-09; the conservative default of Chapter 3, UNR-09 untouched) ---------------------------------------------------------------------
    if p2 is not None:
        prev = parents[0]
        rc, prior = git_text(gd, ["log", "--first-parent", "--format=%H", prev, "--", PRODUCTION_RECORD])
        if rc != 0:
            no("the earlier production promotions cannot be established (git log of %s before %s failed)" % (PRODUCTION_RECORD, a.head))
        else:
            spent = []
            for c in prior.split():
                rc2, rec = git_text(gd, ["show", "%s:%s" % (c, PRODUCTION_RECORD)])
                st_ = re.search(RE_REC_KV % "G2S-PRODUCTION-STATUS", rec, re.M) if rc2 == 0 else None
                ver_ = re.search(RE_REC_KV % "G2S-PRODUCTION-VERSION", rec, re.M) if rc2 == 0 else None
                if st_ and ver_ and st_.group(1).strip() == "AUTHORIZED" and ver_.group(1).strip() == a.version:
                    spent.append(c)
            legacy = "docs/release-records/ios-%s-%s.md" % (name, build)
            rc3, lrec = git_text(gd, ["show", "%s:%s" % (prev, legacy)])
            if rc3 == 0 and re.search(r"^G2S-STATUS: AUTHORIZED$", lrec, re.M):
                spent.append("the older production record " + legacy)
            if spent:
                no("the version %s was already carried by an AUTHORIZED production record (%s): its number is consumed, whatever the outcome (Chapter 3, UNR-09: the conservative default; "
                   "a new Magic build, staging delivery, acceptance and authorization are needed)" % (a.version, spent[0]))
            else:
                yes("no earlier production promotion carried an AUTHORIZED record of %s" % a.version)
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
        "acceptance_policy=not evaluated (UNR-06 is not established; the production gate fails closed, DEC-41)",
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
               "| Acceptance policy | not evaluated (`UNR-06`; the gate fails closed, `DEC-41`) |",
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
    print("\n".join(lines[:14]))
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
