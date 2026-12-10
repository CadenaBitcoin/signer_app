#!/usr/bin/env bash
# Credential-free tests of tool/production_inheritance.py (version inheritance of the iOS PRODUCTION delivery from one accepted staging delivery; Issue #171, step P9).
#
#   tool/test_production_inheritance.sh
#
# The staging test's stand-in for `gh` (tool/fixtures/staging_inheritance/fake_gh.py) answers the READ calls from a scenario, and a wrapper logs every call so that the
# test can show that the tool only ever READS. The repository, the three branches, the staging delivery, its durable evidence and the production history are real
# throwaway git. No network, no token, no build, no Apple. Every identifier, hash and version below is synthetic.
# What this proves: which accepted staging deliveries are eligible for inheritance, what is refused and why, that nothing is allocated, that the CTO's separate written
# acceptance (UNR-06, DEC-44) is required and verified for authenticity and applicability only, and the recovery rule for an earlier attempt of the same version (UNR-09,
# DEC-45): repeatable after the CTO's written statement, never when delivered, never while unresolved. It does not prove GitHub's behavior (the workflow runs the tool there).
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$(python3 -I -c 'import sys; print(sys.executable)')"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/production-inherit-test.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$GH_LOG"\nexec "%s" -I "%s/tool/fixtures/staging_inheritance/fake_gh.py" "$@"\n' "$PY" "$root" > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" PYTHONDONTWRITEBYTECODE=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
exec "$PY" -I - "$root" "$tmp" <<'PY'
import hashlib, json, os, re, subprocess, sys
root, tmp = sys.argv[1], sys.argv[2]
tool = os.path.join(root, "tool", "production_inheritance.py")
passed = failed = 0


def t(desc, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print("ok   " + desc)
    else:
        failed += 1
        print("FAIL " + desc + ("   " + str(detail) if detail else ""))


def sh(args, cwd=None, **kw):
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True, stdin=subprocess.DEVNULL, **kw)


REPO = "CadenaBitcoin/signer_app"
VERSION = "1.0.5+10005005"
STAGING_BUNDLE = "com.app.cadenabitcoin.staging"
PROD_BUNDLE = "com.app.cadenabitcoin"
CONTENT = "lib ios flutter_plugin pubspec.yaml pubspec.lock config/build android assets"
AUTH = "https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-5151"
ACC_URL = "https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-5150"
REC_URL = "https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-5152"
CR = "\r\n"
UUID = "ba96a2e7-1f89-4ea7-8c64-3e4006533e8e"
IPA = "19" * 32
n = [0]


def sha(b):
    return hashlib.sha256(b).hexdigest()


