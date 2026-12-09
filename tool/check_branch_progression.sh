#!/usr/bin/env bash
# Read-only check that the CURRENT CONTENT of the three long-lived branches progresses cleanly:
# production is contained in staging, and staging is contained in development.
# Branch model: docs/BRANCH_MANAGEMENT.md. Issue: #171.
#
#   tool/check_branch_progression.sh [--fetch] [--list]
#                                    [--development REF] [--staging REF] [--production REF]
#                                    [--repo DIR] [--app-paths "PATH ..."]
#
# WHAT IT CHECKS. For each pair (production -> staging, staging -> development, production -> development)
# it simulates merging the lower branch into the higher one and asks whether the result is exactly the
# higher branch's tree. If it is, the lower branch has no content the higher one lacks, which is the
# progression the project wants: development is the newest snapshot, staging and production are earlier
# snapshots of it. A conflict, or a result that differs from the higher tree, means a stage has content that
# its upstream lacks (a direct change to staging or production, or a missed back-port): FAIL.
#
# WHAT IT DOES NOT CHECK. Commit ancestry. A promotion pull request creates a merge commit on the target
# branch, so staging and production always carry commits that development lacks, and plain ahead/behind
# counts are not meaningful here. This is expected and is not a defect. Only content is judged.
#
# It also reports how many files differ between the branches, and how many of those are in the application
# paths (default: lib ios flutter_plugin pubspec.yaml pubspec.lock config/build android assets, the paths of
# DEC-40; override with --app-paths, or pass "" to skip). --list prints the differing file names.
#
# READ-ONLY. It never changes a ref, the index or a working tree and never pushes. The simulated merge may
# write tree objects to the object database (git merge-tree), which is harmless and garbage-collected.
# --fetch first runs `git fetch --prune origin` (it updates only the remote-tracking refs); without it the
# refs are used as they are, so fetch first (or pass --fetch) when the remote may have moved. Needs git 2.38+.
#
# Exit status: 0 = the progression is clean; 1 = at least one check fails; 2 = usage or setup error.
set -uo pipefail

dev_ref="origin/development"; stg_ref="origin/staging"; prod_ref="origin/production"; repo="."
app_paths="lib ios flutter_plugin pubspec.yaml pubspec.lock config/build android assets"
do_fetch=0; do_list=0

usage() { sed -n '2,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --development) dev_ref="${2:?}"; shift 2 ;;
    --staging)     stg_ref="${2:?}"; shift 2 ;;
    --production)  prod_ref="${2:?}"; shift 2 ;;
    --repo)        repo="${2:?}"; shift 2 ;;
    --app-paths)   app_paths="${2-}"; shift 2 ;;
    --fetch)       do_fetch=1; shift ;;
    --list)        do_list=1; shift ;;
    -h|--help)     usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done

g() { git -C "$repo" "$@"; }
g rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repository: $repo" >&2; exit 2; }

if [ "$do_fetch" -eq 1 ]; then
  g fetch --prune origin >/dev/null 2>&1 || { echo "git fetch failed; nothing was changed" >&2; exit 2; }
fi

for pair in "development:$dev_ref" "staging:$stg_ref" "production:$prod_ref"; do
  if ! g rev-parse --verify --quiet "${pair#*:}^{commit}" >/dev/null; then
    echo "cannot resolve the ${pair%%:*} ref '${pair#*:}' (fetch first, or pass --${pair%%:*} REF)" >&2
    exit 2
  fi
done

short() { g rev-parse --short "$1"; }
date_of() { g log -1 --format=%cs "$1"; }
printf 'tips: development %s (%s) | staging %s (%s) | production %s (%s)\n' \
  "$(short "$dev_ref")" "$(date_of "$dev_ref")" "$(short "$stg_ref")" "$(date_of "$stg_ref")" \
  "$(short "$prod_ref")" "$(date_of "$prod_ref")"
[ "$do_fetch" -eq 1 ] || echo "(refs as of the last fetch; use --fetch to refresh them)"

fail=0
# contained FROM_REF INTO_REF LABEL: OK when merging FROM into INTO gives exactly INTO's tree.
contained() {
  local from="$1" into="$2" label="$3" out rc tree
  out=$(g merge-tree --write-tree "$into" "$from" 2>/dev/null); rc=$?
  if [ "$rc" -eq 0 ]; then
    tree="${out%%$'\n'*}"
    if [ "$tree" = "$(g rev-parse "$into^{tree}")" ]; then
      echo "OK       $label: nothing in $from that $into lacks"
    else
      echo "FAIL     $label: $from has content that $into lacks (merging would change $into)"; fail=1
    fi
  elif [ "$rc" -eq 1 ]; then
    echo "FAIL     $label: merging $from into $into conflicts"; fail=1
  else
    echo "cannot run 'git merge-tree --write-tree' (git 2.38 or newer is needed)" >&2; exit 2
  fi
}

echo "--- is each stage contained in the next one up (by content)?"
contained "$prod_ref" "$stg_ref" "production -> staging"
contained "$stg_ref"  "$dev_ref" "staging -> development"
contained "$prod_ref" "$dev_ref" "production -> development"

count() { g diff --name-only "$1" "$2" -- "${@:3}" | grep -c . ; }
echo "--- files that differ (all paths)"
printf 'staging vs development:    %s\n' "$(count "$stg_ref" "$dev_ref")"
printf 'production vs staging:     %s\n' "$(count "$prod_ref" "$stg_ref")"
printf 'production vs development: %s\n' "$(count "$prod_ref" "$dev_ref")"
if [ -n "$app_paths" ]; then
  # shellcheck disable=SC2086
  set -- $app_paths
  echo "--- files that differ in the application paths ($app_paths)"
  printf 'staging vs development:    %s\n' "$(count "$stg_ref" "$dev_ref" "$@")"
  printf 'production vs staging:     %s\n' "$(count "$prod_ref" "$stg_ref" "$@")"
  printf 'production vs development: %s\n' "$(count "$prod_ref" "$dev_ref" "$@")"
fi

if [ "$do_list" -eq 1 ]; then
  echo "--- files that differ: staging vs development"; g diff --name-only "$stg_ref" "$dev_ref"
  echo "--- files that differ: production vs staging";  g diff --name-only "$prod_ref" "$stg_ref"
fi

if [ "$fail" -eq 0 ]; then echo "RESULT: the progression is clean (production <= staging <= development by content)"; exit 0; fi
echo "RESULT: the progression is NOT clean; see the FAIL lines above"; exit 1
