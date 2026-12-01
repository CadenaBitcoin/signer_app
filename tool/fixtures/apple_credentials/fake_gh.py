#!/usr/bin/env python3
"""A stand-in for the GitHub CLI, used ONLY by tool/test_apple_credentials.sh. It simulates the few `gh` calls tool/apple_credentials.py makes,
against a JSON state file (FAKE_GH_STATE), and records every invocation in FAKE_GH_LOG: the argument vector, the length and the SHA-256 of the
standard input. It never stores or prints a value that arrives on standard input. No network, no credential, no real GitHub state.

Faults the tests inject through state["faults"]:
  set: {"nth": N, "mode": reject|lost|accepted_error|accepted_502|ok_hidden, "hidden_polls": K}   the N-th `secret set` misbehaves; for the accepted_* modes the
       secret IS stored although the client sees a failure (ok_hidden: it succeeds); it is invisible in listings for K environment listings (a late-appearing secret)
  set_delay: SECONDS         every `secret set` waits first          set_forbidden: true      every `secret set` answers HTTP 403
  delete_fail: [NAME|"*"]    `secret delete` answers HTTP 500        forbidden: [SUBSTR]      a read of a path containing SUBSTR answers HTTP 403
  empty: [SUBSTR]            answers {}                               truncate: [SUBSTR]       a secret list claims more entries than it returns
  delete_delay: SECONDS      every `secret delete` waits first        echo_stdin: true         every failure also prints the standard input it received
  pr_forbidden: true         `pr view` answers HTTP 403               user_forbidden: true     GET user answers HTTP 403
  drift: {"after_pr_views": N, "path": [...], "value": V}             after the N-th `pr view`, the state changes at path (a PR or branch that moves)
"""
import datetime
import hashlib
import json
import os
import re
import sys
import time

STATE = os.environ["FAKE_GH_STATE"]
LOG = os.environ["FAKE_GH_LOG"]


def load():
    with open(STATE) as f:
        return json.load(f)


def save(st):
    tmp = STATE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(st, f)
    os.replace(tmp, STATE)


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


ECHO = b""  # fault echo_stdin: a hostile or buggy client that prints what it was given, on every failure


def fail(http, message, code=1):
    sys.stdout.write(json.dumps({"message": message, "status": str(http)}) + ECHO.decode("utf-8", "replace"))
    sys.stderr.write("gh: %s (HTTP %d) %s\n" % (message, http, ECHO.decode("utf-8", "replace")))
    sys.exit(code)


def option(args, flag):
    return args[args.index(flag) + 1] if flag in args else None


def main():
    argv = sys.argv[1:]
    stdin = b""
    if argv[:2] in (["secret", "set"],):
        stdin = sys.stdin.buffer.read()
    with open(LOG, "a") as f:
        f.write(json.dumps({"argv": argv, "stdin_len": len(stdin), "stdin_sha256": hashlib.sha256(stdin).hexdigest() if stdin else None,
                            "debug_env": sorted(k for k in ("GH_DEBUG", "DEBUG", "GH_REPO") if k in os.environ)}) + "\n")
    st = load()
    faults = st.setdefault("faults", {})
    global ECHO
    ECHO = stdin if faults.get("echo_stdin") else b""
    repo = st["repo"]

    if argv[:1] == ["api"]:
        path = [a for a in argv[1:] if not a.startswith("-") and not a.startswith("Accept")][-1]
        return api(st, faults, repo, path)
    if argv[:2] == ["pr", "view"]:
        return pr_view(st, faults, repo, argv)
    if argv[:2] == ["secret", "set"]:
        return secret_set(st, faults, repo, argv, stdin)
    if argv[:2] == ["secret", "delete"]:
        return secret_delete(st, faults, repo, argv)
    fail(400, "fake gh: unsupported invocation")


