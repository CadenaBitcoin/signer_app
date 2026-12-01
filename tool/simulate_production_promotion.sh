#!/usr/bin/env bash
# Credential-free SIMULATION of the production delivery's `authorize` and `inherit` jobs on an INTENDED promotion (Issues #54 and #171, step P9; DEC-45 recovery).
#
#   tool/simulate_production_promotion.sh [--development REF] [--staging REF] [--production REF] [--repo DIR] [--github-repo OWNER/NAME] [--no-inheritance]
#
# WHY. The authorization gate (tool/check_production_authorization.sh) can only decide on a promotion commit that is the CURRENT TIP of `production`, so a readiness check
# before the merge (tool/apple_credentials.py check-promotion) cannot run it, and the first realistic execution of its git-history checks was the first production
# delivery itself (run 46541091936: a SIGPIPE in one of them refused a valid promotion). This script runs the REAL gate, exactly as the workflow runs it (from the tools
# of the promoted commit: --tools-root . --repo ., the same arguments, the bundle and team of the workflow), and then the REAL inheritance check of the `inherit` job, on a
# promotion that does not exist yet, built from objects that do:
#
#   development tip  = the commit given as --development (the tip that the record pull request will have: use its branch BEFORE merging it)
#   staging tip      = a simulated promotion commit: the tree of development, parents = the current staging tip and the development tip
#   production tip   = a simulated promotion commit: the tree of development, parents = the current production tip and the simulated staging tip
#
# These are written to a temporary BARE repository that borrows the objects of this checkout (alternates) and serves as --remote; nothing is written to this repository,
# nothing is pushed, no workflow is started, and no credential, key or secret is read or needed. The inheritance check reads the CTO's written comments through `gh`
# (read-only, as the operator is logged in); --no-inheritance skips it (the gate alone needs git only).
#
# WHAT IT IS NOT. Not an authorization, not a readiness result (that is `tool/apple_credentials.py check-promotion`, which needs the real pull request), and not a
# rehearsal of the `build` and `sign` jobs (they need a macOS runner and the Apple key). It shows what the gate and the inheritance check will say on the real promotion
# if the real promotion has the same trees: run it again if development, staging or production moves.
#
# Exit status: 0 = the gate AUTHORIZES and the inheritance check is ELIGIBLE (or was skipped); 1 = at least one of them refuses; 2 = usage or setup error.
set -uo pipefail

dev_ref="origin/development"; stg_ref="origin/staging"; prod_ref="origin/production"; repo="."; ghrepo="CadenaBitcoin/signer_app"; inheritance=1
usage() { sed -n '2,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --development) dev_ref="${2:-}"; shift 2 ;;
    --staging) stg_ref="${2:-}"; shift 2 ;;
    --production) prod_ref="${2:-}"; shift 2 ;;
    --repo) repo="${2:-}"; shift 2 ;;
    --github-repo) ghrepo="${2:-}"; shift 2 ;;
    --no-inheritance) inheritance=0; shift ;;
    -h|--help) usage ;;
    *) echo "simulate_production_promotion.sh: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
