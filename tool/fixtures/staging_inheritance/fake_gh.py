#!/usr/bin/env python3
"""A stand-in for the GitHub CLI for tool/test_staging_inheritance.sh: answers the few READ calls of tool/staging_inheritance.py from a scenario file
(FAKE_GH_SCENARIO, JSON). It writes nothing to any repository and contacts nothing."""
import json
import os
import shutil
import sys
import fnmatch

sc = json.load(open(os.environ["FAKE_GH_SCENARIO"]))
a = sys.argv[1:]


def fail(msg):
    sys.stderr.write(msg + "\n")
    sys.exit(1)


def opts(flag):
    return [a[i + 1] for i, x in enumerate(a) if x == flag and i + 1 < len(a)]


repo = sc["repo"]
if a[:1] == ["api"] and a[1].startswith("repos/%s/issues/comments/" % repo):
    c = sc.get("comments", {}).get(a[1].rsplit("/", 1)[1], sc.get("comment"))   # a scenario may hold several comments by id; the single "comment" answers any other id
    if c is None:
        fail("HTTP 404: Not Found")
    print(json.dumps(c))
elif a[:1] == ["api"] and a[1].startswith("repos/%s/git/ref/tags/" % repo):
    t = sc.get("tags", {}).get(a[1].split("/git/ref/tags/", 1)[1])
    if t is None:
        fail("HTTP 404: Not Found")
    print(json.dumps({"object": {"sha": t, "type": "commit"}}))
elif a[:2] == ["api", "--paginate"] and a[2] == "repos/%s/releases" % repo:
    if sc.get("releases_list_fails"):
        fail("HTTP 500")
    print("\n".join(sc.get("published_tags", [])))
elif a[:2] == ["release", "view"]:
    r = sc.get("release")
    if r is None or a[2] != r.get("tagName"):
        fail("release not found")
    print(json.dumps(r))
elif a[:2] == ["release", "download"]:
    if sc.get("download_fails"):
        fail("HTTP 502")
    d = opts("--dir")[0]
    for name in os.listdir(sc["assets_dir"]):
        if any(fnmatch.fnmatch(name, p) for p in opts("--pattern")):
            shutil.copyfile(os.path.join(sc["assets_dir"], name), os.path.join(d, name))
else:
    fail("fake gh: unexpected call: %s" % a)