def api(st, faults, repo, path):
    bare, _, query = path.partition("?")
    q = dict(p.split("=", 1) for p in query.split("&") if "=" in p)
    if any(s in path for s in faults.get("forbidden", [])):
        fail(403, "Forbidden")
    if any(s in path for s in faults.get("empty", [])):
        print("{}")
        return
    if bare == "user":
        if faults.get("user_forbidden"):
            fail(403, "Forbidden")
        print(json.dumps({"login": st["login"]}))
        return
    m = re.match(r"^repos/([^/]+/[^/]+)/(.*)$", bare)
    if not m or m.group(1) != repo:
        fail(404, "Not Found")
    rest = m.group(2)
    collection = None
    em = re.match(r"^environments/([^/]+)(/.*)?$", rest)
    if em:
        env = st["envs"].get(em.group(1))
        if env is None or not env.get("exists", True):
            fail(404, "Not Found")
        sub = em.group(2) or ""
        if sub == "":
            rules = [{"type": "required_reviewers", "reviewers": [{"type": "User"}] * env["reviewers"]}, {"type": "branch_policy"}] if env["reviewers"] else [{"type": "branch_policy"}]
            print(json.dumps({"name": em.group(1), "protection_rules": rules, "can_admins_bypass": env["admin_bypass"],
                              "deployment_branch_policy": {"custom_branch_policies": env["custom"], "protected_branches": env["protected"]}}))
            return
        if sub == "/deployment-branch-policies":
            print(json.dumps({"total_count": len(env["branches"]), "branch_policies": [{"name": b, "type": "branch"} for b in env["branches"]]}))
            return
        if sub == "/secrets":
            collection = env["items"]
            polls = True
    elif rest == "actions/secrets":
        collection, polls = st["repo_actions"], False
    elif rest == "dependabot/secrets":
        collection, polls = st["repo_dependabot"], False
    elif rest == "actions/organization-secrets":
        collection, polls = st["org_actions"], False
    if collection is not None:
        visible = {n: v for n, v in collection.items() if v.get("hidden_polls", 0) <= 0}
        if polls:
            for v in collection.values():
                if v.get("hidden_polls", 0) > 0:
                    v["hidden_polls"] -= 1
            save(st)
        names = sorted(visible)
        per, page = int(q.get("per_page", 30)), int(q.get("page", 1))
        chunk = names[(page - 1) * per: page * per]
        total = len(names) + (2 if any(s in path for s in faults.get("truncate", [])) else 0)
        print(json.dumps({"total_count": total, "secrets": [{"name": n, "created_at": visible[n]["updated_at"], "updated_at": visible[n]["updated_at"]} for n in chunk]}))
        return
    gm = re.match(r"^git/ref/heads/(.+)$", rest)
    if gm:
        sha = st["refs"].get(gm.group(1))
        if sha is None:
            fail(404, "Not Found")
        print(json.dumps({"ref": "refs/heads/" + gm.group(1), "object": {"sha": sha, "type": "commit"}}))
        return
    tm = re.match(r"^git/ref/tags/(.+)$", rest)
    if tm:
        sha = st.get("tags", {}).get(tm.group(1))
        if sha is None:
            fail(404, "Not Found")
        print(json.dumps({"ref": "refs/tags/" + tm.group(1), "object": {"sha": sha, "type": "commit"}}))
        return
    cm = re.match(r"^issues/comments/([0-9]+)$", rest)
    if cm:
        c = st["comments"].get(cm.group(1))
        if c is None:
            fail(404, "Not Found")
        print(json.dumps(c))
        return
    # a single run, its jobs and a job log (the readiness check of a production promotion reads them to recognize the intentionally refused staging delivery)
    rm = re.match(r"^actions/runs/([0-9]+)$", rest)
    if rm:
        obj = st.get("run_objs", {}).get(rm.group(1))
        if obj is None:
            fail(404, "Not Found")
        print(json.dumps(obj))
        return
    jm = re.match(r"^actions/runs/([0-9]+)/jobs$", rest)
    if jm:
        jl = st.get("run_jobs", {}).get(jm.group(1))
        if jl is None:
            fail(404, "Not Found")
        print(json.dumps({"total_count": len(jl), "jobs": jl}))
        return
    lm = re.match(r"^actions/jobs/([0-9]+)/logs$", rest)
    if lm:
        text = st.get("job_logs", {}).get(lm.group(1))
        if text is None:
            fail(404, "Not Found")
        sys.stdout.write(text)
        return
    if rest.startswith("actions/runs"):
        status = q.get("status")
        runs = [r for r in st["runs"] if r["status"] == status] if status else [r for r in st["runs"] if r.get("head_sha") == q.get("head_sha")]
        print(json.dumps({"total_count": len(runs), "workflow_runs": runs}))
        return
    fail(404, "Not Found")


def pr_view(st, faults, repo, argv):
    if option(argv, "--repo") != repo:
        fail(404, "Could not resolve to a Repository")
    if faults.get("pr_forbidden"):
        fail(403, "Forbidden")
    pr = st["prs"].get(argv[2])
    if pr is None:
        fail(404, "Not Found")
    wanted = option(argv, "--json").split(",")
    print(json.dumps({k: pr.get(k) for k in wanted}))
    st["pr_views"] = st.get("pr_views", 0) + 1
    d = faults.get("drift")
    if d and st["pr_views"] == d["after_pr_views"]:
        node = st
        for k in d["path"][:-1]:
            node = node[k]
        node[d["path"][-1]] = d["value"]
    save(st)


def secret_set(st, faults, repo, argv, stdin):
    name, envname, r = argv[2], option(argv, "--env"), option(argv, "--repo")
    if faults.get("set_delay"):
        time.sleep(faults["set_delay"])
    if r != repo or envname not in st["envs"] or not st["envs"][envname].get("exists", True):
        fail(404, "Not Found")
    if faults.get("set_forbidden"):
        fail(403, "Forbidden")
    st["set_calls"] = st.get("set_calls", 0) + 1
    f = faults.get("set") or {}
    mode = f.get("mode") if f.get("nth") == st["set_calls"] else None
    if mode in ("reject", "lost"):
        save(st)
        if mode == "reject":
            fail(422, "Validation Failed")
        sys.stderr.write("error: connection reset by peer " + ECHO.decode("utf-8", "replace") + "\n")
        sys.exit(1)
    st["envs"][envname]["items"][name] = {"updated_at": now(), "sha": hashlib.sha256(stdin).hexdigest(),
                                            "hidden_polls": f.get("hidden_polls", 0) if mode else 0}
    save(st)
    if mode == "accepted_error":
        sys.stderr.write("error: connection reset by peer " + ECHO.decode("utf-8", "replace") + "\n")
        sys.exit(1)
    if mode == "accepted_502":
        fail(502, "Bad Gateway")
    print("Set Actions secret %s for %s" % (name, envname))


def secret_delete(st, faults, repo, argv):
    name, envname, r = argv[2], option(argv, "--env"), option(argv, "--repo")
    if r != repo or envname not in st["envs"]:
        fail(404, "Not Found")
    if faults.get("delete_delay"):
        time.sleep(faults["delete_delay"])
    bad = faults.get("delete_fail", [])
    if "*" in bad or name in bad:
        fail(500, "Server Error")
    if name not in st["envs"][envname]["items"]:
        fail(404, "Not Found")
    del st["envs"][envname]["items"][name]
    save(st)
    print("Deleted secret %s from %s" % (name, envname))


if __name__ == "__main__":
    main()