def build(**o):
    """A fresh, valid scenario; every keyword overrides one part. Returns a dict with the repository, the commits and the scenario files."""
    n[0] += 1
    d = os.path.join(tmp, "s%d" % n[0]); repo = os.path.join(d, "repo"); os.makedirs(repo)
    ver = o.get("version", VERSION); name, bld = ver.split("+")
    g = lambda *a: sh(["git"] + list(a), repo)

    def w(path, text, mode="w"):
        p = os.path.join(repo, path); os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, mode) as f:
            f.write(text)

    def commit(msg):
        g("add", "-A"); r = g("commit", "-q", "-m", msg); assert r.returncode == 0, r.stderr
        return g("rev-parse", "HEAD").stdout.strip()

    g("init", "-q", "-b", "development")
    for p, c in (("lib/a.dart", "a\n"), ("assets/transparentLogo.png", "logo\n"), ("config/build/staging.json", "{}\n"), ("config/build/production.json", "{}\n"),
                 ("ios/x", "x\n"), ("android/x", "x\n"), ("flutter_plugin/x", "x\n"), ("pubspec.lock", ""), ("docs/x.md", "x\n")):
        w(p, c)
    w("pubspec.yaml", "name: signer\nversion: 1.0.4+1000035\n")
    ledger = {"schema": "cadena-published-versions/1", "entries": [{"platform": "android", "channel": "google-play", "package": "p", "version_name": "1.0.4", "version_code": 1000035}]}
    if "ios_floor" in o:
        ledger["entries"].append({"platform": "ios", "channel": "app-store", "package": "q", "version_name": "1.0.4", "version_code": o["ios_floor"]})
    w("config/release/published_versions.json", o["ledger_text"] if "ledger_text" in o else json.dumps(ledger))
    base = commit("base")
    g("branch", "staging"); g("branch", "production")
    magic_commit = base
    # the feature commit carries the staging record that authorized the delivery
    w("lib/b.dart", "b\n")
    w("pubspec.yaml", "name: signer\nversion: %s\n" % o.get("pubver", "1.0.5+10005002"))
    if o.get("stg_record", True):
        rec = ["G2S-STAGING-STATUS: " + o.get("stg_status", "AUTHORIZED"), "G2S-STAGING-VERSION: " + o.get("stg_version", ver), "G2S-STAGING-BUNDLE-ID: " + o.get("stg_bundle", STAGING_BUNDLE),
               "G2S-STAGING-MAGIC-TAG: " + o.get("stg_tag", "magic/" + ver), "G2S-STAGING-MAGIC-COMMIT: " + o.get("stg_magic", magic_commit)]
        w("config/release/authorization/staging.record", "\n".join(rec) + "\n")
    F = commit("feature")
    g("checkout", "-q", "staging"); g("merge", "-q", "--no-ff", "development", "-m", "Merge pull request #1 from CadenaBitcoin/development")
    A = g("rev-parse", "HEAD").stdout.strip()
    g("checkout", "-q", "development")
    # after the delivery: the record withdrawn, the durable evidence, what a later change of the source (drift) does
    w("config/release/authorization/staging.record", "G2S-STAGING-STATUS: WITHDRAWN\nG2S-STAGING-VERSION: %s\n" % ver)
    dr = {"environment": "staging", "promotion_commit": o.get("ev_commit", A), "promotion_subject": "Merge pull request #1", "authorized_version": o.get("ev_version", ver),
          "inherited_from_magic_tag": "magic/" + ver, "magic_apk_source_commit": magic_commit, "bundle_id": o.get("ev_bundle", STAGING_BUNDLE), "version": name,
          "build": o.get("ev_build", bld), "ipa_sha256": IPA, "uploaded": o.get("ev_uploaded", "yes"), "validate_exit": o.get("ev_validate", "0"), "upload_exit": "0",
          "delivery_uuid": o.get("ev_uuid", UUID), "run": "https://example.invalid/run"}
    ur = {"ipa_sha256": o.get("ur_ipa", IPA), "bundle_id": STAGING_BUNDLE, "version": name, "build": bld, "validate_exit": "0", "upload_exit": "0", "uploaded": "yes"}
    v1 = {"CFBundleIdentifier": STAGING_BUNDLE, "CFBundleShortVersionString": name, "CFBundleVersion": o.get("v1_build", bld)}
    kv = lambda dct: "".join("%s=%s\n" % kvp for kvp in dct.items())
    files = {"delivery/delivery-record.txt": kv(dr) + ("uploaded=yes\n" if o.get("ev_dup") else ""), "delivery/upload-result.txt": kv(ur), "delivery/v1-identity.txt": kv(v1), "build/build.txt": "synthetic\n"}
    evd = "docs/release-records/evidence/staging-%s-%s" % (name, bld)
    sums = ""
    for rel, text in sorted(files.items()):
        if rel in o.get("ev_missing", ()):
            continue
        w("%s/%s" % (evd, rel), text)
        sums += "%s  ./%s\n" % (sha(text.encode()) if not (o.get("ev_tamper") == rel) else "0" * 64, rel)
    if "SHA256SUMS.evidence.txt" not in o.get("ev_missing", ()):
        w("%s/SHA256SUMS.evidence.txt" % evd, sums)
    if o.get("drift") == "lib":
        w("lib/a.dart", "changed\n")
    elif o.get("drift") == "assets":
        w("assets/transparentLogo.png", "changed logo\n")
    elif o.get("drift") == "config":
        w("config/build/production.json", '{"x": 1}\n')
    elif o.get("drift") == "pubspec":
        w("pubspec.yaml", "name: signer\nversion: %s\n" % o.get("drift_pubver", "1.0.5+10005003"))
    w("docs/y.md", "a document that a delivery adds\n")
    # the production record carried by the promotion: the lines of it that this tool reads (the gate, which reads all of them, has its own test)
    n_prior = o.get("attempts", 1 if o.get("prior") == "production" else 0)
    n_att = n_prior if (o.get("prior_status", "AUTHORIZED") == "AUTHORIZED" and o.get("prior_version", ver) == ver) else 0   # the attempts that count
    pr = ["G2S-PRODUCTION-STATUS: AUTHORIZED", "G2S-PRODUCTION-VERSION: " + ver]
    if o.get("acc_line", True):
        pr.append("G2S-PRODUCTION-ACCEPTANCE: " + o.get("acc_url", ACC_URL))
    if o.get("recovery_line", n_att > 0):
        pr.append("G2S-PRODUCTION-RECOVERY: " + o.get("rec_url", REC_URL))
    w("config/release/authorization/production.record", "\n".join(pr) + "\n")
    D = commit("after the delivery")
    g("checkout", "-q", "staging"); g("merge", "-q", "--no-ff", "development", "-m", "Merge pull request #2 from CadenaBitcoin/development")
    B = g("rev-parse", "HEAD").stdout.strip()
    g("checkout", "-q", "production")
    prior = o.get("prior")
    attempt_shas = []
    if prior == "production" or o.get("attempts"):
        for i in range(o.get("attempts", 1)):
            w("config/release/authorization/production.record", "G2S-PRODUCTION-STATUS: %s\nG2S-PRODUCTION-VERSION: %s\n# attempt %d\n" % (o.get("prior_status", "AUTHORIZED"), o.get("prior_version", ver), i))
            attempt_shas.append(commit("an earlier production promotion %d" % i))
    elif prior == "legacy":
        w("docs/release-records/ios-%s-%s.md" % (name, bld), "# record\nG2S-STATUS: AUTHORIZED\n")
        commit("an earlier production record")
    if o.get("delivered_evidence"):
        w("docs/release-records/evidence/production-%s-%s/delivery/delivery-record.txt" % (name, bld), "environment=production\nuploaded=%s\n" % o["delivered_evidence"])
        commit("production delivery evidence")
    side = o.get("side", "staging")
    if side == "dev":
        g("checkout", "-q", "development"); w("docs/z.md", "z\n"); commit("development only"); g("checkout", "-q", "production")
        g("merge", "-q", "--no-ff", "-X", "theirs", "development", "-m", "Merge pull request #3 from CadenaBitcoin/development")
    elif side == "ff":
        g("merge", "-q", "--ff-only", "staging")
    else:
        g("merge", "-q", "--no-ff", "-X", "theirs", "staging", "-m", "Merge pull request #3 from CadenaBitcoin/staging")
    H = g("rev-parse", "HEAD").stdout.strip()
    g("checkout", "-q", "development")
    accepted = {"A": A, "B": B, "F": F, "none": "e" * 40}.get(o.get("accepted", "A"), A)
    head = {"H": H, "F": F}.get(o.get("head", "H"), H)
    def mk_comment(prefix, body, created, **dflt):
        g_ = lambda k, dv: o.get(prefix + k, dv)
        return {"issue_url": "https://api.github.com/repos/%s/issues/%s" % (REPO, g_("issue", dflt.get("issue", "54"))), "user": {"login": g_("login", "CadenaWizard")},
                "author_association": g_("assoc", "MEMBER"), "created_at": g_("created", created), "updated_at": g_("updated", g_("created", created)), "body": body}
    # the authorization (the decision to deliver), the acceptance (UNR-06) and the recovery statement (UNR-09): three comments of the CTO, in that time order reversed (acceptance, recovery, authorization)
    body = o.get("body", "I accept the staging delivery %s (version %s) for production." % (A[:12], ver))
    comment = mk_comment("", body, "2026-11-30T10:00:00Z", issue=o.get("comment_issue", "54"))
    comment["updated_at"] = o.get("updated", comment["created_at"])
    acc_body = o.get("acc_body", CR.join(["ACCEPTANCE: ACCEPTED", "Staging delivery %s, version %s (build %s)." % (A[:12], ver, bld),
                                          "FUNCTIONAL-TESTING: manual review of the staging build, notes in issue #54", ""]))
    acc = mk_comment("acc_", acc_body, "2026-11-30T09:00:00Z")
    rec_body = o.get("rec_body", CR.join(["RECOVERY: NOT-DELIVERED", "Version %s; earlier attempt(s): %s" % (ver, " ".join(x[:12] for x in attempt_shas)),
                                          "RECOVERY-RECONCILIATION: App Store Connect build list checked on 2026-11-30, no build %s" % bld, ""]))
    rec = mk_comment("rec_", rec_body, "2026-11-30T09:30:00Z")
    comments = {}
    if not o.get("no_comment"): comments["5151"] = comment
    if not o.get("acc_no_comment"): comments["5150"] = acc
    if not o.get("rec_no_comment"): comments["5152"] = rec
    tags = {} if o.get("no_tag") else {"magic/" + ver: o.get("tag_target", magic_commit)}
    sc = {"repo": REPO, "assets_dir": d, "tags": tags, "release": None, "comment": None, "comments": comments, "published_tags": []}
    sp = os.path.join(d, "scenario.json"); json.dump(sc, open(sp, "w"))
    return {"d": d, "repo": repo, "A": A, "B": B, "F": F, "D": D, "H": H, "accepted": accepted, "head": head, "attempts": attempt_shas, "scenario": sp, "out": os.path.join(d, "out"), "version": ver}


