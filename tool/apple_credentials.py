#!/usr/bin/env python3
"""Local operator tool for the three temporary Apple delivery credentials (WP-A1, CRD-05; docs/release-process/ch08-operator-credential-tool.adoc).

    tool/apple_credentials.py status
    tool/apple_credentials.py check-promotion --env staging|production --pr N
    tool/apple_credentials.py provision --env staging|production --repo OWNER/NAME --pr N --source SHA --target SHA --p8-file FILE [--dry-run]
    tool/apple_credentials.py verify    --env staging|production --expect present [--pr N --source SHA --target SHA]
    tool/apple_credentials.py verify    --expect absent
    tool/apple_credentials.py cleanup   --env staging|production --repo OWNER/NAME [--dry-run]

It supports steps 1 to 3, 7 and 8 of the sole credential-management sequence (DEC-28). It is NOT a release authority: it never merges, never
approves a signing job, never cancels a workflow run, never decides whether a failed delivery may be retried, and never creates or rotates an
Apple credential. It runs locally, by a person, on a trusted computer, and never as a GitHub Actions job. It keeps no state of its own: the
GitHub secret metadata (name, updated_at) is the only record of the exposure period, and any authorized operator can finish the work from any machine.
Production (DEC-42, UNR-02): the same sequence for the signing environment ios-hosted-signing and a promotion of `staging` into `production`; custody and the provisioning
authority stay with the CTO account alone (OPERATOR_LOGINS), the credentials are temporary, and their removal and verified absence are mandatory. Delegation to other
members is envisioned and NOT implemented: adding an operator is a reviewed change of OPERATOR_LOGINS.

What it touches, and nothing else: the secrets APPLE_API_KEY_P8, APPLE_API_KEY_ID and APPLE_API_ISSUER_ID of ONE of the two signing environments
(ios-hosted-signing-stg, ios-hosted-signing) of ONE repository. Values travel only on the standard input of `gh secret set`; they are never put in
an argument, an environment variable, a file, an output line or a log. The Python standard library, `gh` and `git` are the only dependencies.

Exit status: 0 success; 2 invalid usage; 10 readiness failed; 11 unexpected credential state (or the exposure limit is exceeded); 12 insufficient
permission, wrong account, or an inspection that could not be completed; 13 wrong repository or environment; 14 provisioning incomplete;
15 cleanup incomplete; 70 internal error (credentials MAY remain: run `status`, then `cleanup`).
"""
import sys
import os

if not sys.flags.isolated:  # never import code from the current directory or the environment while credentials are handled
    os.execv(sys.executable, [sys.executable, "-I", os.path.abspath(__file__)] + sys.argv[1:])
sys.dont_write_bytecode = True

import argparse  # noqa: E402
import concurrent.futures  # noqa: E402
import datetime  # noqa: E402
import json  # noqa: E402
import re  # noqa: E402
import shutil  # noqa: E402
import signal  # noqa: E402
import stat  # noqa: E402
import subprocess  # noqa: E402
import tempfile  # noqa: E402
import time  # noqa: E402

# ---------------------------------------------------------------------------------------------------------------------------------------------
# What this tool may touch. Every one of these is a constant on purpose: there is no option that widens it.
# ---------------------------------------------------------------------------------------------------------------------------------------------
CANONICAL_REPO = "CadenaBitcoin/signer_app"
NAMES = ("APPLE_API_KEY_P8", "APPLE_API_KEY_ID", "APPLE_API_ISSUER_ID")
ENVS = {"staging": "ios-hosted-signing-stg", "production": "ios-hosted-signing"}
# The authenticated GitHub account that may provision and remove (CTO decision, WP-A1). The decision record names this login.
OPERATOR_LOGINS = ("CadenaWizard",)
# The author association of the decision comment depends on the token that reads it (MEMBER for a user's token, COLLABORATOR for the workflow's GITHUB_TOKEN): the
# same coarse filter as tool/staging_inheritance.py; the exact account name above is the identity that decides.
DECISION_ASSOCIATIONS = ("OWNER", "MEMBER", "COLLABORATOR")
EXPOSURE_LIMIT = datetime.timedelta(hours=4)  # operator deadline, not an automatic expiry (nothing here runs in the background)
GH_WRITE_TIMEOUT = 60
GH_READ_TIMEOUT = 60
SETTLE_SECONDS = 3  # after an ambiguous upload, GitHub may list the secret late: look again before calling it absent
DELETE_ATTEMPTS = 3

STAGING_WORKFLOW_FILE = ".github/workflows/ios-staging-delivery.yml"
PRODUCTION_WORKFLOW_FILE = ".github/workflows/ios-production-delivery.yml"
STAGING_BUNDLE_ID = "com.app.cadenabitcoin.staging"
STAGING_BASE = "staging"
STAGING_SOURCE_BRANCH = "development"
STAGING_RECORD = "config/release/authorization/staging.record"
STAGING_GATE = "tool/check_staging_authorization.sh"
PRODUCTION_BUNDLE_ID = "com.app.cadenabitcoin"
PRODUCTION_APP_APPLE_ID = "6753348211"
PRODUCTION_BASE = "production"
PRODUCTION_SOURCE_BRANCH = "staging"
PRODUCTION_RECORD = "config/release/authorization/production.record"
PRODUCTION_GATE = "tool/check_production_authorization.sh"
# Declared here only until WP-A2 provides the infrastructure declaration (INF-01): the one deployment branch each signing environment accepts. CTO decision DP-06
# (DEC-43): the production signing environment permits ONLY `production`, the staging one ONLY `staging`. The GitHub setting of ios-hosted-signing still says `development`
# until the CTO changes it (an administrative action this tool never takes): until then `status` reports the difference and production readiness is refused.
ENV_BRANCH = {"staging": "staging", "production": "production"}
# What differs between the two promotions; everything else (the pull request checks, the environment protection, the in-flight runs, the credential handling) is shared.
PROFILES = {
    "staging": {
        "base": STAGING_BASE, "source": STAGING_SOURCE_BRANCH, "record": STAGING_RECORD, "gate": STAGING_GATE, "workflow": STAGING_WORKFLOW_FILE, "prefix": "G2S-STAGING-", "bundle": STAGING_BUNDLE_ID,
        "keys": ("STATUS", "OPERATION", "BUNDLE-ID", "VERSION", "MAGIC-TAG", "MAGIC-COMMIT", "MAGIC-APK-SHA256", "WORKFLOW-BLOB", "GATE-BLOB", "TOOL-BLOBS", "TEAM-ID", "APP-APPLE-ID",
                 "CERT-SHA256", "DLC-WALLET-SHA256", "AUTHORIZATION", "DECISION-S1", "DECISION-S2", "DECISION-S3", "DECISION-S4"),
        "required": ("TEAM-ID", "APP-APPLE-ID", "CERT-SHA256", "DLC-WALLET-SHA256", "AUTHORIZATION", "DECISION-S1", "DECISION-S2", "DECISION-S3", "DECISION-S4"),
        "identical": ("tool/check_staging_authorization.sh", "tool/check_signing_authorization.sh"),
    },
    "production": {
        "base": PRODUCTION_BASE, "source": PRODUCTION_SOURCE_BRANCH, "record": PRODUCTION_RECORD, "gate": PRODUCTION_GATE, "workflow": PRODUCTION_WORKFLOW_FILE, "prefix": "G2S-PRODUCTION-",
        "bundle": PRODUCTION_BUNDLE_ID,
        # ACCEPTANCE (UNR-06, DEC-44) is required; RECOVERY (UNR-09, DEC-45) is optional and read only when the record carries the line.
        "keys": ("STATUS", "OPERATION", "BUNDLE-ID", "VERSION", "ACCEPTED-STAGING-COMMIT", "WORKFLOW-BLOB", "GATE-BLOB", "TOOL-BLOBS", "TEAM-ID", "APP-APPLE-ID", "CERT-SHA256",
                 "DLC-WALLET-SHA256", "AUTHORIZATION", "ACCEPTANCE", "RECOVERY"),
        "required": ("ACCEPTED-STAGING-COMMIT", "TEAM-ID", "APP-APPLE-ID", "CERT-SHA256", "DLC-WALLET-SHA256", "AUTHORIZATION", "ACCEPTANCE"),
        # What runs here, and must be byte-identical to the candidate's: the gate, the record parser, and the tools of the inheritance check that readiness runs (see inheritance_facts).
        "identical": ("tool/check_production_authorization.sh", "tool/check_signing_authorization.sh", "tool/production_inheritance.py", "tool/staging_inheritance.py", "tool/magic.py",
                      "tool/build_manifest.py"),
    },
}
# The retired manual hosted-signing workflow stays listed: a run of it may still be in flight, and it still exists on `staging` until a promotion removes it.
SIGNING_WORKFLOWS = (".github/workflows/ios-staging-delivery.yml", ".github/workflows/ios-production-delivery.yml", ".github/workflows/ios-hosted-signing.yml")

EX_OK, EX_USAGE, EX_READINESS, EX_STATE, EX_PERMISSION, EX_TARGET, EX_PROVISION, EX_CLEANUP, EX_INTERNAL = 0, 2, 10, 11, 12, 13, 14, 15, 70

RE_SHA = re.compile(r"^[0-9a-f]{40}$")
RE_KEY_ID = re.compile(r"^[A-Z0-9]{10}$")  # the shapes the signing workflow itself enforces
RE_ISSUER = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
RE_AUTH_URL = re.compile(r"^https://github\.com/CadenaBitcoin/signer_app/issues/(54|71)#issuecomment-([0-9]+)$")
RE_P8_BODY = re.compile(r"^[A-Za-z0-9+/=]+$")

MANUAL_PREREQUISITES = {
    "staging": (
        "The written authorization comment shown above was written by the CTO and names exactly this version and build.",
        "App Store Connect: the staging application exists, this version and build number are not consumed (FQ-06), and the tester-group or "
        "distribution prerequisites hold. (These need the Apple key, so they cannot be checked while it is absent.)",
        "The Maintainer who will merge, and the environment reviewer who will approve, are present and know the 4-hour exposure limit.",
    ),
    "production": (
        "The written authorization comment shown above was written by the CTO and names exactly this version, build and accepted staging delivery; the acceptance comment the "
        "record cites is the CTO's OWN, separate and earlier acceptance of that staging delivery and cites the functional testing performed or reviewed (UNR-06, DEC-44). "
        "This tool checks that it is authentic and applies to this delivery, never that the testing was adequate.",
        "App Store Connect: the PRODUCTION application exists and this version and build number have NOT been delivered to it (PRD-09, FQ-06); for every earlier attempt of this "
        "version the outcome is reconciled against App Store Connect and recorded in the CTO's written recovery statement (UNR-09, DEC-45). A run that failed is not proof "
        "that nothing was uploaded. (These need the Apple key, so they cannot be checked while it is absent.)",
        "The Maintainer who will merge, and the environment reviewer who will approve, are present and know the 4-hour exposure limit; the credentials are the CTO's to provision "
        "and to remove (DEC-42), and the removal and the verification of absence follow the run whatever its result.",
        "The deployment branch of ios-hosted-signing is `production` (DP-06, DEC-43): a GitHub setting that only the CTO changes. This tool observes it and refuses readiness while it differs.",
    ),
}


