#!/usr/bin/env python3
"""Magic: build-number allocation and release publication of the manual staging APK (DEC-32, DEC-35, DEC-38; docs/60-operations/magic-runbook.adoc).

    tool/magic.py allocate --repo OWNER/NAME --sha COMMIT [--pubspec pubspec.yaml]
    tool/magic.py apply    --build N [--pubspec pubspec.yaml]
    tool/magic.py publish  --repo OWNER/NAME --tag magic/X.Y.Z+N --sha COMMIT --apk F --manifest F --evidence F [--run-url URL]

The version is declared once, in pubspec.yaml (X.Y.Z+BUILD), and every existing verifier reads it from there. Development accepts changes only through
reviewed pull requests and has no bypass actor, so a workflow can never advance the number in pubspec.yaml. Magic therefore keeps the allocation in the
repository as a git tag, `magic/X.Y.Z+N`, which points at the exact source commit:

  allocate  Takes the next free revision of X.Y.Z (DEC-30: N = X*10^7 + Y*10^5 + Z*10^3 + revision, revision 1..999) and CREATES the tag. Creating a ref that
            exists is refused by GitHub, so two concurrent runs can never hold the same number: the loser takes the next one. The number is consumed from
            this moment on, whatever happens to the build. A tag without a release is an allocated number whose build did not deliver.
  apply     Rewrites only the build number of the `version:` line in the RUNNER's working tree, so that the unchanged build and verification tools build
            and check exactly the allocated version. Nothing is committed or pushed; the commit stays the reviewed development commit.
  publish   Re-checks the finished APK against its build manifest and the tag, then creates the GitHub Release for the tag as a draft, uploads every asset, and
            only then publishes it (a pre-release, named as staging software). A failed run never touches an earlier release.

Floor of the numbering: the pubspec.yaml build number of the commit being built (the latest number a reviewed change declared) and every existing
`magic/*` tag. Standard library, `gh` and `git` only; the token is read from GH_TOKEN by `gh`.
"""
import sys
import os

if not sys.flags.isolated:
    os.execv(sys.executable, [sys.executable, "-I", os.path.abspath(__file__)] + sys.argv[1:])
sys.dont_write_bytecode = True

import argparse  # noqa: E402
import hashlib  # noqa: E402
import json  # noqa: E402
import re  # noqa: E402
import shutil  # noqa: E402
import subprocess  # noqa: E402
import tempfile  # noqa: E402

TAG_PREFIX = "magic/"
STAGING_APP_ID = "com.cadenabitcoin.mobile.signer.staging"
MAX_ATTEMPTS = 10
MAX_MAJOR = 9  # DEC-30 numbers up to 9.99.99 are eight digits; wider ranges are FQ-03 and not demonstrated: refuse rather than guess
RE_SHA = re.compile(r"^[0-9a-f]{40}$")
RE_REPO = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
RE_VERSION_LINE = re.compile(r"^version:[ \t]*(\d+)\.(\d+)\.(\d+)\+(\d+)[ \t]*(#.*)?$")
RE_TAG = re.compile(r"^" + re.escape(TAG_PREFIX) + r"(\d+)\.(\d+)\.(\d+)\+(\d+)$")


class Refused(Exception):
    pass


def die(message, code=10):
    sys.stderr.write("magic: %s\n" % message)
    sys.exit(code)


# ---------------------------------------------------------------------------------------------------------------------------------------------
# The numbering (DEC-30)
# ---------------------------------------------------------------------------------------------------------------------------------------------
def base_of(x, y, z):
    if not (1 <= x <= MAX_MAJOR and 0 <= y <= 99 and 0 <= z <= 99):
        raise Refused("version %d.%d.%d is outside the numbering that is established (major 1 to %d, minor and patch 0 to 99; wider ranges are FQ-03)" % (x, y, z, MAX_MAJOR))
    return x * 10**7 + y * 10**5 + z * 10**3