[[ "$ghrepo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "simulate_production_promotion.sh: --github-repo must be OWNER/NAME" >&2; exit 2; }

git_in() { git -C "$repo" "$@"; }
resolve() { git_in rev-parse --verify --quiet "$1^{commit}" 2>/dev/null; }
DEV="$(resolve "$dev_ref")" || { echo "simulate_production_promotion.sh: --development '$dev_ref' is not a commit of $repo (fetch origin first)" >&2; exit 2; }
STG="$(resolve "$stg_ref")" || { echo "simulate_production_promotion.sh: --staging '$stg_ref' is not a commit of $repo (fetch origin first)" >&2; exit 2; }
PROD="$(resolve "$prod_ref")" || { echo "simulate_production_promotion.sh: --production '$prod_ref' is not a commit of $repo (fetch origin first)" >&2; exit 2; }
objects="$(cd "$repo" && cd "$(git rev-parse --git-path objects)" && pwd)" || { echo "simulate_production_promotion.sh: the object directory of $repo cannot be found" >&2; exit 2; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/production-simulation.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
remote="$tmp/remote.git"
git init -q --bare "$remote" && mkdir -p "$remote/objects/info" && printf '%s\n' "$objects" > "$remote/objects/info/alternates" || { echo "simulate_production_promotion.sh: the temporary remote could not be created" >&2; exit 2; }
export GIT_AUTHOR_NAME=simulation GIT_AUTHOR_EMAIL=simulation@example.invalid GIT_COMMITTER_NAME=simulation GIT_COMMITTER_EMAIL=simulation@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null LC_ALL=C
rgit() { git --git-dir="$remote" "$@"; }
tree="$(rgit rev-parse --verify --quiet "$DEV^{tree}")" || { echo "simulate_production_promotion.sh: the tree of development cannot be read" >&2; exit 2; }
STG_SIM="$(rgit commit-tree "$tree" -p "$STG" -p "$DEV" -m "simulated promotion: development into staging")" || { echo "simulate_production_promotion.sh: the staging promotion could not be simulated" >&2; exit 2; }
PROD_SIM="$(rgit commit-tree "$tree" -p "$PROD" -p "$STG_SIM" -m "simulated promotion: staging into production")" || { echo "simulate_production_promotion.sh: the production promotion could not be simulated" >&2; exit 2; }
rgit update-ref refs/heads/development "$DEV" && rgit update-ref refs/heads/staging "$STG_SIM" && rgit update-ref refs/heads/production "$PROD_SIM" || { echo "simulate_production_promotion.sh: the temporary remote could not be filled" >&2; exit 2; }
git clone -q --no-checkout "$remote" "$tmp/ck" 2>/dev/null && git -C "$tmp/ck" checkout -q --detach "$PROD_SIM" 2>/dev/null || { echo "simulate_production_promotion.sh: the checkout of the simulated promotion failed" >&2; exit 2; }

echo "== SIMULATION of the production delivery's authorize and inherit jobs (no credential, no push, no workflow; the remote is a temporary local bare repository)"
echo "   development tip  $DEV   ($dev_ref)"
echo "   staging tip      $STG_SIM   (simulated: parents $STG and $DEV)"
echo "   production tip   $PROD_SIM   (simulated: parents $PROD and $STG_SIM)"
echo

# The workflow's own identities, read from the promoted tree (never typed here).
wf=".github/workflows/ios-production-delivery.yml"
envval() { git -C "$tmp/ck" show "HEAD:$wf" 2>/dev/null | sed -n "s/^  $1: *//p" | head -n 1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"; }
bundle="$(envval BUNDLE_ID)"; team="$(envval TEAM_ID)"; paths="$(envval CONTENT_PATHS)"
[ -n "$bundle" ] && [ -n "$team" ] && [ -n "$paths" ] || { echo "simulate_production_promotion.sh: BUNDLE_ID, TEAM_ID or CONTENT_PATHS cannot be read from $wf of the promoted tree" >&2; exit 2; }
record="config/release/authorization/production.record"
[ -f "$tmp/ck/$record" ] || { echo "NOT AUTHORIZED (simulated): the promoted tree has no $record"; exit 1; }

status=0
echo "== the authorization gate (authorize job): tool/check_production_authorization.sh of the promoted tree"
( cd "$tmp/ck" && bash tool/check_production_authorization.sh --record "$record" --head "$PROD_SIM" --remote "$remote" --bundle-id "$bundle" --team-id "$team" --tools-root . --repo . ) > "$tmp/gate.txt" 2>&1
grc=$?
cat "$tmp/gate.txt"
if [ "$grc" -eq 0 ]; then echo "== GATE: AUTHORIZES the simulated promotion"; else echo "== GATE: REFUSES the simulated promotion (exit $grc)"; status=1; fi
echo

if [ "$inheritance" -eq 1 ]; then
  echo "== the inheritance check (inherit job): tool/production_inheritance.py of the promoted tree (reads the CTO's comments through gh, read-only)"
  field() { ( cd "$tmp/ck" && bash tool/check_production_authorization.sh --print-field "G2S-PRODUCTION-$1" --record "$record" --tools-root . 2>/dev/null ); }
  version="$(field VERSION)"; accepted="$(field ACCEPTED-STAGING-COMMIT)"; auth="$(field AUTHORIZATION)"
  if [ -z "$version" ] || [ -z "$accepted" ] || [ -z "$auth" ]; then
    echo "NOT ELIGIBLE (simulated): the record has no single VERSION, ACCEPTED-STAGING-COMMIT and AUTHORIZATION line, so the inherit job would not run"; status=1
  else
    mkdir -p "$tmp/inh"
    ( cd "$tmp/ck" && python3 -I tool/production_inheritance.py verify --repo "$ghrepo" --version "$version" --accepted-commit "$accepted" --head "$PROD_SIM" --content-paths "$paths" --authorization "$auth" --out "$tmp/inh" --git-dir . ) 2>&1 \
      | grep -vE '^(environment|inherited_|accepted_staging_commit|magic_|promoted_|changed_application|staging_evidence|published_ios|decision|acceptance|recovery|earlier_attempts|allocation)='
    irc=${PIPESTATUS[0]}
    if [ "$irc" -eq 0 ]; then echo "== INHERITANCE: ELIGIBLE (simulated)"; else echo "== INHERITANCE: NOT ELIGIBLE (simulated, exit $irc)"; status=1; fi
  fi
  echo
fi

if [ "$status" -eq 0 ]; then
  if [ "$inheritance" -eq 1 ]; then who="the gate AUTHORIZES and the inheritance check accepts"; else who="the gate AUTHORIZES (the inheritance check was skipped)"; fi
  echo "== RESULT: $who the simulated promotion. Not a readiness result, not an authorization, not a rehearsal of build and sign."
else
  echo "== RESULT: the simulated promotion would be REFUSED. Resolve every NOT AUTHORIZED / NOT ELIGIBLE line above; nothing was provisioned or merged."
fi
exit "$status"