def run(s, **kw):
    args = {"repo": REPO, "version": s["version"], "accepted-commit": s["accepted"], "head": s["head"], "content-paths": CONTENT, "authorization": AUTH, "out": s["out"], "git-dir": s["repo"]}
    args.update({k.replace("_", "-"): v for k, v in kw.items()})
    cmd = [sys.executable, "-I", tool, "verify"]
    for k, v in args.items():
        cmd += ["--" + k, v]
    log = os.path.join(s["d"], "gh.log")
    env = dict(os.environ, FAKE_GH_SCENARIO=s["scenario"], GH_LOG=log, GITHUB_OUTPUT=os.path.join(s["d"], "gh_output"), GITHUB_STEP_SUMMARY=os.path.join(s["d"], "summary.md"))
    r = subprocess.run(cmd, capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL)
    return r


def refused(desc, reason, kw=None, **o):
    s = build(**o)
    r = run(s, **(kw or {}))
    t("refused: " + desc, r.returncode == 1 and reason in r.stdout and "ELIGIBLE: version" not in r.stdout, (r.returncode, r.stdout[-700:], r.stderr[-300:]))
    return s, r


print("== the eligible delivery")
s = build(); r = run(s)
t("the accepted staging delivery is eligible when everything matches", r.returncode == 0 and "ELIGIBLE: version %s" % VERSION in r.stdout, r.stdout[-800:] + r.stderr[-300:])
ev = open(os.path.join(s["out"], "inheritance.txt")).read()
t("the evidence names the version, the build number, the accepted commit, the Magic allocation, the promoted commit and the decision", all(x in ev for x in (
    "inherited_version=" + VERSION, "inherited_build_number=10005005", "accepted_staging_commit=" + s["A"], "magic_allocation_tag=magic/" + VERSION, "promoted_commit=" + s["H"], "decision=" + AUTH, "eligible=yes")))