class Fatal(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


# ---------------------------------------------------------------------------------------------------------------------------------------------
# Output. Nothing that comes from `gh` is ever echoed; only classified facts are printed. Known credential fragments are scrubbed on top.
# ---------------------------------------------------------------------------------------------------------------------------------------------
_SCRUB = set()


def register_redaction(value):
    """Remember a credential (and its lines) so that no printed text can ever contain it."""
    for part in [value] + value.splitlines():
        part = part.strip()
        if len(part) >= 4:
            _SCRUB.add(part)


def scrub(text):
    """Blank out every occurrence of a registered value. By position, not by str.replace: the value itself is only searched for, never copied into the result."""
    for part in sorted(_SCRUB, key=len, reverse=True):
        size, i = len(part), text.find(part)
        while i != -1:
            text = text[:i] + "[REDACTED]" + text[i + size:]
            i = text.find(part, i + len("[REDACTED]"))
    return text


def say(text=""):
    try:
        sys.stdout.write(scrub(text) + "\n")
        sys.stdout.flush()
    except (OSError, ValueError):  # a closed terminal must not stop a cleanup
        pass


def now():
    return datetime.datetime.now(datetime.timezone.utc)


def stamp(dt=None):
    return (dt or now()).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_time(value):
    try:
        return datetime.datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None


def fmt_delta(delta):
    total = max(int(delta.total_seconds()), 0)
    return "%dh%02dm" % (total // 3600, (total % 3600) // 60)


# ---------------------------------------------------------------------------------------------------------------------------------------------
# The GitHub CLI. `gh api` for reads (so that pagination and totals are checked here), `gh secret set|delete` for writes (gh seals the value).
# ---------------------------------------------------------------------------------------------------------------------------------------------
class GhResult:
    def __init__(self, rc=None, out=b"", err=b"", timed_out=False, missing=False):
        self.rc, self.out, self.err, self.timed_out, self.missing = rc, out, err, timed_out, missing
        m = re.search(rb"HTTP (\d{3})", err or b"")
        self.http = int(m.group(1)) if m else None

    @property
    def ok(self):
        return self.rc == 0 and not self.timed_out


def gh_env():
    env = {k: v for k, v in os.environ.items() if k not in ("GH_DEBUG", "DEBUG", "ACTIONS_STEP_DEBUG", "ACTIONS_RUNNER_DEBUG", "GH_REPO", "GH_FORCE_TTY", "GODEBUG")}
    env.update({"GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "GH_HOST": "github.com", "GH_PAGER": "cat"})
    return env


def gh(args, stdin_bytes=None, timeout=GH_READ_TIMEOUT):
    try:
        p = subprocess.run(["gh"] + args, input=stdin_bytes, stdin=None if stdin_bytes is not None else subprocess.DEVNULL, capture_output=True,
                           timeout=timeout, env=gh_env(), start_new_session=True)  # own session: a terminal ^C must not tear a request in half
    except FileNotFoundError:
        return GhResult(missing=True)
    except subprocess.TimeoutExpired:
        return GhResult(timed_out=True)
    except OSError:
        return GhResult(missing=True)
    return GhResult(p.returncode, p.stdout, p.stderr)


class Api:
    def __init__(self, kind, data=None, http=None):
        self.kind, self.data, self.http = kind, data, http  # kind: ok | forbidden | notfound | error

    @property
    def ok(self):
        return self.kind == "ok"

    def reason(self):
        return "HTTP %d" % self.http if self.http else "no usable response"


def api(path):
    r = gh(["api", "-H", "Accept: application/vnd.github+json", path])
    if r.missing:
        raise Fatal(EX_PERMISSION, "The GitHub CLI `gh` is not installed or not executable. Nothing was changed.")
    if r.ok:
        try:
            return Api("ok", json.loads(r.out.decode("utf-8")), r.http)
        except (ValueError, UnicodeDecodeError):
            return Api("error", None, None)
    kind = {401: "forbidden", 403: "forbidden", 404: "notfound"}.get(r.http, "error")
    return Api(kind, None, r.http)


def list_scope_names(path):
    """Names and update times of one scope. Anything that is not a complete, well-formed, fully counted answer is NOT an answer."""
    records, page, total = {}, 1, None
    while page <= 20:
        r = api("%s?per_page=100&page=%d" % (path, page))
        if not r.ok:
            return r.kind, None, r.reason()
        d = r.data
        if not (isinstance(d, dict) and isinstance(d.get("total_count"), int) and isinstance(d.get("secrets"), list)):
            return "error", None, "malformed answer"
        total = d["total_count"]
        for s in d["secrets"]:
            if not (isinstance(s, dict) and isinstance(s.get("name"), str)):
                return "error", None, "malformed answer"
            records[s["name"].upper()] = s.get("updated_at")
        if len(records) >= total or not d["secrets"]:
            break
        page += 1
    if total is None or len(records) != total:
        return "error", None, "incomplete answer (%d of %s)" % (len(records), total)
    return "ok", records, ""


# ---------------------------------------------------------------------------------------------------------------------------------------------
# Inspection of every scope in which the three names must be absent (or, for one environment, present).
# ---------------------------------------------------------------------------------------------------------------------------------------------
class Scope:
    def __init__(self, key, label, status, records, reason):
        self.key, self.label, self.status, self.reason = key, label, status, reason
        self.designated = {n: t for n, t in (records or {}).items() if n in NAMES}
        self.total = len(records) if records is not None else None

    @property
    def inspected(self):
        return self.status == "ok"


def scope_paths(repo):
    out = [("env:" + k, "environment %s (%s)" % (e, k), "repos/%s/environments/%s/secrets" % (repo, e)) for k, e in ENVS.items()]
    out += [("repo-actions", "repository Actions secrets", "repos/%s/actions/secrets" % repo),
            ("repo-dependabot", "repository Dependabot secrets", "repos/%s/dependabot/secrets" % repo),
            ("org-actions", "organization Actions secrets visible to the repository", "repos/%s/actions/organization-secrets" % repo)]
    return out


class Inspection:
    def __init__(self, scopes):
        self.scopes = scopes

    def scope(self, key):
        return next(s for s in self.scopes if s.key == key)

    @property
    def uninspected(self):
        return [s for s in self.scopes if not s.inspected]

    def present(self):
        return [(s, n) for s in self.scopes for n in NAMES if n in s.designated]

    def present_outside(self, envkey):
        return [(s, n) for s, n in self.present() if s.key != "env:" + envkey]

    def exposure_start(self):
        times = [parse_time(t) for s in self.scopes for t in s.designated.values()]
        times = [t for t in times if t is not None]
        return min(times) if times else None


def inspect_all(repo):
    scopes = []
    for key, label, path in scope_paths(repo):
        status, recs, reason = list_scope_names(path)
        scopes.append(Scope(key, label, status, recs, reason))
    return Inspection(scopes)


def print_inspection(ins, with_age=True):
    for s in ins.scopes:
        if not s.inspected:
            say("  NOT INSPECTED  %s: %s (%s). This is NOT absence." % (s.label, s.status, s.reason))
        elif s.designated:
            parts = []
            for n in NAMES:
                if n in s.designated:
                    age = parse_time(s.designated[n])
                    parts.append("%s (set %s)" % (n, stamp(age) if age and with_age else "unknown time"))
            say("  PRESENT        %s: %s" % (s.label, ", ".join(parts)))
        else:
            say("  absent         %s: none of the three names (%d other secret(s), not touched)" % (s.label, s.total))
    say("  Organization Dependabot secrets are outside this verification by CTO decision (WP-A1).")


def exposure_line(ins, envkey=None):
    start = ins.exposure_start()
    if start is None:
        return None, False
    elapsed = now() - start
    over = elapsed > EXPOSURE_LIMIT
    line = "EXPOSURE: began %s; elapsed %s of the %s operator limit%s" % (
        stamp(start), fmt_delta(elapsed), fmt_delta(EXPOSURE_LIMIT), " -- LIMIT EXCEEDED: run `cleanup` now" if over else "")
    return line, over


# ---------------------------------------------------------------------------------------------------------------------------------------------
# Identity, environment protection, workflow activity
# ---------------------------------------------------------------------------------------------------------------------------------------------
def login_of():
    r = api("user")
    if r.ok and isinstance(r.data, dict) and isinstance(r.data.get("login"), str):
        return r.data["login"]
    return None


def operator_allowed(login):
    return login is not None and login.lower() in [l.lower() for l in OPERATOR_LOGINS]


def env_protection(repo, envkey):
    """(facts, problems, unverified): the observed protection of one signing environment against what the delivery depends on."""
    env = ENVS[envkey]
    facts, problems, unverified = [], [], []
    r = api("repos/%s/environments/%s" % (repo, env))
    if not r.ok:
        unverified.append("environment %s: cannot be read (%s)" % (env, r.reason()))
        return facts, problems, unverified
    d = r.data if isinstance(r.data, dict) else {}
    rules = [x for x in (d.get("protection_rules") or []) if isinstance(x, dict) and x.get("type") == "required_reviewers"]
    n = sum(len(x.get("reviewers") or []) for x in rules)
    (facts if n >= 1 else problems).append("environment %s: %d required reviewer(s)" % (env, n))
    bypass = d.get("can_admins_bypass")
    if bypass is False:
        facts.append("environment %s: administrators cannot bypass" % env)
    elif bypass is True:
        problems.append("environment %s: administrators can bypass the protection" % env)
    else:
        unverified.append("environment %s: administrator bypass setting not reported" % env)
    dbp = d.get("deployment_branch_policy")
    if isinstance(dbp, dict) and dbp.get("custom_branch_policies") is True and dbp.get("protected_branches") is False:
        pol = api("repos/%s/environments/%s/deployment-branch-policies" % (repo, env))
        if pol.ok and isinstance(pol.data, dict) and isinstance(pol.data.get("branch_policies"), list):
            names = sorted(str(p.get("name")) for p in pol.data["branch_policies"] if isinstance(p, dict) and p.get("type", "branch") == "branch")
            want = [ENV_BRANCH[envkey]]
            (facts if names == want else problems).append("environment %s: deployment branches %s (expected exactly %s)" % (env, names, want))
        else:
            unverified.append("environment %s: deployment branch policies cannot be read (%s)" % (env, pol.reason()))
    else:
        problems.append("environment %s: deployment is not restricted to a custom branch list" % env)
    return facts, problems, unverified


def inflight_runs(repo):
    """(runs, error). Runs of the two signing workflows that are queued, waiting or running."""
    runs = []
    for st in ("queued", "waiting", "in_progress", "requested", "pending"):
        r = api("repos/%s/actions/runs?status=%s&per_page=100" % (repo, st))
        if not (r.ok and isinstance(r.data, dict) and isinstance(r.data.get("workflow_runs"), list) and isinstance(r.data.get("total_count"), int)):
            return None, "cannot list %s runs (%s)" % (st, r.reason() if not r.ok else "malformed answer")
        if r.data["total_count"] != len(r.data["workflow_runs"]):
            return None, "run list for status %s is not complete" % st
        for run in r.data["workflow_runs"]:
            if isinstance(run, dict) and str(run.get("path", "")).split("@")[0] in SIGNING_WORKFLOWS:
                runs.append((run.get("id"), st, str(run.get("path", "")).split("@")[0].rsplit("/", 1)[-1], run.get("html_url")))
    return runs, None


# ---------------------------------------------------------------------------------------------------------------------------------------------
# Promotion readiness (read-only). It reuses the existing gate through its two read-only interfaces; it is NOT the authorization gate.
# ---------------------------------------------------------------------------------------------------------------------------------------------
class Report:
    def __init__(self):
        self.lines = []  # (kind, text); kind: ok FAIL STATE UNVERIFIED PERM MANUAL INFO
        self.source = self.target = None

    def ok(self, t): self.lines.append(("ok", t))
    def fail(self, t): self.lines.append(("FAIL", t))
    def state(self, t): self.lines.append(("STATE", t))  # a designated credential is present where it must not be
    def unverified(self, t, perm=False): self.lines.append(("PERM" if perm else "UNVERIFIED", t))
    def info(self, t): self.lines.append(("INFO", t))

    @property
    def ready(self):
        return not any(k in ("FAIL", "STATE", "UNVERIFIED", "PERM") for k, _ in self.lines)

    def exit_code(self):
        kinds = {k for k, _ in self.lines}
        if "STATE" in kinds:
            return EX_STATE
        if "FAIL" in kinds or "UNVERIFIED" in kinds:
            return EX_READINESS
        if "PERM" in kinds:
            return EX_PERMISSION
        return EX_OK

    def print(self):
        for k, t in self.lines:
            label = {"ok": "AUTO ok        ", "FAIL": "AUTO FAIL      ", "STATE": "AUTO FAIL      ", "UNVERIFIED": "UNVERIFIED     ", "PERM": "UNVERIFIED     ", "INFO": "info           "}[k]
            say("  " + label + t)


def run_checks_ok(check):
    return check.get("status") == "COMPLETED" and check.get("conclusion") in ("SUCCESS", "NEUTRAL", "SKIPPED")


# The ONE failed check that a promotion into production can legitimately carry (CTO decision, 2026-11-30). The head of such a pull request is the tip of `staging`, and the push
# that created that tip started the staging delivery, which a WITHDRAWN staging record refuses at its authorization gate: a red check that is permanent (re-running it would
# only refuse again) and that is exactly what the activation (DEC-46) means to show. It must not make every production promotion unready, and nothing else may be excused.
STAGING_REFUSAL_JOB = "Authorization gate (reads the staging record and the source of this push; no secret)"   # the `authorize` job of ios-staging-delivery.yml
STAGING_REFUSAL_LINE = "NOT AUTHORIZED: G2S-STAGING-STATUS is 'WITHDRAWN', expected 'AUTHORIZED'"            # what the staging gate says for that reason, and in that line


def api_text(path):
    """A plain-text answer (a job log), or None."""
    r = gh(["api", path])
    return r.out.decode("utf-8", "replace") if r.ok else None


def staging_refusal_exempt(repo, check, head):
    """(True, why) when CHECK is the intentionally refused staging delivery gate of the very commit at the head of a production promotion; (False, reason) otherwise.
    Every condition must hold, and each one is read, never assumed: the check is that exact job of the staging delivery workflow, concluded FAILURE; the run is a push to
    `staging` at exactly the head commit of the pull request; no other job of the run did anything (all are skipped); the job's own log says the refusal was the WITHDRAWN
    staging record; and the staging record at the head commit says WITHDRAWN. Anything unreadable is not an exemption."""
    if check.get("__typename", "CheckRun") != "CheckRun" or check.get("name") != STAGING_REFUSAL_JOB:
        return False, "not the staging delivery's authorization job"
    if check.get("status") != "COMPLETED" or check.get("conclusion") != "FAILURE":
        return False, "the job did not conclude with FAILURE"
    if not (isinstance(head, str) and RE_SHA.match(head)):
        return False, "the head commit is not a full commit ID"
    m = re.match(r"^https://github\.com/%s/actions/runs/([0-9]+)/job/([0-9]+)$" % re.escape(repo), str(check.get("detailsUrl") or ""))
    if not m:
        return False, "the check does not point at a job of a run of this repository"
    run_id, job_id = m.group(1), m.group(2)
    rec = git_local("show", "%s:%s" % (head, STAGING_RECORD))
    status = re.findall(r"^G2S-STAGING-STATUS: ([^\r\n]*)$", rec.stdout.decode("utf-8", "replace"), re.M) if rec.returncode == 0 else None
    if status is None:
        return False, "the staging record at the head commit cannot be read in this checkout (run `git fetch origin`)"
    if status != ["WITHDRAWN"]:
        return False, "the staging record at the head commit does not say WITHDRAWN (it says %s)" % (", ".join(status) if status else "nothing")
    run = api("repos/%s/actions/runs/%s" % (repo, run_id))
    d = run.data if run.ok and isinstance(run.data, dict) else None
    if d is None:
        return False, "the run %s cannot be read (%s)" % (run_id, run.reason())
    if str(d.get("id")) != run_id or d.get("head_sha") != head:
        return False, "the run %s is not a run of the head commit of this pull request" % run_id
    if d.get("event") != "push" or d.get("head_branch") != STAGING_BASE or str(d.get("path") or "").split("@")[0] != STAGING_WORKFLOW_FILE:
        return False, "the run %s is not a push to %s of %s" % (run_id, STAGING_BASE, STAGING_WORKFLOW_FILE)
    if d.get("status") != "completed" or d.get("conclusion") != "failure":
        return False, "the run %s did not conclude with failure" % run_id
    jobs = api("repos/%s/actions/runs/%s/jobs?per_page=100" % (repo, run_id))
    jl = jobs.data.get("jobs") if jobs.ok and isinstance(jobs.data, dict) else None
    if not isinstance(jl, list) or not jl:
        return False, "the jobs of the run %s cannot be read (%s)" % (run_id, jobs.reason())
    mine = [j for j in jl if str(j.get("id")) == job_id]
    if len(mine) != 1 or mine[0].get("name") != STAGING_REFUSAL_JOB or mine[0].get("conclusion") != "failure" or str(mine[0].get("run_id")) != run_id:
        return False, "the job %s is not the failed authorization job of the run %s" % (job_id, run_id)
    others = [j for j in jl if str(j.get("id")) != job_id]
    if any(j.get("conclusion") != "skipped" for j in others):
        return False, "another job of the run %s did not stay skipped (%s)" % (run_id, ", ".join(str(j.get("name")) for j in others if j.get("conclusion") != "skipped"))
    log = api_text("repos/%s/actions/jobs/%s/logs" % (repo, job_id))
    if log is None:
        return False, "the log of the job %s cannot be read" % job_id
    if STAGING_REFUSAL_LINE not in log:
        return False, "the log of the job %s does not show the refusal for the WITHDRAWN staging record" % job_id
    return True, "run %s (push to %s at %s) was refused by the staging gate because the staging record is WITHDRAWN; the %d other job(s) of the run stayed skipped" % (run_id, STAGING_BASE, head[:12], len(others))


# Which code runs, and which commit is only data.
#   EXECUTED: the gate and its record parser of THIS checkout (the one this tool runs from, which the operator already trusts by running the tool).
#   DATA: everything at the candidate commit (the pull request head): the record, pubspec.yaml and the identities (git blob IDs) of the bound files.
#         They are read with git plumbing only (rev-parse, cat-file, show); no file of the candidate is ever executed or written to disk except the record text.
# Before anything is executed, the gate and the parser of this checkout must be BYTE-IDENTICAL to those at the candidate commit. If they differ the tool refuses:
# it never falls back to running the candidate's copy.
TOOL_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STAGING_WORKFLOW = STAGING_WORKFLOW_FILE
PARSER_GATE = "tool/check_signing_authorization.sh"


def git_local(*args):
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.environ.get("HOME", "/"), "LC_ALL": "C", "GIT_OPTIONAL_LOCKS": "0"}
    return subprocess.run(["git", "-C", TOOL_ROOT] + list(args), capture_output=True, stdin=subprocess.DEVNULL, env=env)


def blob_at(source, path):
    """Git blob ID of PATH at the candidate commit (data only)."""
    r = git_local("rev-parse", "--verify", "--quiet", "%s:%s" % (source, path))
    out = r.stdout.decode("ascii", "replace").strip()
    return out if r.returncode == 0 and RE_SHA.match(out) else None


def local_blob(path):
    r = git_local("hash-object", "--no-filters", "--", os.path.join(TOOL_ROOT, path))
    out = r.stdout.decode("ascii", "replace").strip()
    return out if r.returncode == 0 and RE_SHA.match(out) else None


def gate_facts(rep, source, repo, envkey="staging"):
    """Reuse the gate of the environment (tool/check_staging_authorization.sh or tool/check_production_authorization.sh: --print-expected, --print-field) of THIS checkout on the
    record and identities of the candidate commit."""
    prof = PROFILES[envkey]
    gate_path, record_path, workflow_path, prefix, bundle_id = prof["gate"], prof["record"], prof["workflow"], prof["prefix"], prof["bundle"]
    if git_local("cat-file", "-e", source + "^{commit}").returncode != 0:
        rep.unverified("the source commit %s is not in the checkout this tool runs from (%s): run `git fetch origin` there and repeat" % (source, TOOL_ROOT))
        return
    for path in prof["identical"]:
        cand, mine = blob_at(source, path), local_blob(path)
        if cand is None or mine is None or cand != mine:
            rep.fail("%s of this checkout is not byte-identical to the one at the candidate commit: the tool will NOT execute the candidate's code. "
                     "Update this checkout (git switch development && git pull --ff-only) and repeat" % path)
            return
    rep.ok("the gate and its record parser that run here are those of this checkout, byte-identical to the ones at the candidate commit; no candidate file is executed")
    gate = os.path.join(TOOL_ROOT, gate_path)
    rec_blob = blob_at(source, record_path)
    rec = git_local("cat-file", "blob", rec_blob) if rec_blob else None
    if rec is None or rec.returncode != 0:
        rep.fail("%s does not exist at %s" % (record_path, source))
        return
    pub_raw = git_local("show", "%s:pubspec.yaml" % source)
    pub = ""
    for line in pub_raw.stdout.decode("utf-8", "replace").splitlines():
        if line.startswith("version:"):
            pub = line.split(":", 1)[1].strip()
            break
    fd, record = tempfile.mkstemp(prefix="apple-credentials-record.")  # 0600; holds the record text only (an authorization record, no secret)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(rec.stdout)
        env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null", "LC_ALL": "C"}

        def bash(*args):
            try:
                return subprocess.run(["bash", gate] + list(args), capture_output=True, stdin=subprocess.DEVNULL, cwd=TOOL_ROOT, env=env, timeout=120)
            except (OSError, subprocess.TimeoutExpired):
                return None

        def field_of(key):
            r = bash("--print-field", prefix + key, "--record", record, "--tools-root", TOOL_ROOT)
            return r.stdout.decode("utf-8", "replace").strip() if r is not None and r.returncode == 0 else None

        keys = prof["keys"]
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:  # independent read-only calls of the gate: run side by side
            exp_future = pool.submit(bash, "--print-expected", "--tools-root", TOOL_ROOT)
            fields = {k: pool.submit(field_of, k) for k in keys}
            exp = exp_future.result()
            values = {k: f.result() for k, f in fields.items()}
    finally:
        try:
            os.unlink(record)
        except OSError:
            pass
    if exp is None or exp.returncode != 0:
        rep.unverified("the gate's --print-expected could not be run")
        return
    expected = {}
    for line in exp.stdout.decode("utf-8", "replace").splitlines():
        k, _, v = line.partition(": ")
        expected[k] = v
    # What the record must name, computed from the CANDIDATE's git objects: the gate (this checkout's, identical to the candidate's) says WHICH files are bound.
    if expected.get(prefix + "WORKFLOW-BLOB") != local_blob(workflow_path):
        rep.unverified("this tool's idea of the bound workflow file (%s) no longer matches the gate's: the tool needs a reviewed update" % workflow_path)
        return
    paths = [kv.split("=", 1)[0] for kv in expected.get(prefix + "TOOL-BLOBS", "").split(",") if "=" in kv]
    tool_blobs = [(pth, blob_at(source, pth)) for pth in paths]
    want = {"WORKFLOW-BLOB": blob_at(source, workflow_path), "GATE-BLOB": blob_at(source, gate_path),
            "TOOL-BLOBS": ",".join("%s=%s" % (pth, b) for pth, b in tool_blobs) if paths and all(b for _p, b in tool_blobs) else None}

    status = values["STATUS"]
    if status == "AUTHORIZED":
        rep.ok("authorization record at the source commit says AUTHORIZED")
    else:
        rep.fail("authorization record at the source commit says %r: provisioning is refused unless it is AUTHORIZED" % status)
    op = values["OPERATION"]
    (rep.ok if op == "sign-verify-and-upload" else rep.fail)("record operation is %r (expected 'sign-verify-and-upload')" % op)
    bundle = values["BUNDLE-ID"]
    (rep.ok if bundle == bundle_id else rep.fail)("record bundle ID is %r (expected %s)" % (bundle, bundle_id))
    version = values["VERSION"]
    # The version is INHERITED (from one named Magic build for staging, from one accepted staging delivery for production): pubspec.yaml keeps only the floor of the sequence (the same X.Y.Z, a build number not above the
    # inherited one). The same relation the gate enforces after the merge (tool/check_staging_authorization.sh); equality would refuse every inherited build.
    mv, mp = RE_VERSION.match(version or ""), RE_VERSION.match(pub or "")
    if not mv:
        rep.fail("record version %r is not X.Y.Z+N" % version)
    elif not mp:
        rep.fail("pubspec.yaml at the source commit has no valid version (%r)" % pub)
    elif mv.group(1) != mp.group(1):
        rep.fail("record version %s is of another version name than pubspec.yaml (%s) at the source commit: a Magic build of another version is not inherited" % (version, pub))
    elif int(mp.group(2)) > int(mv.group(2)):
        rep.fail("pubspec.yaml (%s) declares a build number above the inherited %s: the numbers of a version are never lowered" % (pub, version))
    else:
        rep.ok("record version %s is INHERITED from the %s named in the record; pubspec.yaml at the source commit (%s) is its floor (same version name, build number not above)" % (
            version, "Magic build" if envkey == "staging" else "accepted staging delivery", pub))
    if envkey == "staging":
        magic_facts(rep, source, repo, values, version, mv is not None)
    else:
        app = values["APP-APPLE-ID"]
        (rep.ok if app == PRODUCTION_APP_APPLE_ID else rep.fail)("record Apple application is %r (expected the production application %s; the staging application can never be named)" % (app, PRODUCTION_APP_APPLE_ID))
        inheritance_facts(rep, source, repo, values, version, mv is not None)
    for key in ("WORKFLOW-BLOB", "GATE-BLOB", "TOOL-BLOBS"):
        got = values[key]
        if got and want[key] and got == want[key]:
            rep.ok("bound implementation identity %s matches the files at the source commit" % key)
        else:
            rep.fail("bound implementation identity %s does NOT match the files at the source commit: the authorization was given for a different implementation" % key)
    missing = [k for k in prof["required"] if not values[k]]
    (rep.fail if missing else rep.ok)("record lines %s" % (("missing or unreadable: " + ", ".join(missing)) if missing else (
        "TEAM-ID, APP-APPLE-ID, CERT-SHA256, DLC-WALLET-SHA256, AUTHORIZATION, DECISION-S1..S4 are each present exactly once" if envkey == "staging" else
        "ACCEPTED-STAGING-COMMIT, TEAM-ID, APP-APPLE-ID, CERT-SHA256, DLC-WALLET-SHA256, AUTHORIZATION, ACCEPTANCE are each present exactly once")))
    if envkey == "production" and re.search(rb"^G2S-PRODUCTION-RECOVERY:", rec.stdout, re.M):
        (rep.ok if values["RECOVERY"] else rep.fail)("record line RECOVERY is %s" % ("present exactly once" if values["RECOVERY"] else "present but not exactly once, or hidden: the strict parser refuses it"))
    m = RE_AUTH_URL.match(values["AUTHORIZATION"] or "")
    if not m:
        rep.fail("the record's authorization comment link is not a comment on Issue #54 or #71")
    else:
        c = api("repos/%s/issues/comments/%s" % (repo, m.group(2)))
        if c.ok and isinstance(c.data, dict) and isinstance(c.data.get("user"), dict):
            rep.ok("authorization comment %s exists (author %s, created %s); WHO wrote it is for the operator (manual item 1)" % (m.group(2), c.data["user"].get("login"), c.data.get("created_at")))
        else:
            rep.unverified("authorization comment %s cannot be read (%s)" % (m.group(2), c.reason()), perm=c.kind == "forbidden")


RE_VERSION = re.compile(r"^([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]{1,12})$")
RE_AUTH_STATUS = re.compile(r"^G2S-STAGING-STATUS: (.*)$", re.M)
RE_AUTH_VERSION = re.compile(r"^G2S-STAGING-VERSION: (.*)$", re.M)


def content_paths(gate=STAGING_GATE):
    """The application content that the promoted branch must carry (the gate's CONTENT_PATHS of THIS checkout, byte-identical to the candidate's): never a second copy of the list."""
    try:
        with open(os.path.join(TOOL_ROOT, gate), encoding="utf-8") as f:
            m = re.search(r'^CONTENT_PATHS="([^"]+)"', f.read(), re.M)
    except OSError:
        m = None
    return m.group(1).split() if m else None


def magic_facts(rep, source, repo, values, version, version_ok):
    """What the delivery will inherit, judged BEFORE the merge with read-only git plumbing and GitHub reads (nothing of the candidate is executed):
    the named Magic build, the written decision, the source discrepancy between the Magic APK and the promoted commit (reported, never refused),
    and whether the version is already consumed on `staging`."""
    tag, commit, apk = values["MAGIC-TAG"], values["MAGIC-COMMIT"], values["MAGIC-APK-SHA256"]
    if version_ok and tag == "magic/" + version:
        rep.ok("the record names ONE Magic build, %s, whose version is the inherited one" % tag)
    else:
        rep.fail("record MAGIC-TAG %r is not magic/%s: the record must name the one build the inherited version belongs to" % (tag, version))
    if not (commit and RE_SHA.match(commit) and apk and re.match(r"^[0-9a-f]{64}$", apk)):
        rep.fail("record MAGIC-COMMIT or MAGIC-APK-SHA256 is missing or malformed")
        return
    t = api("repos/%s/git/ref/tags/%s" % (repo, tag))
    obj = t.data.get("object") if t.ok and isinstance(t.data, dict) else None
    if isinstance(obj, dict) and obj.get("type") == "commit" and obj.get("sha") == commit:
        rep.ok("the allocation tag %s points at the recorded APK source commit %s" % (tag, commit[:12]))
    elif isinstance(obj, dict):
        rep.fail("the allocation tag %s points at %s, the record names %s as the APK source: the allocation was moved or the record is wrong" % (tag, obj.get("sha"), commit))
    else:
        rep.unverified("the allocation tag %s cannot be read (%s)" % (tag, t.reason()), perm=t.kind == "forbidden")
    # the source discrepancy, before anything is promoted (the delivery reports the same afterwards, and refuses nothing)
    paths = content_paths()
    if not paths:
        rep.unverified("the application content paths cannot be read from the gate of this checkout: the source discrepancy cannot be shown")
    elif git_local("cat-file", "-e", commit + "^{commit}").returncode != 0:
        rep.unverified("the Magic APK source commit %s is not in this checkout: run `git fetch origin` and repeat, so that the source discrepancy can be shown" % commit)
    else:
        d = git_local("diff", "--name-status", commit, source, "--", *paths)
        changed = d.stdout.decode("utf-8", "replace").splitlines() if d.returncode == 0 else None
        if changed is None:
            rep.unverified("the Magic APK source %s and the promoted commit cannot be compared" % commit[:12])
        elif not changed:
            rep.ok("source: the application content of the Magic APK (%s) is IDENTICAL to the promoted commit (%s)" % (commit[:12], source[:12]))
        else:
            anc = "yes" if git_local("merge-base", "--is-ancestor", commit, source).returncode == 0 else "no"
            rep.info("SOURCE DISCREPANCY (reported, not a refusal; DEL-05, EXC-13): the Magic APK source %s differs from the promoted commit %s in %d application file(s) (%s); "
                     "the APK is an ancestor of the promoted commit: %s. The Android APK does NOT show that the promoted source was tested on Android. CTO: accept this or select another build. %s"
                     % (commit[:12], source[:12], len(changed), " ".join(paths), anc, "; ".join(l.replace("\t", " ") for l in changed[:12]) + ("; ..." if len(changed) > 12 else "")))
    # the written decision (AUT-01): the designated account, unedited, naming the whole tag
    m = RE_AUTH_URL.match(values["AUTHORIZATION"] or "")
    if m:
        c = api("repos/%s/issues/comments/%s" % (repo, m.group(2)))
        if c.ok and isinstance(c.data, dict) and isinstance(c.data.get("user"), dict):
            login, assoc = c.data["user"].get("login"), c.data.get("author_association")
            body = c.data.get("body") or ""
            ok_ = login in OPERATOR_LOGINS and assoc in DECISION_ASSOCIATIONS and c.data.get("created_at") == c.data.get("updated_at") \
                and re.search(r"(?<![0-9A-Za-z/])" + re.escape(tag or "-") + r"(?![0-9A-Za-z])", body) is not None
            (rep.ok if ok_ else rep.fail)("written decision %s: author %s (%s; designated: %s), %s, %s" % (
                m.group(2), login, assoc, ", ".join(OPERATOR_LOGINS), "unedited" if c.data.get("created_at") == c.data.get("updated_at") else "EDITED after it was written",
                "names the whole tag %s" % tag if re.search(r"(?<![0-9A-Za-z/])" + re.escape(tag or "-") + r"(?![0-9A-Za-z])", body) else "does NOT name the tag %s" % tag))
    # consumption: a version that already reached `staging` under an AUTHORIZED record is spent, whatever the outcome (the delivery refuses it too)
    if rep.target and version_ok:
        if git_local("cat-file", "-e", rep.target + "^{commit}").returncode != 0:
            rep.unverified("the current tip of staging %s is not in this checkout: run `git fetch origin` and repeat, so that earlier promotions can be examined" % rep.target)
            return
        lg = git_local("log", "--first-parent", "--format=%H", rep.target, "--", STAGING_RECORD)
        spent = []
        for h in lg.stdout.decode("ascii", "replace").split() if lg.returncode == 0 else []:
            r = git_local("show", "%s:%s" % (h, STAGING_RECORD)).stdout.decode("utf-8", "replace")
            st_, vr_ = RE_AUTH_STATUS.search(r), RE_AUTH_VERSION.search(r)
            if st_ and vr_ and st_.group(1).strip() == "AUTHORIZED" and vr_.group(1).strip() == version:
                spent.append(h)
        if lg.returncode != 0:
            rep.unverified("the earlier promotions on staging cannot be read")
        elif spent:
            rep.fail("the version %s already reached staging under an AUTHORIZED record (%s): it is consumed, whatever the outcome; a NEW Magic build and a new decision are needed" % (version, spent[0][:12]))
        else:
            rep.ok("no earlier promotion on staging carried an AUTHORIZED record of %s: the version is not consumed" % version)


def attempts_facts(rep, repo, target, version):
    """UNR-09, DEC-45: the earlier ATTEMPTS of this version (production promotions whose AUTHORIZED record carried it) and what their runs say, read from the run list of the
    delivery workflow by the commit each ran on. A run still queued or running is an UNRESOLVED delivery: no retry. A run that concluded SUCCESS delivered: a delivered version
    is never replaced. A run that failed or was cancelled does not show that nothing reached Apple (an upload can be interrupted after it was sent): that outcome is reconciled
    against App Store Connect by the CTO and written down, which production_inheritance.py requires (the recovery statement); this function only reports it."""
    rc = git_local("log", "--first-parent", "--format=%H", target, "--", PRODUCTION_RECORD)
    if rc.returncode != 0:
        rep.unverified("the earlier production promotions cannot be established (git log of %s before %s failed)" % (PRODUCTION_RECORD, target))
        return
    attempts = []
    for c in rc.stdout.decode("ascii", "replace").split():
        rec = git_local("show", "%s:%s" % (c, PRODUCTION_RECORD))
        text = rec.stdout.decode("utf-8", "replace") if rec.returncode == 0 else ""
        st_, ver_ = re.search(r"^G2S-PRODUCTION-STATUS: (.*)$", text, re.M), re.search(r"^G2S-PRODUCTION-VERSION: (.*)$", text, re.M)
        if st_ and ver_ and st_.group(1).strip() == "AUTHORIZED" and ver_.group(1).strip() == version:
            attempts.append(c)
    if not attempts:
        rep.ok("no earlier production promotion carried an AUTHORIZED record of %s: this is the first attempt" % version)
        return
    for c in attempts:
        r = api("repos/%s/actions/runs?head_sha=%s&per_page=100" % (repo, c))
        if not (r.ok and isinstance(r.data, dict) and isinstance(r.data.get("workflow_runs"), list)):
            rep.unverified("the runs of the earlier attempt %s cannot be read (%s): whether it delivered is not established" % (c[:12], r.reason() if not r.ok else "malformed answer"))
            continue
        runs = [x for x in r.data["workflow_runs"] if isinstance(x, dict) and str(x.get("path", "")).split("@")[0].endswith(PRODUCTION_WORKFLOW_FILE.rsplit("/", 1)[-1])]
        if not runs:
            rep.unverified("no run of the production delivery workflow is listed for the earlier attempt %s: its outcome is unresolved until the CTO has reconciled it" % c[:12])
        for x in runs:
            status, concl = x.get("status"), x.get("conclusion")
            if status != "completed":
                rep.fail("the run %s of the earlier attempt %s is %s: its outcome is UNRESOLVED, no retry while it is in progress (wait, or cancel it as the CTO decides)" % (x.get("id"), c[:12], status))
            elif concl == "success":
                rep.fail("the run %s of the earlier attempt %s concluded SUCCESS: the upload is its last step, so %s was DELIVERED and is never replaced" % (x.get("id"), c[:12], version))
            else:
                rep.ok("the run %s of the earlier attempt %s concluded %s; whether anything reached Apple is for the CTO's reconciliation against App Store Connect (the recovery statement)" % (x.get("id"), c[:12], concl))


def inheritance_facts(rep, source, repo, values, version, version_ok):
    """What the PRODUCTION delivery will inherit, judged BEFORE the merge by the delivery's own check: tool/production_inheritance.py of THIS checkout (byte-identical to the
    candidate's: see PROFILES) is run on a SIMULATED promotion commit, a commit object with the tree of the source and the two parents of the real merge (the current tip of
    `production` and the source). The object is written to a temporary object directory that borrows the real objects: the repository is not touched, and no file of the
    candidate is executed. It judges the written decision, the accepted staging delivery and its committed evidence, the identical content (DEC-40), the version floor and the
    recovery rule for an earlier attempt of the same version (UNR-09, DEC-45) and the CTO's separate written acceptance (UNR-06, DEC-44: authentic and applicable, never
    adequate); what it cannot see before the merge (the merge itself, store-side state) is left to the gate and to the operator."""
    accepted, auth = values["ACCEPTED-STAGING-COMMIT"], values["AUTHORIZATION"]
    if not (version_ok and accepted and RE_SHA.match(accepted) and auth):
        rep.fail("the version, the accepted staging delivery or the authorization link of the record is missing or malformed: the inheritance cannot be checked")
        return
    target = rep.target
    if not target or git_local("cat-file", "-e", target + "^{commit}").returncode != 0:
        rep.unverified("the current tip of production is not in this checkout: run `git fetch origin` and repeat, so that the inheritance can be examined")
        return
    paths = content_paths(PRODUCTION_GATE)
    if not paths:
        rep.unverified("the application content paths cannot be read from the gate of this checkout: the identity of the source cannot be shown")
        return
    objdir = git_local("rev-parse", "--git-path", "objects").stdout.decode("utf-8", "replace").strip()
    if not objdir:
        rep.unverified("the object directory of this checkout cannot be determined: the inheritance cannot be checked")
        return
    objdir = objdir if os.path.isabs(objdir) else os.path.join(TOOL_ROOT, objdir)
    sim_dir, out_dir = tempfile.mkdtemp(prefix="apple-credentials-sim."), tempfile.mkdtemp(prefix="apple-credentials-inh.")
    try:
        env = gh_env()
        env.update({"GIT_OBJECT_DIRECTORY": sim_dir, "GIT_ALTERNATE_OBJECT_DIRECTORIES": objdir, "LC_ALL": "C", "GIT_OPTIONAL_LOCKS": "0",
                    "GIT_AUTHOR_NAME": "simulation", "GIT_AUTHOR_EMAIL": "simulation@example.invalid", "GIT_COMMITTER_NAME": "simulation", "GIT_COMMITTER_EMAIL": "simulation@example.invalid"})
        tree = git_local("rev-parse", "--verify", "--quiet", source + "^{tree}").stdout.decode("ascii", "replace").strip()
        c = subprocess.run(["git", "-C", TOOL_ROOT, "commit-tree", tree, "-p", target, "-p", source, "-m", "simulated promotion (apple_credentials.py readiness)"],
                           capture_output=True, stdin=subprocess.DEVNULL, env=env, timeout=60)
        sim = c.stdout.decode("ascii", "replace").strip()
        if c.returncode != 0 or not RE_SHA.match(sim):
            rep.unverified("the promotion could not be simulated (git commit-tree failed): the inheritance cannot be checked")
            return
        try:
            r = subprocess.run([sys.executable, "-I", os.path.join(TOOL_ROOT, "tool", "production_inheritance.py"), "verify", "--repo", repo, "--version", version,
                                "--accepted-commit", accepted, "--head", sim, "--content-paths", " ".join(paths), "--authorization", auth, "--out", out_dir, "--git-dir", TOOL_ROOT],
                               capture_output=True, stdin=subprocess.DEVNULL, env=env, timeout=180)
        except (OSError, subprocess.TimeoutExpired):
            rep.unverified("the inheritance check could not be run (tool/production_inheritance.py)")
            return
        text = r.stdout.decode("utf-8", "replace")
        refusals = [l[len("NOT ELIGIBLE: "):] for l in text.splitlines() if l.startswith("NOT ELIGIBLE: ")]
        if r.returncode == 0 and not refusals and "ELIGIBLE: version %s" % version in text:
            rep.ok("the delivery's own inheritance check (tool/production_inheritance.py) accepts the version %s of the accepted staging delivery %s for this promotion: the written "
                   "decision, the staging record, the allocation, the committed delivery evidence, the identical content, the floor and the consumption (it evaluates no acceptance policy, UNR-06)"
                   % (version, accepted[:12]))
        else:
            for t in (refusals or ["the inheritance check failed without a reason"]):
                rep.fail("inheritance: " + t[:400])
    finally:
        shutil.rmtree(sim_dir, ignore_errors=True)
        shutil.rmtree(out_dir, ignore_errors=True)
    attempts_facts(rep, repo, target, version)


def readiness(repo, envkey, pr, expect, bind=None, full=True):
    """Read-only readiness of promotion PR `pr` into the signing environment of `envkey` (staging: development into staging; production: staging into production).
    expect: 'absent' (credentials must be absent) or None. full=False skips the local gate export (an API-only revalidation, used while credentials are being handled)."""
    rep = Report()
    prof = PROFILES[envkey]
    base_branch, source_branch = prof["base"], prof["source"]
    rep.ok("repository is %s and the environment is %s (%s)" % (repo, envkey, ENVS[envkey]))
    r = gh(["pr", "view", str(pr), "--repo", repo, "--json",
            "number,state,isDraft,baseRefName,headRefName,headRefOid,isCrossRepository,reviewDecision,mergeable,mergeStateStatus,statusCheckRollup,mergedAt"])
    pv = None
    if r.ok:
        try:
            pv = json.loads(r.out.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            pv = None
    if not isinstance(pv, dict):
        rep.unverified("pull request #%s cannot be read (%s)" % (pr, ("HTTP %d" % r.http) if r.http else "no usable answer"), perm=r.http in (401, 403))
    else:
        head = pv.get("headRefOid")
        (rep.ok if pv.get("state") == "OPEN" and not pv.get("mergedAt") else rep.fail)("pull request #%s state is %s%s" % (pr, pv.get("state"), " (already merged)" if pv.get("mergedAt") else ""))
        (rep.ok if pv.get("isDraft") is False else rep.fail)("pull request is %s" % ("not a draft" if pv.get("isDraft") is False else "a draft or its draft state is unknown"))
        (rep.ok if pv.get("baseRefName") == base_branch else rep.fail)("target branch is %r (expected %r)" % (pv.get("baseRefName"), base_branch))
        (rep.ok if pv.get("headRefName") == source_branch and pv.get("isCrossRepository") is False else rep.fail)(
            "source is branch %r of this repository (expected %r)" % (pv.get("headRefName"), source_branch))
        (rep.ok if pv.get("reviewDecision") == "APPROVED" else rep.fail)("review decision is %r (expected APPROVED)" % pv.get("reviewDecision"))
        checks = pv.get("statusCheckRollup")
        bad, excused, kept = [], [], []
        if isinstance(checks, list) and checks:
            bad = [c for c in checks if not (run_checks_ok(c) if c.get("__typename", "CheckRun") != "StatusContext" else c.get("state") == "SUCCESS")]
            for c in bad:   # production only, and at most ONE check is excused: the intentionally refused staging delivery of the head commit (see staging_refusal_exempt)
                good, why = staging_refusal_exempt(repo, c, head) if envkey == "production" and not excused else (False, "")
                (excused if good else kept).append((c, why))
            bad = [c for c, _ in kept]
        # GitHub reports a merge state of UNSTABLE for ANY non-passing check, required or not, so the one excused check makes it so. That, and nothing else, is accepted: a
        # production promotion, approved, mergeable, the excused staging refusal present, and every other check successful. Every other state (BLOCKED, BEHIND, DIRTY, HAS_HOOKS,
        # UNKNOWN, or UNSTABLE for any other reason) is refused as before.
        mergeable, mstate = pv.get("mergeable"), pv.get("mergeStateStatus")
        unstable_ok = (envkey == "production" and mergeable == "MERGEABLE" and mstate == "UNSTABLE" and pv.get("reviewDecision") == "APPROVED" and bool(excused) and not bad
                       and isinstance(checks, list) and bool(checks))
        if mergeable == "MERGEABLE" and mstate == "CLEAN":
            rep.ok("merge state is MERGEABLE / CLEAN")
        elif unstable_ok:
            rep.ok("merge state is MERGEABLE / UNSTABLE, accepted: its only cause is the excused staging refusal below (the review is APPROVED and every other check succeeded)")
        else:
            rep.fail("merge state is %s / %s (expected MERGEABLE / CLEAN)" % (mergeable, mstate))
        if not isinstance(checks, list) or not checks:
            rep.fail("no CI or security check result is reported for the pull request (an empty result is not success)")
        else:
            (rep.fail if bad else rep.ok)("%d check(s) reported%s" % (len(checks), "; not successful: %s" % ", ".join(sorted({str(c.get("name") or c.get("context")) for c in bad})) if bad else ", all successful" + (" except the excused one below" if excused else "")))
            for c, why in kept:
                if why and c.get("name") == STAGING_REFUSAL_JOB:
                    rep.info("the failed check %r is NOT excused: %s" % (c.get("name"), why))
            for c, why in excused:
                rep.info("not counted as a failure: the check %r, %s (DEC-46: the activation shows the staging gate refusing; this is no delivery of anything)" % (c.get("name"), why))
        if isinstance(head, str) and RE_SHA.match(head):
            rep.source = head
        else:
            rep.fail("the pull request head commit identity is not reported as a full commit ID")
    t = api("repos/%s/git/ref/heads/%s" % (repo, base_branch))
    tip = t.data.get("object", {}).get("sha") if t.ok and isinstance(t.data, dict) and isinstance(t.data.get("object"), dict) else None
    if isinstance(tip, str) and RE_SHA.match(tip):
        rep.target = tip
        rep.ok("current tip of %s is %s" % (base_branch, tip))
    else:
        rep.unverified("the current tip of %s cannot be read (%s)" % (base_branch, t.reason()), perm=t.kind == "forbidden")
    dev = api("repos/%s/git/ref/heads/%s" % (repo, source_branch))
    dtip = dev.data.get("object", {}).get("sha") if dev.ok and isinstance(dev.data, dict) and isinstance(dev.data.get("object"), dict) else None
    if rep.source and dtip:
        (rep.ok if dtip == rep.source else rep.fail)("pull request head %s the current tip of %s" % ("is" if dtip == rep.source else "is NOT", source_branch))
    elif rep.source:
        rep.unverified("the current tip of %s cannot be read (%s)" % (source_branch, dev.reason()), perm=dev.kind == "forbidden")
    if bind:
        if rep.source and rep.target:
            if (rep.source, rep.target) == bind:
                rep.ok("source and target commits are exactly those that were checked")
            else:
                rep.fail("STALE: the checked identities (source %s, target %s) are not the current ones (source %s, target %s)" % (bind[0], bind[1], rep.source, rep.target))
    f, p, u = env_protection(repo, envkey)
    for t_ in f:
        rep.ok(t_)
    for t_ in p:
        rep.fail(t_)
    for t_ in u:
        rep.unverified(t_)
    runs, err = inflight_runs(repo)
    if runs is None:
        rep.unverified("conflicting delivery activity cannot be established: %s" % err)
    elif runs:
        rep.fail("conflicting signing-workflow run(s) are queued, waiting or running: %s" % "; ".join("%s #%s (%s) %s" % (n, i, s, u_) for i, s, n, u_ in runs))
    else:
        rep.ok("no signing-workflow run is queued, waiting or running")
    if expect == "absent":
        ins = inspect_all(repo)
        for s, n in ins.present():
            rep.state("%s is already present in %s: provisioning never overwrites" % (n, s.label))
        for s in ins.uninspected:
            rep.unverified("%s cannot be inspected (%s %s): absence of the credentials is not established" % (s.label, s.status, s.reason), perm=s.status == "forbidden")
        if not ins.present() and not ins.uninspected:
            rep.ok("the three designated credentials are absent from every inspected Actions scope")
    if full and rep.source:
        gate_facts(rep, rep.source, repo, envkey)
    return rep


def print_readiness(rep, repo, envkey, pr, binding_prefix="BINDING"):
    say("== promotion readiness: repository %s, environment %s (%s), pull request #%s" % (repo, envkey, ENVS[envkey], pr))
    say("AUTOMATICALLY VERIFIED (read-only; credential values are never involved):")
    rep.print()
    say("MANUAL PREREQUISITES (the operator establishes these; this tool cannot, and does not claim to):")
    for i, t in enumerate(MANUAL_PREREQUISITES[envkey], 1):
        say("  MANUAL %d       %s" % (i, t))
    if rep.ready:
        say("RESULT: READY (automatic conditions only). This is NOT the authorization gate (the gate can run only after the merge) and NOT authority to merge.")
    else:
        say("RESULT: NOT READY. Do not provision credentials. Do not merge.")
    if rep.source and rep.target:
        say("%s: env=%s pr=%s source=%s target=%s" % (binding_prefix, envkey, pr, rep.source, rep.target))


# ---------------------------------------------------------------------------------------------------------------------------------------------
# Credential input
# ---------------------------------------------------------------------------------------------------------------------------------------------
def read_hidden(prompt):
    """Read one line with terminal echo OFF. If echo cannot be turned off and confirmed off, fail: never fall back to a visible read."""
    try:
        import termios
        fd = sys.stdin.fileno()
        old = termios.tcgetattr(fd)
    except Exception:
        raise Fatal(EX_USAGE, "Secure (hidden) terminal input is unavailable here. Nothing was read and nothing was changed. Run this in an interactive terminal.")
    new = list(old)
    new[3] = new[3] & ~termios.ECHO
    try:
        termios.tcsetattr(fd, termios.TCSAFLUSH, new)
        if termios.tcgetattr(fd)[3] & termios.ECHO:
            raise Fatal(EX_USAGE, "Terminal echo could not be disabled. Nothing was read and nothing was changed.")
        sys.stdout.write(prompt)
        sys.stdout.flush()
        line = sys.stdin.readline()
    except termios.error:
        raise Fatal(EX_USAGE, "Secure (hidden) terminal input is unavailable here. Nothing was read and nothing was changed.")
    finally:
        try:
            termios.tcsetattr(fd, termios.TCSADRAIN, old)
        except Exception:
            pass
        try:
            sys.stdout.write("\n")
            sys.stdout.flush()
        except (OSError, ValueError):
            pass
    return line.rstrip("\r\n")


def read_input_file(path, label, max_size):
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0))
    except OSError:
        raise Fatal(EX_USAGE, "The %s file cannot be opened (it must exist, be readable and not be a symbolic link). Nothing was changed." % label)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > max_size or st.st_size == 0:
            raise Fatal(EX_USAGE, "The %s file must be a non-empty regular file of at most %d bytes. Nothing was changed." % (label, max_size))
        if st.st_mode & 0o077:
            say("WARNING: the %s file is accessible to other users on this computer. Tighten it (chmod 600) when you can." % label)
        data = os.read(fd, max_size + 1)
    finally:
        os.close(fd)
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise Fatal(EX_USAGE, "The %s file is not text. Nothing was changed." % label)


def check_p8(text):
    lines = [l.strip() for l in text.strip().splitlines() if l.strip()]
    ok = (len(lines) >= 3 and lines[0] == "-----BEGIN PRIVATE KEY-----" and lines[-1] == "-----END PRIVATE KEY-----"
          and all(RE_P8_BODY.match(l) for l in lines[1:-1]))
    return "\n".join(lines) if ok else None


def collect_values(args):
    """Read the three values. Nothing is printed, and each shape is checked silently."""
    p8 = check_p8(read_input_file(args.p8_file, "Apple key (.p8)", 8192))
    if p8 is None:
        raise Fatal(EX_USAGE, "The key file is not a PKCS#8 PEM private key (shape check only; the value is not shown). Nothing was changed.")
    register_redaction(p8)
    key_id = (read_input_file(args.key_id_file, "key ID", 256).strip() if args.key_id_file else read_hidden("Key ID (hidden)    > "))
    register_redaction(key_id)
    if not RE_KEY_ID.match(key_id):
        raise Fatal(EX_USAGE, "The key ID does not have the shape Apple issues (10 upper-case letters or digits). Nothing was changed.")
    issuer = (read_input_file(args.issuer_id_file, "issuer ID", 256).strip() if args.issuer_id_file else read_hidden("Issuer ID (hidden) > "))
    register_redaction(issuer)
    if not RE_ISSUER.match(issuer):
        raise Fatal(EX_USAGE, "The issuer ID does not have the shape Apple issues (a UUID). Nothing was changed.")
    return {"APPLE_API_KEY_P8": p8, "APPLE_API_KEY_ID": key_id, "APPLE_API_ISSUER_ID": issuer}


# ---------------------------------------------------------------------------------------------------------------------------------------------
# Writes: the only places where a secret is created or removed.
# ---------------------------------------------------------------------------------------------------------------------------------------------
class SetResult:
    def __init__(self, ok, ambiguous, note):
        self.ok, self.ambiguous, self.note = ok, ambiguous, note


def check_target(repo, envname, name):
    if repo != CANONICAL_REPO or envname not in ENVS.values() or name not in NAMES:
        raise Fatal(EX_TARGET, "Refusing a write outside the three designated names, the two signing environments and the canonical repository.")


def gh_put_value(repo, envname, name, value, timeout=GH_WRITE_TIMEOUT):
    check_target(repo, envname, name)
    r = gh(["secret", "set", name, "--env", envname, "--repo", repo], stdin_bytes=value.encode("utf-8"), timeout=timeout)  # value: standard input only
    if r.missing:
        return SetResult(False, False, "gh is not available")
    if r.ok:
        return SetResult(True, False, "")
    if r.timed_out:
        return SetResult(False, True, "no answer within %d seconds (GitHub may or may not have accepted it)" % timeout)
    if r.http is not None and r.http < 500:
        return SetResult(False, False, "GitHub rejected it (HTTP %d)" % r.http)
    return SetResult(False, True, "the request failed without a definite answer%s (GitHub may or may not have accepted it)" % ((", HTTP %d" % r.http) if r.http else ""))


def gh_remove_name(repo, envname, name):
    check_target(repo, envname, name)
    for attempt in range(DELETE_ATTEMPTS):
        r = gh(["secret", "delete", name, "--env", envname, "--repo", repo])
        if r.ok or r.http == 404:
            return True
        if attempt + 1 < DELETE_ATTEMPTS:
            time.sleep(1)
    return False


def remove_designated(repo, envkey):
    """Remove the three names from the one selected environment, based on what is actually there. Returns the names it tried to remove."""
    envname = ENVS[envkey]
    status, recs, _ = list_scope_names("repos/%s/environments/%s/secrets" % (repo, envname))
    targets = [n for n in NAMES if (recs is not None and n in recs)] if status == "ok" else list(NAMES)  # cannot list: remove blindly, verify afterwards
    for n in targets:
        say("  removing       %s from %s" % (n, envname))
        gh_remove_name(repo, envname, n)
    return targets


def settle_and_clean(repo, envkey, ambiguous):
    """Remove, then inspect until clean. After an ambiguous outcome two consecutive clean inspections are required, a few seconds apart.
    Returns the last Inspection. Signals are ignored meanwhile: removal must finish."""
    ins, clean = None, 0
    needed = 2 if ambiguous else 1
    for attempt in range(3):
        rounds_left = attempt < 2
        remove_designated(repo, envkey)
        ins = inspect_all(repo)
        if any(s.key == "env:" + envkey for s, _n in ins.present()) or ins.uninspected:
            clean = 0
            if (ambiguous or ins.uninspected) and rounds_left:
                time.sleep(SETTLE_SECONDS)
            continue
        if ins.present():  # present only outside the selected environment: removal here cannot fix it
            return ins
        clean += 1
        if clean >= needed:
            return ins
        time.sleep(SETTLE_SECONDS)
    return ins


class Signals:
    """Flag-only handlers: a signal never tears a request or a cleanup in half; the code looks at the flag between steps."""
    def __init__(self):
        self.received = None
        self._old = {}

    def install(self, handler_ignores=False):
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            self._old[sig] = signal.signal(sig, self._handle)

    def _handle(self, signum, _frame):
        self.received = signum


def audit(op, result, repo, envkey, login, **extra):
    fields = [("ts", stamp()), ("operator", login or "unknown"), ("repo", repo), ("env", ENVS[envkey] if envkey else "all"), ("op", op),
              ("names", ",".join(NAMES)), ("result", result)] + sorted(extra.items())
    say("AUDIT " + " ".join("%s=%s" % (k, v) for k, v in fields if v not in (None, "")))


# ---------------------------------------------------------------------------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------------------------------------------------------------------------
def require_repo(args, mutating):
    repo = getattr(args, "repo", None)
    if mutating and not repo:
        raise Fatal(EX_TARGET, "--repo is required for this command (the repository is never assumed for a change). Use --repo %s. Nothing was changed." % CANONICAL_REPO)
    repo = repo or CANONICAL_REPO
    if repo != CANONICAL_REPO:
        raise Fatal(EX_TARGET, "Repository %r is not the one this tool serves (%s). Nothing was changed." % (repo, CANONICAL_REPO))
    return repo


def require_interactive():
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        raise Fatal(EX_USAGE, "This command changes secrets and refuses to run without an interactive terminal (an accidental-execution safeguard, not an access control). Nothing was changed.")


def require_operator(login, dry_run):
    if operator_allowed(login):
        return True
    msg = "Authenticated as %s; provisioning and removal are performed by %s." % (login or "an unidentified account", " or ".join(OPERATOR_LOGINS))
    if dry_run:
        say("NOTE (dry run): " + msg + " A real run would be REFUSED for this account.")
        return False
    raise Fatal(EX_PERMISSION, msg + " Nothing was changed. Check `gh auth status`.")


def cmd_status(args):
    repo = require_repo(args, False)
    login = login_of()
    say("== status: repository %s" % repo)
    say("Authenticated as: %s%s" % (login or "UNKNOWN (cannot be read)", "  (an authorized operator)" if operator_allowed(login) else "  (not an authorized operator: read-only use)"))
    code = EX_OK
    for k in ENVS:
        f, p, u = env_protection(repo, k)
        say("Environment %s (%s), observed:" % (ENVS[k], k))
        for t in f:
            say("  ok             " + t)
        for t in p:
            say("  DIFFERS        " + t + "  (declared requirement not met)")
        for t in u:
            say("  NOT OBSERVED   " + t)
        if u:
            code = max(code, EX_PERMISSION)
    ins = inspect_all(repo)
    say("Designated credentials (%s), by scope:" % ", ".join(NAMES))
    print_inspection(ins)
    if ins.uninspected:
        code = EX_PERMISSION
    line, over = exposure_line(ins)
    if line:
        say(line)
        if over:
            code = EX_STATE
    else:
        say("EXPOSURE: none (no designated credential is present in any inspected scope)")
    runs, err = inflight_runs(repo)
    if runs is None:
        say("  NOT OBSERVED   workflow activity: %s" % err)
        code = code or EX_PERMISSION
    elif runs:
        for rid, st, name, url in runs:
            say("  RUNNING        %s #%s is %s %s" % (name, rid, st, url or ""))
        say("  This tool never cancels a run. To cancel one yourself: gh run cancel <run id> --repo %s" % repo)
    else:
        say("  none           no signing-workflow run is queued, waiting or running")
    return code


def cmd_check_promotion(args):
    repo = require_repo(args, False)
    rep = readiness(repo, args.env, args.pr, expect="absent")
    print_readiness(rep, repo, args.env, args.pr)
    return rep.exit_code() if not rep.ready else EX_OK


def cmd_verify(args):
    repo = require_repo(args, False)
    login = login_of()
    ins = inspect_all(repo)
    say("== verify --expect %s: repository %s%s" % (args.expect, repo, (", environment %s (%s)" % (ENVS[args.env], args.env)) if args.env else ""))
    print_inspection(ins)
    code, result = EX_OK, ""
    if args.expect == "absent":
        if ins.present():
            say("RESULT: NOT ABSENT. Designated credential name(s) are present (above). Run `cleanup` for the environment named above; any other scope needs an authorized person.")
            code, result = EX_STATE, "present"
        elif ins.uninspected:
            say("RESULT: INCOMPLETE. At least one scope could not be inspected; absence is NOT verified.")
            code, result = EX_PERMISSION, "incomplete"
        else:
            say("RESULT: VERIFIED ABSENT from both signing environments, repository Actions and Dependabot secrets, and organization Actions secrets visible to the repository.")
            result = "verified-absent"
    else:
        in_env = ins.scope("env:" + args.env).designated
        missing = [n for n in NAMES if n not in in_env]
        outside = ins.present_outside(args.env)
        line, over = exposure_line(ins)
        if line:
            say(line)
        if outside:
            say("RESULT: UNEXPECTED PLACEMENT: %s. Remediation needs an authorized person." % "; ".join("%s in %s" % (n, s.label) for s, n in outside))
            code, result = EX_STATE, "unexpected-placement"
        elif missing:
            say("RESULT: NOT COMPLETE: %s missing from %s (%d of 3 present)." % (", ".join(missing), ENVS[args.env], 3 - len(missing)))
            code, result = EX_STATE, "missing"
        elif ins.uninspected:
            say("RESULT: INCOMPLETE. A scope could not be inspected; absence from prohibited scopes is NOT verified.")
            code, result = EX_PERMISSION, "incomplete"
        elif over:
            say("RESULT: EXPOSURE LIMIT EXCEEDED. The credentials are present as expected, but the operator deadline has passed: run `cleanup` now.")
            code, result = EX_STATE, "exposure-limit-exceeded"
        else:
            say("RESULT: PRESENT: all three names exist in %s and in no other inspected scope. Presence does not show that the values are correct or accepted by Apple." % ENVS[args.env])
            result = "verified-present"
        if args.pr is not None and code == EX_OK:
            rep = readiness(repo, args.env, args.pr, expect=None, bind=(args.source, args.target), full=True)
            print_readiness(rep, repo, args.env, args.pr, binding_prefix="CURRENT")
            if not rep.ready:
                code, result = (rep.exit_code() or EX_READINESS), "stale-or-not-ready"
            else:
                say("The promotion is unchanged since it was checked. Merging remains the Maintainer's decision.")
    audit("verify-" + args.expect, result, repo, args.env, login, pr=args.pr)
    return code


def cmd_cleanup(args):
    repo = require_repo(args, True)
    envkey = args.env
    if not args.dry_run:
        require_interactive()
    login = login_of()
    permitted = require_operator(login, args.dry_run)
    say("== cleanup: repository %s, environment %s (%s)%s" % (repo, ENVS[envkey], envkey, " [DRY RUN: nothing is removed]" if args.dry_run else ""))
    before = inspect_all(repo)
    print_inspection(before)
    line, over = exposure_line(before)
    if line:
        say(line)
    if args.dry_run:
        here = [n for n in NAMES if n in before.scope("env:" + envkey).designated]
        say("PLAN: would remove %s from %s only; unrelated secrets are never touched." % (", ".join(here) if here else "nothing (none present)", ENVS[envkey]))
        audit("cleanup", "dry-run", repo, envkey, login, dry_run="true")
        return EX_PERMISSION if before.uninspected else EX_OK
    sig = Signals()
    sig.install()
    say("Removing. Signals are held until removal and verification have finished.")
    remove_designated(repo, envkey)
    ins = settle_and_clean(repo, envkey, ambiguous=False)
    if sig.received:
        say("(An interrupt was received while removing; the removal was finished first.)")
    here = [n for n in NAMES if n in ins.scope("env:" + envkey).designated]
    print_inspection(ins)
    if here:
        say("RESULT: CLEANUP INCOMPLETE. %s STILL PRESENT in %s. Credentials remain: repeat `cleanup`, or remove them in GitHub (Settings, Environments) as an authorized administrator." % (", ".join(here), ENVS[envkey]))
        code, result = EX_CLEANUP, "incomplete-still-present"
    elif ins.present():
        say("RESULT: REMOVED from %s, but designated names are present elsewhere (above). That needs an authorized person; this tool removes only from the selected environment." % ENVS[envkey])
        code, result = EX_STATE, "removed-unexpected-elsewhere"
    elif ins.uninspected:
        say("RESULT: CLEANUP INCOMPLETE. Removal was requested, but absence is NOT verified: a scope could not be inspected. Treat the credentials as possibly present until an authorized person verifies.")
        code, result = EX_CLEANUP, "incomplete-unverified"
    else:
        say("RESULT: CLEANUP COMPLETE. Absence is VERIFIED in every inspected scope. This did not revoke the Apple key.")
        code, result = EX_OK, "verified-absent"
    audit("cleanup", result, repo, envkey, login, over_limit="true" if over else None)
    return code


def cmd_provision(args):
    repo = require_repo(args, True)
    envkey = args.env
    dry = args.dry_run
    if not dry:
        require_interactive()
        if not (args.source and args.target and args.p8_file):
            raise Fatal(EX_USAGE, "provision needs --source, --target (both from `check-promotion`) and --p8-file. Nothing was changed.")
    login = login_of()
    require_operator(login, dry)
    bind = (args.source, args.target) if args.source and args.target else None
    rep = readiness(repo, envkey, args.pr, expect="absent", bind=bind, full=True)
    print_readiness(rep, repo, envkey, args.pr)
    if not rep.ready:
        say("PROVISION REFUSED. Nothing was uploaded. No credential was read.")
        audit("provision", "refused-not-ready", repo, envkey, login, pr=args.pr, dry_run="true" if dry else None)
        return rep.exit_code() or EX_READINESS
    if dry:
        say("DRY RUN: would upload %s into %s only, in that order, then verify presence in that environment and absence elsewhere. No file was opened, no value read, nothing changed." % (", ".join(NAMES), ENVS[envkey]))
        audit("provision", "dry-run-ready", repo, envkey, login, pr=args.pr, source=rep.source, target=rep.target, dry_run="true")
        return EX_OK
    say("")
    say("About to provision the three Apple credentials into %s for pull request #%s (source %s, target %s)." % (ENVS[envkey], args.pr, rep.source, rep.target))
    say("You confirm the MANUAL prerequisites above, and that you will remove the credentials within %s of the first upload." % fmt_delta(EXPOSURE_LIMIT))
    sys.stdout.write("Type the environment name %s to continue > " % ENVS[envkey])
    sys.stdout.flush()
    if sys.stdin.readline().strip() != ENVS[envkey]:
        say("Not confirmed. Nothing was uploaded.")
        audit("provision", "not-confirmed", repo, envkey, login, pr=args.pr)
        return EX_READINESS
    values = collect_values(args)
    # Revalidate, from API data only (no repository code runs while credential values are in memory), immediately before the first upload.
    late = readiness(repo, envkey, args.pr, expect="absent", bind=(rep.source, rep.target), full=False)
    if not late.ready:
        late.print()
        say("PROVISION REFUSED: the promotion changed while the values were being read. Nothing was uploaded.")
        audit("provision", "refused-changed", repo, envkey, login, pr=args.pr)
        return late.exit_code() or EX_READINESS
    sig = Signals()
    sig.install()
    envname = ENVS[envkey]
    failure, ambiguous, done = None, False, []
    say("Uploading the three credentials. Signals are held until any rollback has finished.")
    try:
        for name in NAMES:
            if sig.received:
                failure = "interrupted by signal %s" % signal.Signals(sig.received).name
                break
            res = gh_put_value(repo, envname, name, values[name])
            if res.ok:
                done.append(name)
                say("  uploaded       %s" % name)
            else:
                failure, ambiguous = "%s: %s" % (name, res.note), res.ambiguous
                break
        if failure is None and sig.received:
            failure = "interrupted by signal %s" % signal.Signals(sig.received).name
        if failure is None:
            ins = inspect_all(repo)
            in_env = ins.scope("env:" + envkey).designated
            if any(n not in in_env for n in NAMES) or ins.present_outside(envkey) or ins.uninspected:
                failure = "presence verification did not succeed (names in the environment: %d of 3; placement elsewhere: %d; scopes not inspected: %d)" % (
                    len(in_env), len(ins.present_outside(envkey)), len(ins.uninspected))
    except Exception as e:  # never show detail: it could carry credential material
        failure = "internal error (%s)" % type(e).__name__
        ambiguous = True
    if failure is not None:
        say("PROVISIONING DID NOT COMPLETE: %s." % failure)
        say("Removing whatever is actually in %s (the real state is inspected, not the list of uploads this run recorded)..." % envname)
        final = settle_and_clean(repo, envkey, ambiguous or bool(done))
        print_inspection(final)
        if final.present() or final.uninspected:
            say("OPERATIONAL INCIDENT: absence is NOT verified; credentials MAY remain. Do not merge. Run `status`, then `cleanup --env %s --repo %s`; if that fails, remove them in GitHub as an authorized administrator and notify the CTO." % (envkey, repo))
            result = "incomplete-credentials-may-remain"
        else:
            say("Rolled back: absence is VERIFIED at this moment. Do not merge this attempt; start again from `check-promotion`.")
            result = "rolled-back-verified-absent"
        if ambiguous:
            say("UNRESOLVED UPLOAD OUTCOME: the client gave up on a request that GitHub may still process, so absence verified now is NOT a guarantee of permanent absence "
                "(the repeated checks only make a late arrival unlikely to go unnoticed). Do not merge. Repeat `verify --expect absent` after at least 5 minutes, and again "
                "immediately before any new `provision` (which refuses if a name is present). If a name appears, run `cleanup` and treat it as an incident.")
            result += "-outcome-unresolved"
        audit("provision", result, repo, envkey, login, pr=args.pr, source=rep.source, target=rep.target, failure="yes", unresolved="yes" if ambiguous else None)
        return EX_PROVISION
    start = inspect_all(repo).exposure_start()
    say("PROVISIONED: all three names are present in %s and absent from every other inspected scope." % envname)
    if start:
        say("EXPOSURE: began %s; the operator deadline is %s (%s after the first upload)." % (stamp(start), stamp(start + EXPOSURE_LIMIT), fmt_delta(EXPOSURE_LIMIT)))
    say("Next: `verify --env %s --expect present --pr %s --source %s --target %s`, then the Maintainer merges. Whatever happens, finish with `cleanup` and `verify --expect absent`." % (envkey, args.pr, rep.source, rep.target))
    audit("provision", "provisioned", repo, envkey, login, pr=args.pr, source=rep.source, target=rep.target)
    return EX_OK


# ---------------------------------------------------------------------------------------------------------------------------------------------
# Command line
# ---------------------------------------------------------------------------------------------------------------------------------------------
class Parser(argparse.ArgumentParser):
    def __init__(self, *a, **kw):
        kw.setdefault("allow_abbrev", False)
        super().__init__(*a, **kw)

    def error(self, message):  # never echo an argument value: a mistyped credential must not be reflected into the terminal log
        head = message.split(":", 1)[0] if ":" in message else message
        if message.startswith("the following arguments are required"):
            head = message
        elif message.startswith("unrecognized arguments"):
            head = "unrecognized arguments (not shown)"
        else:
            head += ": invalid value (not shown)"
        self.print_usage(sys.stderr)
        sys.stderr.write("apple_credentials.py: error: %s\n" % head)
        sys.exit(EX_USAGE)


def sha(value):
    if not RE_SHA.match(value):
        raise argparse.ArgumentTypeError("bad")
    return value


def build_parser():
    p = Parser(prog="tool/apple_credentials.py", description="Local operator tool for the three temporary Apple delivery credentials (WP-A1). Not a release authority.")
    sub = p.add_subparsers(dest="command", required=True, parser_class=Parser)
    envs = sorted(ENVS)

    def common(sp, env_required, repo_required=False):
        sp.add_argument("--env", choices=envs, required=env_required, help="signing environment (no default)")
        sp.add_argument("--repo", help="OWNER/NAME; required for commands that change secrets")

    sp = sub.add_parser("status", help="observed configuration, designated credential presence and age, workflow activity")
    sp.add_argument("--repo")
    sp = sub.add_parser("check-promotion", help="read-only readiness of a promotion pull request")
    common(sp, True)
    sp.add_argument("--pr", type=int, required=True)
    sp = sub.add_parser("provision", help="upload the three credentials (human operator, interactive terminal)")
    common(sp, True)
    sp.add_argument("--pr", type=int, required=True)
    sp.add_argument("--source", type=sha, help="full source commit from check-promotion")
    sp.add_argument("--target", type=sha, help="full target commit from check-promotion")
    sp.add_argument("--p8-file", help="the Apple .p8 key file (read here, never copied)")
    sp.add_argument("--key-id-file", help="file holding the key ID (default: hidden prompt)")
    sp.add_argument("--issuer-id-file", help="file holding the issuer ID (default: hidden prompt)")
    sp.add_argument("--dry-run", action="store_true", help="inspect and report only; reads no credential, changes nothing")
    sp = sub.add_parser("verify", help="presence or absence of the three names, by metadata only")
    common(sp, False)
    sp.add_argument("--expect", choices=("present", "absent"), required=True)
    sp.add_argument("--pr", type=int)
    sp.add_argument("--source", type=sha)
    sp.add_argument("--target", type=sha)
    sp = sub.add_parser("cleanup", help="remove the three credentials from one environment, then verify absence")
    common(sp, True)
    sp.add_argument("--dry-run", action="store_true")
    return p


def main(argv=None):
    try:
        args = build_parser().parse_args(argv)
        if args.command == "verify":
            if args.expect == "present" and not args.env:
                raise Fatal(EX_USAGE, "verify --expect present needs --env.")
            if args.pr is not None and not (args.expect == "present" and args.source and args.target and args.env in ENVS):
                raise Fatal(EX_USAGE, "--pr needs --expect present, --env, --source and --target.")
        os.umask(0o077)
        return {"status": cmd_status, "check-promotion": cmd_check_promotion, "provision": cmd_provision, "verify": cmd_verify, "cleanup": cmd_cleanup}[args.command](args)
    except Fatal as e:
        say(e.message)
        return e.code
    except KeyboardInterrupt:
        say("Interrupted before anything was changed.")
        return EX_USAGE
    except SystemExit:
        raise
    except BaseException as e:  # no traceback: it could show credential material
        say("INTERNAL ERROR (%s). Detail is withheld on purpose. If provisioning was in progress, credentials MAY remain: run `status`, then `cleanup`." % type(e).__name__)
        return EX_INTERNAL


if __name__ == "__main__":
    sys.excepthook = lambda *_: None
    sys.exit(main())