def read_pubspec(path):
    """(lines, index of the version line, (x, y, z), build). Exactly one top-level `version:` line of the form X.Y.Z+BUILD."""
    with open(path, encoding="utf-8", newline="") as f:
        lines = f.read().split("\n")
    idx = [i for i, l in enumerate(lines) if l.startswith("version:")]
    if len(idx) != 1:
        raise Refused("pubspec.yaml must have exactly one top-level version: line (found %d)" % len(idx))
    m = RE_VERSION_LINE.match(lines[idx[0]].rstrip("\r"))
    if not m:
        raise Refused("the version line of pubspec.yaml is not X.Y.Z+BUILD")
    return lines, idx[0], tuple(int(m.group(i)) for i in (1, 2, 3)), int(m.group(4))


def next_build(xyz, pubspec_build, consumed):
    """The next free build number of this version: one above the highest number that is declared or consumed in the version's band."""
    base = base_of(*xyz)
    top = base + 999
    if pubspec_build > top:
        raise Refused("the pubspec.yaml build number %d is above the band of its own version (%d to %d)" % (pubspec_build, base + 1, top))
    known = [b for b in consumed if base < b <= top]
    if base < pubspec_build:
        known.append(pubspec_build)
    n = max(known + [base]) + 1
    if n > top:
        raise Refused("all 999 revisions of %d.%d.%d are consumed: a reviewed change must raise the version" % xyz)
    return n


def consumed_from_refs(refs):
    out = []
    for ref in refs:
        m = RE_TAG.match(ref[len("refs/tags/"):]) if ref.startswith("refs/tags/") else None
        if m:
            out.append(int(m.group(4)))
    return out