t("the source is IDENTICAL although the delivery added documents, evidence and a withdrawn record in between", "promoted_source_relation=identical" in ev and "changed_application_files=0" in ev)
t("the evidence says that nothing is allocated, names the acceptance, and says that the adequacy of the testing is not evaluated (UNR-06, DEC-44)", "allocation=none" in ev and "acceptance=" + ACC_URL in ev
  and "adequacy of the functional testing is not evaluated" in ev and "recovery=none" in ev and "earlier_attempts=0" in ev)
t("tool/magic.py apply yields the inherited version from the floor of pubspec.yaml (the existing runner-side mechanism)", "turns the floor 1.0.5+10005002 of pubspec.yaml into the inherited version " + VERSION in r.stdout)
t("the step summary and the outputs are written", "Production version inheritance" in open(os.path.join(s["d"], "summary.md")).read() and "source_relation=identical" in open(os.path.join(s["d"], "gh_output")).read())
t("an unrecorded iOS published floor is reported, never invented", "records no iOS build number" in r.stdout)
calls = open(os.path.join(s["d"], "gh.log")).read().splitlines()
t("the tool only READS from GitHub: the decision comment, the acceptance comment and the allocation tag, nothing else (calls: %s)" % calls, len(calls) == 3 and all(c.startswith("api repos/%s/issues/comments/" % REPO) or c.startswith("api repos/%s/git/ref/tags/" % REPO) for c in calls)
  and not any(x in c.split() for c in calls for x in ("-X", "POST", "-f", "-F", "--method")))
r = run(build(pubver="1.0.5+10005005"));
t("a floor equal to the inherited number is accepted", r.returncode == 0, r.stdout[-400:])
r = run(build(), version=VERSION)
t("the tool is deterministic: the same inputs give the same verdict", r.returncode == 0)

print("== the written decision (AUT-01): authentic and applicable to THIS delivery")
refused("no comment can be read", "cannot be read", no_comment=True)
refused("written by another account", "not by the designated decision account", login="someone")
refused("an author who is neither owner, member nor collaborator", "neither an owner, a member nor a collaborator", assoc="NONE")
refused("edited after it was written", "was edited after it was written", updated="2026-11-30T11:00:00Z")
refused("on another issue", "is not on issue #54", comment_issue="99")
refused("not naming the inherited version", "does not name the inherited version", body="I accept the staging delivery %s for production." % ("d" * 12))
s0 = build(); refused("naming only a longer version (a prefix is not a version)", "does not name the inherited version", body="I accept %s and 1.0.5+100050051 (%s)." % ("1.0.5+1000500", s0["A"][:12]))
refused("not naming the accepted staging delivery", "does not name the accepted staging delivery", body="I accept version %s for production." % VERSION)
refused("naming the delivery by only seven characters", "does not name the accepted staging delivery", body="I accept version %s, delivery %s." % (VERSION, "abcdef0"))
refused("a URL that is not a comment of issue #54 or #71", "not a comment of issue #54 or #71", kw={"authorization": "https://example.com/x"})
refused("a URL of issue #171", "not a comment of issue #54 or #71", kw={"authorization": "https://github.com/CadenaBitcoin/signer_app/issues/171#issuecomment-1"})
s1 = build(body="x")
s1["scenario"] = s1["scenario"]
sc = json.load(open(s1["scenario"])); sc["comments"]["5151"]["body"] = "I accept version %s, delivery %s." % (VERSION, s1["A"][:12]); json.dump(sc, open(s1["scenario"], "w"))
t("a decision naming 12 characters of the delivery commit and the exact version is applicable", run(s1).returncode == 0)
s2 = build(); sc = json.load(open(s2["scenario"])); sc["comments"]["5151"]["issue_url"] = "https://api.github.com/repos/%s/issues/71" % REPO; json.dump(sc, open(s2["scenario"], "w"))
t("a decision on issue #71 is applicable when the URL names issue #71 (the established convention)", run(s2, authorization="https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-5151").returncode == 0)

