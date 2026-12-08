#!/usr/bin/env python3
"""Writes the provenance manifest of a native-library build (.github/workflows/native-libs.yml).

    python3 -I tool/native_libs_manifest.py --platform android|ios --out MANIFEST.json \
        --repo-root DIR [--toolchain KEY=VALUE ...] [--exports-file FILE] \
        --file PATH[=STRIPPED_PATH] [--file ...]

For every --file it records the path (relative to the directory of --out), size and SHA-256. With
=STRIPPED_PATH it also records the SHA-256 of that stripped copy: for Android this is the form the
app ships (the Android Gradle plugin strips native libraries; config/release/native_libs.json pins
that form). It also records the source (commit, ref, workflow run, taken from the GitHub Actions
environment when present; on a pull request the head commit, see SOURCE_SHA in the workflow), the library version (flutter_plugin/Cargo.toml), the SHA-256 of
flutter_plugin/Cargo.lock, the pinned Rust toolchain (flutter_plugin/rust-toolchain.toml), the
given --toolchain values and the exported C functions (--exports-file, one name per line).

Standard library only. Read-only except for --out. It is evidence of what the build reported, not
an authenticated statement: the artifact's integrity rests on the workflow run that produced it.
"""
import argparse
import hashlib
import json
import os
import re
import sys

SCHEMA = "native-libs/1"


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def first_match(path, pattern):
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = re.match(pattern, line)
            if m:
                return m.group(1)
    return None


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--platform", required=True, choices=["android", "ios"])
    ap.add_argument("--out", required=True)
    ap.add_argument("--repo-root", required=True)
    ap.add_argument("--toolchain", action="append", default=[], metavar="KEY=VALUE")
    ap.add_argument("--exports-file")
    ap.add_argument("--file", action="append", required=True, metavar="PATH[=STRIPPED_PATH]")
    a = ap.parse_args(argv)

    crate = os.path.join(a.repo_root, "flutter_plugin")
    out_dir = os.path.dirname(os.path.abspath(a.out))

    toolchain = {}
    for kv in a.toolchain:
        key, sep, value = kv.partition("=")
        if not sep or not key:
            ap.error("--toolchain needs KEY=VALUE, got %r" % kv)
        toolchain[key] = value

    files = []
    for spec in a.file:
        path, _, stripped = spec.partition("=")
        entry = {
            "path": os.path.relpath(os.path.abspath(path), out_dir),
            "size": os.path.getsize(path),
            "sha256": sha256(path),
        }
        if stripped:
            entry["stripped_sha256"] = sha256(stripped)
        files.append(entry)

    exports = None
    if a.exports_file:
        with open(a.exports_file, encoding="utf-8") as f:
            exports = sorted({line.strip() for line in f if line.strip()})

    env = os.environ.get
    run_url = None
    if env("GITHUB_SERVER_URL") and env("GITHUB_REPOSITORY") and env("GITHUB_RUN_ID"):
        run_url = "%s/%s/actions/runs/%s" % (env("GITHUB_SERVER_URL"), env("GITHUB_REPOSITORY"), env("GITHUB_RUN_ID"))

    manifest = {
        "schema": SCHEMA,
        "platform": a.platform,
        "library": "dlcplazacryptlib",
        "library_version": first_match(os.path.join(crate, "Cargo.toml"), r'^version\s*=\s*"([^"]+)"'),
        "source": {
            "repository": env("GITHUB_REPOSITORY"),
            # The commit built (the workflow's SOURCE_SHA: a pull request's head commit); the event's own
            # commit (for a pull request, GitHub's temporary merge commit) is kept for reference.
            "commit": env("SOURCE_SHA") or env("GITHUB_SHA"),
            "event": env("GITHUB_EVENT_NAME"),
            "event_sha": env("GITHUB_SHA"),
            "ref": env("GITHUB_REF"),
            "workflow_run": run_url,
            "run_attempt": env("GITHUB_RUN_ATTEMPT"),
        },
        "inputs": {
            "cargo_lock_sha256": sha256(os.path.join(crate, "Cargo.lock")),
            "rust_toolchain": first_match(os.path.join(crate, "rust-toolchain.toml"), r'^channel\s*=\s*"([^"]+)"'),
        },
        "toolchain": toolchain,
        "files": files,
        "exports": exports,
    }
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2, sort_keys=False)
        f.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