# ---------------------------------------------------------------------------------------------------------------------------------------------
# GitHub, through the GitHub CLI
# ---------------------------------------------------------------------------------------------------------------------------------------------
def gh(args):
    env = {k: v for k, v in os.environ.items() if k not in ("GH_DEBUG", "DEBUG", "GH_REPO")}
    env.update({"GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "GH_NO_UPDATE_NOTIFIER": "1"})
    p = subprocess.run(["gh"] + args, capture_output=True, stdin=subprocess.DEVNULL, env=env)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def list_refs(repo):
    rc, out, err = gh(["api", "--paginate", "repos/%s/git/matching-refs/tags/%s" % (repo, TAG_PREFIX), "--jq", ".[].ref"])
    if rc != 0:
        raise Refused("the existing allocations cannot be listed (%s): nothing is allocated" % ((err.strip().splitlines() or ["no answer"])[-1]))
    return [l.strip() for l in out.splitlines() if l.strip()]


def create_tag(repo, tag, sha):
    """True when this call created the tag; False when it already existed (somebody else holds the number)."""
    rc, out, err = gh(["api", "-X", "POST", "repos/%s/git/refs" % repo, "-f", "ref=refs/tags/%s" % tag, "-f", "sha=%s" % sha])
    if rc == 0:
        return True
    if "already exists" in err or "already exists" in out:
        return False
    raise Refused("the tag %s could not be created: %s" % (tag, (err.strip().splitlines() or ["no answer"])[-1]))


def tag_target(repo, tag):
    rc, out, _err = gh(["api", "repos/%s/git/ref/tags/%s" % (repo, tag)])
    if rc != 0:
        return None
    try:
        obj = json.loads(out)["object"]
        return obj["sha"] if obj.get("type") == "commit" else None
    except (ValueError, KeyError, TypeError):
        return None


def emit(**kv):
    lines = ["%s=%s" % (k, v) for k, v in kv.items()]
    print("\n".join(lines))
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")


# ---------------------------------------------------------------------------------------------------------------------------------------------
# allocate
# ---------------------------------------------------------------------------------------------------------------------------------------------
def cmd_allocate(a):
    if not RE_REPO.match(a.repo) or not RE_SHA.match(a.sha):
        raise Refused("--repo must be OWNER/NAME and --sha a full lower-case commit ID")
    _lines, _i, xyz, pub_build = read_pubspec(a.pubspec)
    name = "%d.%d.%d" % xyz
    for attempt in range(1, MAX_ATTEMPTS + 1):
        n = next_build(xyz, pub_build, consumed_from_refs(list_refs(a.repo)))
        tag = "%s%s+%d" % (TAG_PREFIX, name, n)
        if create_tag(a.repo, tag, a.sha):
            if tag_target(a.repo, tag) != a.sha:
                raise Refused("the tag %s does not point at %s after it was created: the allocation cannot be trusted" % (tag, a.sha))
            print("allocated %s for %s (attempt %d)" % (tag, a.sha, attempt))
            emit(version=name, build=n, tag=tag, source=a.sha)
            return 0
        print("build %d was taken by a concurrent run; taking the next one (attempt %d)" % (n, attempt))
    raise Refused("no free build number after %d attempts" % MAX_ATTEMPTS)


# ---------------------------------------------------------------------------------------------------------------------------------------------
# apply
# ---------------------------------------------------------------------------------------------------------------------------------------------
def cmd_apply(a):
    lines, i, xyz, old = read_pubspec(a.pubspec)
    base = base_of(*xyz)
    if not (base < a.build <= base + 999):
        raise Refused("build %d is not a revision of %d.%d.%d" % (a.build, *xyz))
    new = re.sub(r"\+\d+", "+%d" % a.build, lines[i], count=1)
    lines[i] = new
    tmp = a.pubspec + ".magic.tmp"
    with open(tmp, "w", encoding="utf-8", newline="") as f:
        f.write("\n".join(lines))
    os.replace(tmp, a.pubspec)
    print("pubspec.yaml of this runner: %d.%d.%d+%d -> %d.%d.%d+%d (the commit is unchanged)" % (*xyz, old, *xyz, a.build))
    return 0


# ---------------------------------------------------------------------------------------------------------------------------------------------
# publish
# ---------------------------------------------------------------------------------------------------------------------------------------------
def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def check_manifest(m, tag, sha, apk):
    m_ = RE_TAG.match(tag)
    if not m_:
        raise Refused("%r is not a Magic tag" % tag)
    name, build = "%s.%s.%s" % m_.group(1, 2, 3), int(m_.group(4))
    problems = []

    def want(label, got, expected):
        if got != expected:
            problems.append("%s is %r, expected %r" % (label, got, expected))

    want("manifest schema family", str(m.get("schema", "")).split("/")[0], "cadena-build-manifest")
    want("platform", m.get("platform"), "android")
    want("kind", m.get("kind"), "apk")
    want("environment", m.get("environment"), "staging")
    want("application ID", (m.get("application") or {}).get("id"), STAGING_APP_ID)
    want("source commit", (m.get("source") or {}).get("commit"), sha)
    v = m.get("version") or {}
    want("version name", v.get("name"), name)
    want("platform build number", v.get("platform_build_number"), build)
    want("pubspec version of the build", v.get("pubspec"), "%s+%d" % (name, build))
    want("artifact SHA-256", (m.get("artifact") or {}).get("sha256"), sha256_of(apk))
    want("signing status", (m.get("signing") or {}).get("status"), "debug")
    return problems, name, build


def notes_of(m, tag, name, build, sha, apk_sha, run_url):
    s = m.get("signing") or {}
    return "\n".join([
        "**STAGING build for testing. NOT production software. Not a store release.**",
        "",
        "| | |",
        "|---|---|",
        "| Application | `%s` (staging application, installs beside the production one) |" % STAGING_APP_ID,
        "| Version | %s |" % name,
        "| Build number | %d |" % build,
        "| Source commit | `%s` |" % sha,
        "| Allocation | tag `%s` |" % tag,
        "| APK SHA-256 | `%s` |" % apk_sha,
        "| Signing | %s |" % s.get("status", "unknown"),
        "| Signer certificate SHA-256 | `%s` |" % (s.get("signer_cert_sha256") or "not recorded"),
        "| Build run | %s |" % (run_url or "not recorded"),
        "",
        "**Installing over an earlier build.** This APK is signed with the temporary debug key of the build runner, a different key for every build. Android installs a new build over an "
        "old one only if both carry the same signer certificate. Compare the certificate SHA-256 above with the earlier release: if it differs, uninstall the earlier build first, which "
        "also erases its local data (use only disposable test wallets).",
        "",
        "Attached: the APK, its build manifest (`cadena-build-manifest/1`), the build evidence and `SHA256SUMS.txt`. The manifest field `distribution.binary_retained` describes the "
        "compile-validation schema; this release is the persistent copy of the binary.",
        "",
    ])


def cmd_publish(a):
    for p in (a.apk, a.manifest, a.evidence):
        if not os.path.isfile(p):
            raise Refused("%s does not exist" % p)
    if not RE_REPO.match(a.repo) or not RE_SHA.match(a.sha):
        raise Refused("--repo must be OWNER/NAME and --sha a full lower-case commit ID")
    with open(a.manifest, encoding="utf-8") as f:
        m = json.load(f)
    problems, name, build = check_manifest(m, a.tag, a.sha, a.apk)
    if problems:
        raise Refused("the finished build does not match its allocation, nothing is published:\n  " + "\n  ".join(problems))
    if tag_target(a.repo, a.tag) != a.sha:
        raise Refused("the tag %s does not exist or does not point at %s: nothing is published" % (a.tag, a.sha))
    rc, out, _err = gh(["release", "view", a.tag, "--repo", a.repo, "--json", "isDraft"])
    if rc == 0:
        try:
            draft = json.loads(out).get("isDraft")
        except ValueError:
            draft = None
        if draft is not True:
            raise Refused("a published release for %s already exists: it is never replaced" % a.tag)
        rc, _o, err = gh(["release", "delete", a.tag, "--repo", a.repo, "--yes"])  # an unpublished draft of an earlier failed attempt; the tag stays
        if rc != 0:
            raise Refused("the unpublished draft of an earlier attempt could not be removed: %s" % err.strip())
    stem = "cadena-signer-staging-%s-%d" % (name, build)
    work = tempfile.mkdtemp(prefix="magic-release.")
    try:
        assets = {"apk": os.path.join(work, stem + ".apk"), "manifest": os.path.join(work, stem + ".manifest.json"), "evidence": os.path.join(work, stem + ".evidence.txt")}
        shutil.copyfile(a.apk, assets["apk"])
        shutil.copyfile(a.manifest, assets["manifest"])
        shutil.copyfile(a.evidence, assets["evidence"])
        sums = os.path.join(work, "SHA256SUMS.txt")
        with open(sums, "w", encoding="utf-8") as f:
            for p in assets.values():
                f.write("%s  %s\n" % (sha256_of(p), os.path.basename(p)))
        notes = os.path.join(work, "notes.md")
        with open(notes, "w", encoding="utf-8") as f:
            f.write(notes_of(m, a.tag, name, build, a.sha, sha256_of(a.apk), a.run_url))
        title = "STAGING APK %s (build %d) - Magic - NOT PRODUCTION" % (name, build)
        files = list(assets.values()) + [sums]
        rc, _o, err = gh(["release", "create", a.tag, "--repo", a.repo, "--verify-tag", "--draft", "--prerelease", "--title", title, "--notes-file", notes] + files)
        if rc != 0:
            raise Refused("the release draft could not be completed (an unpublished draft may remain; a repeated run replaces it): %s" % (err.strip().splitlines() or ["no answer"])[-1])
        rc, _o, err = gh(["release", "edit", a.tag, "--repo", a.repo, "--draft=false", "--prerelease"])
        if rc != 0:
            raise Refused("the release could not be published (it remains an unpublished draft): %s" % (err.strip().splitlines() or ["no answer"])[-1])
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print("published pre-release %s: %s (build %d, commit %s)" % (a.tag, title, build, a.sha))
    return 0


# ---------------------------------------------------------------------------------------------------------------------------------------------
def main(argv=None):
    p = argparse.ArgumentParser(prog="tool/magic.py", allow_abbrev=False)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("allocate")
    s.add_argument("--repo", required=True)
    s.add_argument("--sha", required=True)
    s.add_argument("--pubspec", default="pubspec.yaml")
    s = sub.add_parser("apply")
    s.add_argument("--build", type=int, required=True)
    s.add_argument("--pubspec", default="pubspec.yaml")
    s = sub.add_parser("publish")
    for k in ("repo", "tag", "sha", "apk", "manifest", "evidence"):
        s.add_argument("--" + k, required=True)
    s.add_argument("--run-url", default="")
    a = p.parse_args(argv)
    try:
        return {"allocate": cmd_allocate, "apply": cmd_apply, "publish": cmd_publish}[a.cmd](a)
    except Refused as e:
        die(str(e))
    except (OSError, ValueError) as e:
        die("%s: %s" % (type(e).__name__, e))


if __name__ == "__main__":
    sys.exit(main())