print("== the identity of the accepted staging delivery")
refused("a commit that is not in the checkout", "not in this checkout", accepted="none")
refused("the feature commit (it is not a promotion on the staging history)", "not on the first-parent history of the merged staging side", accepted="F")
refused("the LATER promotion (its staging record is withdrawn, so it was not a delivery)", "the staging record of the accepted delivery says STATUS = 'WITHDRAWN'", accepted="B")
refused("a promoted commit with one parent", "has 1 parent(s)", head="F")
refused("production fast-forwarded to a staging commit", "not on the first-parent history of the merged staging side", side="ff")
refused("a production merge of development, not of staging", "not on the first-parent history of the merged staging side", side="dev")
refused("a staging record that was not AUTHORIZED", "says STATUS = 'WITHDRAWN', expected 'AUTHORIZED'", stg_status="WITHDRAWN")
refused("a staging record for the production application", "BUNDLE-ID = 'com.app.cadenabitcoin'", stg_bundle=PROD_BUNDLE)
refused("a staging record of another version", "says VERSION = '1.0.5+10005004', expected '%s'" % VERSION, stg_version="1.0.5+10005004")
refused("a staging record of another Magic tag", "MAGIC-TAG = 'magic/1.0.5+10005004'", stg_tag="magic/1.0.5+10005004")
refused("no staging record at all", "is not a staging delivery", stg_record=False)

print("== the allocation (nothing is allocated here; the number must be Magic's)")
refused("no allocation tag exists for the version", "does not exist: a number that Magic never allocated is not inherited, and none is allocated here", no_tag=True)
refused("the tag points at another commit than the staging record names", "points at", tag_target="f" * 40)
src = open(tool).read()
code = "\n".join(l for l in src.splitlines() if not l.lstrip().startswith("#"))
t("STATIC: the tool has no allocation, tag creation, release or API write (no allocate, create_tag, publish, POST, git/refs, -X, release create)", not re.search(r"cmd_allocate|create_tag|cmd_publish|\"POST\"|git/refs|\"-X\"|release\", \"create|\"-f\"", code))
t("STATIC: of magic.py the tool uses only reading, the runner-side apply and the tag lookup", sorted(set(re.findall(r"\bmagic\.([A-Za-z_]+)", code)) - {"py"}) == ["RE_REPO", "Refused", "cmd_apply", "gh", "read_pubspec", "tag_target"], sorted(set(re.findall(r"\bmagic\.([A-Za-z_]+)", code))))
t("STATIC: the tool writes no file of the repository (it writes only --out and temporary files)", "write_text" not in code and code.count("open(") == code.count("open(os.path.join(a.out") + code.count("open(pp,") + code.count("open(os.path.join(ld,") + code.count("open(path,") + code.count("open(out_path,"), code.count("open("))

print("== the durable delivery evidence of the staging delivery")
refused("the whole evidence directory is missing", "evidence is missing from the promoted commit", ev_missing=("delivery/delivery-record.txt", "delivery/upload-result.txt", "delivery/v1-identity.txt", "SHA256SUMS.evidence.txt"))
refused("the delivery record is missing", "delivery/delivery-record.txt", ev_missing=("delivery/delivery-record.txt",))
refused("the sums file is missing", "SHA256SUMS.evidence.txt", ev_missing=("SHA256SUMS.evidence.txt",))
s3 = build(); refused("the delivery record names another promotion commit", "promotion_commit is", ev_commit="c" * 40)
refused("the delivery record names another version", "authorized_version is", ev_version="1.0.5+10005004")
refused("the delivery record names another build", "build is '10005004'", ev_build="10005004")
refused("the delivery record names the production application", "bundle_id is 'com.app.cadenabitcoin'", ev_bundle=PROD_BUNDLE)
refused("the IPA was never uploaded", "uploaded is 'no'", ev_uploaded="no")
refused("the validation did not succeed", "validate_exit is '1'", ev_validate="1")
refused("no Apple delivery UUID", "carries no Apple delivery UUID", ev_uuid="")
refused("the upload result disagrees about the IPA", "the upload result disagrees", ur_ipa="ab" * 32)
refused("the signed IPA's identity has another build", "the identity read from the signed IPA", v1_build="10005004")
refused("a committed evidence file does not match its sums", "does not match its SHA-256 sums", ev_tamper="delivery/upload-result.txt")
refused("a repeated key makes the record ambiguous", "repeats a key", ev_dup=True)

