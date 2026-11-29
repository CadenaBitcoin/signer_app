#!/usr/bin/env python3
"""A stand-in for the GitHub CLI, used ONLY by tool/test_magic.sh. It simulates the few `gh` calls of tool/magic.py against a JSON state file
(FAKE_GH_STATE) and logs every invocation (FAKE_GH_LOG). Each call runs under an exclusive file lock, so concurrent callers race the way concurrent
workflow runs do: listing and creating are separate calls, and creating a ref that exists fails (HTTP 422), as it does on GitHub. No network, no token.

state = {"repo": "O/N", "refs": {"refs/tags/magic/1.0.5+10005003": "<sha>"}, "releases": {"<tag>": {...}}, "faults": {...}}
faults: list_fail (list answers HTTP 500) | create_fail (create answers HTTP 500) | inject_before_create [tags] (taken by a "concurrent run" just before this
create) | wrong_target (the created tag points elsewhere) | asset_upload_fail (release create stores a partial draft, then fails) | edit_fail
"""
import fcntl
import hashlib
import json
import os
import sys

STATE = os.environ["FAKE_GH_STATE"]
LOG = os.environ["FAKE_GH_LOG"]


def fail(http, message, code=1):
    sys.stderr.write("gh: %s (HTTP %d)\n" % (message, http))
    sys.exit(code)


def opt(args, flag):
    return args[args.index(flag) + 1] if flag in args else None


def main():
    argv = sys.argv[1:]
    with open(STATE + ".lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        with open(LOG, "a") as f:
            f.write(json.dumps(argv) + "\n")
        with open(STATE) as f:
            st = json.load(f)
        try:
            run(st, argv)
        finally:  # a failing call still leaves its effects (a rejected create may have consumed an injected fault)
            with open(STATE, "w") as f:
                json.dump(st, f)


def run(st, argv):
    faults, repo = st.setdefault("faults", {}), st["repo"]
    refs, releases = st["refs"], st["releases"]
    if argv[:2] == ["api", "--paginate"]:
        if faults.get("list_fail"):
            fail(500, "Server Error")
        if argv[2] != "repos/%s/git/matching-refs/tags/magic/" % repo:
            fail(404, "Not Found")
        for ref in sorted(refs):
            if ref.startswith("refs/tags/magic/"):
                print(ref)
        return
    if argv[:3] == ["api", "-X", "POST"] and argv[3] == "repos/%s/git/refs" % repo:
        ref, sha = opt(argv, "-f").split("=", 1)[1], argv[argv.index("-f", argv.index("-f") + 1) + 1].split("=", 1)[1]
        for t in faults.pop("inject_before_create", []):
            refs["refs/tags/" + t] = "f" * 40
        if faults.get("create_fail"):
            fail(500, "Server Error")
        if ref in refs:
            fail(422, "Reference already exists")
        refs[ref] = ("0" * 40) if faults.get("wrong_target") else sha
        print(json.dumps({"ref": ref}))
        return
    if argv[0] == "api" and argv[1].startswith("repos/%s/git/ref/tags/" % repo):
        ref = "refs/tags/" + argv[1].split("/git/ref/tags/", 1)[1]
        if ref not in refs:
            fail(404, "Not Found")
        print(json.dumps({"ref": ref, "object": {"sha": refs[ref], "type": "commit"}}))
        return
    if argv[:2] == ["release", "view"]:
        r = releases.get(argv[2])
        if r is None:
            sys.stderr.write("release not found\n")
            sys.exit(1)
        print(json.dumps({"isDraft": r["draft"]}))
        return
    if argv[:2] == ["release", "create"]:
        tag = argv[2]
        if "--verify-tag" in argv and ("refs/tags/" + tag) not in refs:
            sys.stderr.write("tag %s does not exist\n" % tag)
            sys.exit(1)
        if tag in releases:
            fail(422, "Release.tag_name already exists")
        valued = {"--repo", "--title", "--notes-file"}
        assets, i = [], 3
        while i < len(argv):
            if argv[i] in valued:
                i += 2
            elif argv[i].startswith("--"):
                i += 1
            else:
                assets.append(argv[i])
                i += 1
        notes = open(opt(argv, "--notes-file")).read()
        listed = [{"name": os.path.basename(p), "sha256": hashlib.sha256(open(p, "rb").read()).hexdigest()} for p in assets]
        releases[tag] = {"draft": "--draft" in argv, "prerelease": "--prerelease" in argv, "title": opt(argv, "--title"), "notes": notes,
                         "assets": listed[:1] if faults.get("asset_upload_fail") else listed}
        if faults.get("asset_upload_fail"):
            fail(502, "Bad Gateway")
        return
    if argv[:2] == ["release", "edit"]:
        r = releases.get(argv[2])
        if r is None or faults.get("edit_fail"):
            fail(500, "Server Error")
        if "--draft=false" in argv:
            r["draft"] = False
        if "--prerelease" in argv:
            r["prerelease"] = True
        return
    if argv[:2] == ["release", "delete"]:
        if argv[2] not in releases:
            fail(404, "Not Found")
        del releases[argv[2]]
        return
    fail(400, "fake gh: unsupported invocation")


if __name__ == "__main__":
    main()