print("== identical application content (DP-02, option A, DEC-40)")
refused("lib changed after the accepted delivery", "differs from the accepted staging delivery in 1 file(s)", drift="lib")
refused("a bundled asset changed after the accepted delivery", "differs from the accepted staging delivery in 1 file(s)", drift="assets")
refused("the configuration changed after the accepted delivery", "differs from the accepted staging delivery in 1 file(s)", drift="config")
refused("pubspec.yaml changed (a number recorded in it is a content difference)", "differs from the accepted staging delivery in 1 file(s)", drift="pubspec")
refused("a shorter list of paths than the production gate's", "lack assets", kw={"content-paths": "lib ios flutter_plugin pubspec.yaml pubspec.lock config/build android"})
s4 = build(); r = run(s4)
t("documents, evidence and withdrawn records between the delivery and the promotion are not application content", r.returncode == 0 and sh(["git", "diff", "--name-only", s4["A"], s4["H"]], s4["repo"]).stdout.split() != [])

print("== the version on the runner (floor of pubspec.yaml; the number is applied, never allocated)")
refused("pubspec.yaml at another version name than the inherited one", "is at version 1.0.6", pubver="1.0.6+10006001", drift=None)
refused("pubspec.yaml with a floor above the inherited number", "declares build 10005009, above the inherited build 10005005", pubver="1.0.5+10005009")

print("== attempts, recovery and what was delivered (UNR-09, DEC-45): a version and build number identify an accepted RELEASE, not an attempt")
refused("an earlier AUTHORIZED production promotion of the same version, without the CTO's recovery statement, is an UNRESOLVED outcome", "that attempt's outcome is UNRESOLVED",
        prior="production", recovery_line=False)
refused("the record cites a recovery statement but the comment cannot be read", "the written recovery (comment 5152) cannot be read", prior="production", rec_no_comment=True)
s5 = build(prior="production"); r = run(s5)
t("an earlier AUTHORIZED attempt is REPEATED by a freshly authorized promotion of the same version after the CTO's written NOT-DELIVERED statement, and nothing is allocated",
  r.returncode == 0 and "is repeated by a freshly authorized promotion of the SAME accepted content" in r.stdout and "allocation=none" in open(os.path.join(s5["out"], "inheritance.txt")).read(), r.stdout[-600:])
ev5 = open(os.path.join(s5["out"], "inheritance.txt")).read()
t("the evidence names the recovery statement and the number of earlier attempts", "recovery=" + REC_URL in ev5 and "earlier_attempts=1" in ev5)
s5b = build(attempts=2); r = run(s5b)
t("two earlier attempts are recovered by one statement that names both", r.returncode == 0 and "earlier_attempts=2" in open(os.path.join(s5b["out"], "inheritance.txt")).read(), r.stdout[-500:])
s5c = build(attempts=2); sc5 = json.load(open(s5c["scenario"])); x, y = s5c["attempts"]
sc5["comments"]["5152"]["body"] = CR.join(["RECOVERY: NOT-DELIVERED", "Version %s; earlier attempt: %s" % (VERSION, y[:12]), "RECOVERY-RECONCILIATION: App Store Connect checked 2026-11-30"]); json.dump(sc5, open(s5c["scenario"], "w"))
r = run(s5c)
t("refused: a recovery statement that names only one of two earlier attempts leaves the other unresolved", r.returncode == 1 and "does not name every earlier attempt" in r.stdout and x[:12] in r.stdout, r.stdout[-500:])
refused("the recovery statement says the version WAS delivered", "carries no single line 'RECOVERY: NOT-DELIVERED' (found ['DELIVERED'])", prior="production",
        rec_body=CR.join(["RECOVERY: DELIVERED", "Version %s" % VERSION, "RECOVERY-RECONCILIATION: App Store Connect checked 2026-11-30"]))
s5d = build(prior="production"); sc5 = json.load(open(s5d["scenario"])); sc5["comments"]["5152"]["body"] = CR.join(["RECOVERY: NOT-DELIVERED", "Version %s, attempt %s" % (VERSION, s5d["attempts"][0][:12])]); json.dump(sc5, open(s5d["scenario"], "w"))
r = run(s5d)
t("refused: a recovery statement without a cited reconciliation against App Store Connect", r.returncode == 1 and "carries no single line 'RECOVERY-RECONCILIATION: <reference>'" in r.stdout, r.stdout[-400:])
refused("a recovery statement that does not name the version", "the recovery comment 5152 does not name the version", prior="production", rec_body=CR.join(["RECOVERY: NOT-DELIVERED", "RECOVERY-RECONCILIATION: App Store Connect checked"]))
refused("a recovery statement of another account", "the recovery comment 5152 was written by 'someone', not by the designated decision account", prior="production", rec_login="someone")
refused("an edited recovery statement", "the recovery comment 5152 was edited after it was written", prior="production", rec_updated="2026-11-30T09:45:00Z")
refused("a recovery statement written after the authorization", "was not written before the authorization comment", prior="production", rec_created="2026-11-30T12:00:00Z")
refused("a recovery statement that is the acceptance comment", "the recovery statement is the same comment as the acceptance or the authorization", prior="production", rec_url=ACC_URL)
refused("a recovery statement cited although no earlier attempt exists", "there is nothing to recover", recovery_line=True)
refused("a recovery after a CHANGE of the accepted application content (DEC-40: a correction starts again at development)", "differs from the accepted staging delivery in 1 file(s)", prior="production", drift="lib")
refused("a version that was DELIVERED (committed production delivery evidence says uploaded=yes) is never replaced, whatever the statement says", "was already DELIVERED to the production application",
        prior="production", delivered_evidence="yes")
refused("... and also without any earlier attempt on record", "was already DELIVERED to the production application", delivered_evidence="yes")
s5e = build(prior="production", delivered_evidence="no"); r = run(s5e)
t("a committed record of an earlier attempt that did NOT upload is not a delivery", r.returncode == 0 and "says uploaded=no: not a delivery" in r.stdout, r.stdout[-400:])
refused("a published iOS floor at or above the build number: delivered, whatever else is recorded", "not above the published iOS floor 10005005", prior="production", ios_floor=10005005)
s6 = build(prior="production", prior_status="WITHDRAWN"); r = run(s6)
t("an earlier WITHDRAWN production record of the same version is no attempt: no recovery statement is needed", r.returncode == 0 and "earlier_attempts=0" in open(os.path.join(s6["out"], "inheritance.txt")).read(), r.stdout[-400:])
s6b = build(prior="production", prior_version="1.0.5+10005004"); r = run(s6b)
t("an earlier AUTHORIZED production record of ANOTHER version is no attempt of this one", r.returncode == 0, r.stdout[-400:])
refused("an older production release record of the same version", "the older production record docs/release-records/ios-1.0.5-10005005.md", prior="legacy")
refused("a build number not above the published iOS floor", "not above the published iOS floor 10005005", ios_floor=10005005)
s7 = build(ios_floor=10005004); r = run(s7)
t("a build number above the published iOS floor is accepted and says so", r.returncode == 0 and "above the published iOS floor 10005004" in r.stdout, r.stdout[-400:])
refused("an unreadable ledger", "cannot be read or has an unexpected form", ledger_text="{not json")
t("STATIC: the tool says that store-side upload history is NOT read and stays a manual prerequisite", "not read here" in src and "manual prerequisite" in src)

print("== the CTO's functional acceptance of the staging delivery (UNR-06, DEC-44): a decision of its own, verified for authenticity and applicability, never for adequacy")
refused("a SUCCESSFUL staging delivery with all its evidence but no acceptance cited by the record is no functional acceptance", "a successful staging delivery alone is no functional acceptance", acc_line=False)
refused("the cited acceptance comment cannot be read", "the written acceptance (comment 5150) cannot be read", acc_no_comment=True)
refused("an acceptance written by another account", "the acceptance comment 5150 was written by 'someone', not by the designated decision account", acc_login="someone")
refused("an acceptance by an author who is neither owner, member nor collaborator", "the acceptance comment 5150 was written by 'CadenaWizard' (NONE)", acc_assoc="NONE")
refused("an acceptance edited after it was written", "the acceptance comment 5150 was edited after it was written", acc_updated="2026-11-30T09:30:00Z")
refused("an acceptance on another issue", "the acceptance comment 5150 is not on issue #54", acc_issue="99")
refused("an acceptance that does not name the version and build number", "does not name the version and build number %s of the staging release" % VERSION,
        acc_body=CR.join(["ACCEPTANCE: ACCEPTED", "FUNCTIONAL-TESTING: manual review of the staging build"]))
refused("an acceptance that does not name the accepted staging delivery", "does not name the commit of the accepted staging delivery",
        acc_body=CR.join(["ACCEPTANCE: ACCEPTED", "Version %s." % VERSION, "FUNCTIONAL-TESTING: manual review of the staging build"]))
refused("an acceptance that does not say ACCEPTED", "carries no single line 'ACCEPTANCE: ACCEPTED' (found none)", acc_body="Version %s, delivery %s. FUNCTIONAL-TESTING: reviewed" % (VERSION, "d" * 12))
refused("an acceptance that says it is REJECTED", "(found ['REJECTED'])", acc_body=CR.join(["ACCEPTANCE: REJECTED", "Version %s" % VERSION, "FUNCTIONAL-TESTING: manual review of the staging build"]))
refused("an acceptance with two contradictory marks", "(found ['ACCEPTED', 'REJECTED'])", acc_body=CR.join(["ACCEPTANCE: ACCEPTED", "ACCEPTANCE: REJECTED", "Version %s" % VERSION, "FUNCTIONAL-TESTING: manual review of the staging build"]))
refused("an acceptance that cites no functional testing", "carries no single line 'FUNCTIONAL-TESTING: <reference>'", acc_body=CR.join(["ACCEPTANCE: ACCEPTED", "Version %s" % VERSION]))
refused("an acceptance whose testing reference is empty", "carries no single line 'FUNCTIONAL-TESTING: <reference>'", acc_body=CR.join(["ACCEPTANCE: ACCEPTED", "Version %s" % VERSION, "FUNCTIONAL-TESTING: ok"]))
refused("an acceptance that is the same comment as the authorization", "the acceptance and the authorization are the same comment", acc_url=AUTH)
refused("an acceptance written AFTER the authorization (the acceptance comes first)", "was not written before the authorization comment", acc_created="2026-11-30T10:30:00Z")
s9 = build(); sc9 = json.load(open(s9["scenario"])); a_ = s9["A"]
sc9["comments"]["5150"]["body"] = "ACCEPTANCE: ACCEPTED\nVersion %s, delivery %s.\nFUNCTIONAL-TESTING: https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-1\n" % (VERSION, a_[:20]); json.dump(sc9, open(s9["scenario"], "w"))
t("a valid acceptance is recognized: LF line endings, a longer prefix of the commit and a URL as the testing reference", run(s9).returncode == 0)
t("STATIC: the tool applies no checklist framework and runs no test: it reads only the acceptance markers", not re.search(r"junit|coverage|test_report|pytest|flutter test|subprocess.run\(\[\"flutter", code, re.I))
t("STATIC: no production-side build-number allocation exists in the tool (no tag, no ledger write, no counter)", not re.search(r"git/refs|tag\s+-|\"tag\",\s*\"-|published_versions.*(write|dump)", code))

print("== no new allocation, and no acceptance policy invented")
s8 = build(); r = run(s8)
t("the inherited number is exactly the one of the allocation tag (nothing above it is ever derived)", re.search(r"inherited_build_number=10005005", open(os.path.join(s8["out"], "inheritance.txt")).read()) is not None)
refused("a version that Magic never allocated (an attempt to introduce a number)", "none is allocated here", version="1.0.5+10005099", no_tag=True)
t("STATIC: the tool judges no test outcome (it reads no report, no coverage and no validation result)", not re.search(r"acceptance_record|validation_outcome|test_result", code))

print("== usage")
r = subprocess.run([sys.executable, "-I", tool, "verify", "--repo", "bad repo", "--version", "x", "--accepted-commit", "y", "--head", "z", "--content-paths", CONTENT, "--authorization", AUTH, "--out", os.path.join(tmp, "u")],
                   capture_output=True, text=True, stdin=subprocess.DEVNULL)
t("malformed inputs are refused before anything is read", r.returncode == 1 and "malformed" in r.stdout)
r = subprocess.run([sys.executable, "-I", tool, "verify"], capture_output=True, text=True, stdin=subprocess.DEVNULL)
t("missing arguments are a usage error", r.returncode == 2)

print("== integration with the production gate, and the older mechanisms")
gate = os.path.join(root, "tool", "check_production_authorization.sh")
exp = sh(["bash", gate, "--print-expected", "--tools-root", root]).stdout
want = "tool/production_inheritance.py=" + sh(["git", "hash-object", tool]).stdout.strip()
t("the gate binds the blob of THIS tool, so a change of the tool invalidates an authorization", want in exp, exp[-400:])
for dep in ("staging_inheritance.py", "magic.py", "build_manifest.py"):
    t("the gate also binds %s, which the tool loads" % dep, ("tool/%s=" % dep + sh(["git", "hash-object", os.path.join(root, "tool", dep)]).stdout.strip()) in exp)
# Issue #204: this used to require that the three tools be byte-identical to what the committed (WITHDRAWN) staging record binds ("this package changes none of them").
# That tied the history of one staging delivery to the current implementation, which changes through governed development (DEC-21). What the production inheritance
# relies on is that these three tools are ALSO bound by the staging gate, so that a change of one of them invalidates both authorizations; that is asserted on the
# gate's current expectation, not on an old record.
sg = os.path.join(root, "tool", "check_staging_authorization.sh")
sexp = sh(["bash", sg, "--print-expected", "--tools-root", root]).stdout
t("the staging gate also binds staging_inheritance.py, magic.py and build_manifest.py by their current blobs (a change of one invalidates both authorizations)", all(
    ("tool/%s=%s" % (f, sh(["git", "hash-object", os.path.join(root, "tool", f)]).stdout.strip())) in sexp for f in ("staging_inheritance.py", "magic.py", "build_manifest.py")), sexp[:200])
mode = os.stat(tool).st_mode & 0o111
t("the tool is executable", mode != 0)

print()
print("production_inheritance: %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
