#!/usr/bin/env bash
# Authorization gate of the AUTOMATIC iOS PRODUCTION delivery (Issues #54 and #171, step P9, window W4; docs/70-state/production-baseline.adoc).
#
#   tool/check_production_authorization.sh --record FILE --head SHA --remote URL \
#       --bundle-id ID --team-id TEAM --tools-root DIR [--repo DIR]
#   tool/check_production_authorization.sh --print-expected --tools-root DIR
#   tool/check_production_authorization.sh --print-field KEY --record FILE --tools-root DIR
#
# Prints every reason and exits
#   0  the production authorization record authorizes THIS promotion: one automatic "sign, verify and upload the SAME verified IPA" of exactly the
#      version, bundle, team, App Store Connect application, certificate and native library the record names, for a commit that is the current
#      tip of `production`, a reviewed merge commit of `staging`, and whose application content is IDENTICAL to the content of the one accepted
#      staging delivery that the record names;
#   1  it does not (the default: a record whose status is not AUTHORIZED, or that lacks a line, authorizes nothing);
#   2  the call itself is wrong.
#
# STATE OF THIS FILE (step P9). The gate is complete, and the production delivery workflow (.github/workflows/ios-production-delivery.yml) and the inheritance tool
# exist and are bound. What it enforces beyond the identity, the implementation binding and the promotion structure:
#   * IMPLEMENTATION_PENDING: the list of bound files that do not exist yet; it is empty now. A missing bound file is a refusal (there is no blob to bind), never skipped.
#   * THE ACCEPTANCE (UNR-06, CTO decision DEC-44, which replaces the fail-closed policy of DEC-41): functional acceptance of ONE staging delivery is the CTO's explicit,
#     written decision, separate from the decision that authorizes the production delivery. The record must cite it (G2S-PRODUCTION-ACCEPTANCE), as a comment other than
#     the authorization comment; no record without it can be authorized. This gate checks the FORM of the citation only. That the comment exists, who wrote it, that it
#     was never edited and that it names this version, build, accepted commit and a reference to the functional testing is judged by tool/production_inheritance.py, which
#     the workflow runs before anything is built. Neither tool judges whether the testing was adequate: that is the CTO's decision alone, and no checklist or test
#     framework is imposed here.
#   * THE RECOVERY (UNR-09, DEC-45): an OPTIONAL line G2S-PRODUCTION-RECOVERY cites the CTO's written statement that every earlier authorized attempt of this version
#     did not deliver and has been reconciled against App Store Connect. Only its form is checked here; whether it is required (an earlier attempt exists) and whether it is
#     valid is judged by tool/production_inheritance.py. It must be a third comment, distinct from the acceptance and the authorization.
# It is checked by tool/test_check_production_authorization.sh, which runs the real file. The production record also has to carry every line the authorization needs, and
# the workflow binding in it must be the blob of the workflow of the commit being delivered.
#
# WHY A THIRD GATE. The production gate of the manual path (tool/check_signing_authorization.sh) authorizes ONE manual operation for a commit that already
# exists on `production`; the staging gate (tool/check_staging_authorization.sh) knows a promotion into `staging` and a Magic build. A merge into
# `production` has its own relationship: it merges `staging`, and what it delivers must be the content of one accepted staging delivery. Both older gates
# are untouched; this gate only READS records with the strict parser of the first one (`check_signing_authorization.sh --print-field`), as the staging gate does.
# It can never authorize the staging identity: the bundle ID, the Apple ID of the application and the environment are constants of THIS file.
#
# THE RECORD is the data file config/release/authorization/production.record, in the format and with the parser of the staging record. It names, each on a
# line of its own at column 0, exactly once, outside code blocks and HTML comments:
#   G2S-PRODUCTION-STATUS: AUTHORIZED                 WITHDRAWN (or anything else) refuses
#   G2S-PRODUCTION-OPERATION: sign-verify-and-upload
#   G2S-PRODUCTION-VERSION: X.Y.Z+N                   the version of the accepted staging delivery. NOTHING is allocated for production: the number is inherited
#                                                     (DEC-34, DEC-36, PRD-17). pubspec.yaml of the promoted commit carries the same X.Y.Z and a build number that
#                                                     is not above it (the floor of the sequence) and is never edited to communicate the number
#   G2S-PRODUCTION-ACCEPTED-STAGING-COMMIT: <40 hex>  the merge commit on `staging` whose delivery the CTO accepted (the commit the staging delivery ran on)
#   G2S-PRODUCTION-BUNDLE-ID: com.app.cadenabitcoin
#   G2S-PRODUCTION-TEAM-ID: <10 characters>
#   G2S-PRODUCTION-APP-APPLE-ID: 6753348211           the PRODUCTION App Store Connect application (never the staging one)
#   G2S-PRODUCTION-CERT-SHA256: <64 hex>              the RECORDED Apple Distribution certificate: the signed IPA must carry exactly this one
#   G2S-PRODUCTION-DLC-WALLET-SHA256: <64 hex>        the native crypto library's framework of the PRODUCTION archive (PRD-04; never the staging pin)
#   G2S-PRODUCTION-WORKFLOW-BLOB / -GATE-BLOB / -TOOL-BLOBS    the implementation this authorization was given for
#   G2S-PRODUCTION-AUTHORIZATION: https://github.com/CadenaBitcoin/signer_app/issues/<54|71>#issuecomment-<digits>
#                                                     the established form of the staging gate. This gate checks the FORM only: it cannot show that the comment
#                                                     exists, who wrote it or what it says. Judging the CTO's written decision (AUT-01) belongs to the production
#                                                     inheritance tool (tool/production_inheritance.py), as tool/staging_inheritance.py does for staging
#   G2S-PRODUCTION-ACCEPTANCE: https://github.com/CadenaBitcoin/signer_app/issues/<54|71>#issuecomment-<digits>
#                                                     the CTO's functional acceptance of the accepted staging delivery (UNR-06, DEC-44): another comment than the
#                                                     authorization. The form only, as above
#   G2S-PRODUCTION-RECOVERY: (same form; optional)    the CTO's statement that every earlier authorized attempt of this version did not deliver (UNR-09, DEC-45): a
#                                                     third, distinct comment. Required by the inheritance tool when an earlier attempt exists; the form only, here
# A change to the workflow, this gate or a bound tool invalidates the authorization: the reviewed pull request names the new blobs.
#
# DP-02, option A (CTO decision, 2026-11-30): the application content of the promoted commit must be IDENTICAL to the application content of the accepted
# staging delivery's commit (CONTENT_PATHS below, which include the Flutter asset directory `assets`, no exception, no list of permitted differences). What is NOT application content, and so can differ
# without any exception, is exactly what a delivery adds around the source: the authorization data (config/release/authorization/), the delivery records
# and their evidence (docs/), the workflows and the tools. That separation is what keeps the comparison from being circular: recording the acceptance,
# the delivery evidence or the authorization itself never changes the compared content. pubspec.yaml IS compared, so it is never edited to record
# anything: the inherited build number is written on the runner only (tool/magic.py apply), as the staging delivery does. Environment-specific
# identities and configuration are not differences: both environment files and both flavors live in one tree (config/build, ios, android), and the
# flavor and the file select the environment at build time.
#
# The gate itself reads, from --remote and at the moment it runs, the CURRENT tip of `production`, the CURRENT `staging` and the same record on the CURRENT tip
# of `development`. The commit being delivered must be the tip of `production`, and the record on `development` must also say AUTHORIZED: withdrawing the
# authorization on `development` stops every later production delivery at once, including a re-run of an old run.
set -uo pipefail

# --- constants: the production identity and the things that must never be authorized here ---
PRODUCTION_BUNDLE_ID="com.app.cadenabitcoin"
STAGING_BUNDLE_ID="com.app.cadenabitcoin.staging"
PRODUCTION_APP_APPLE_ID="6753348211"
STAGING_APP_APPLE_ID="6839776198"
OPERATION="sign-verify-and-upload"
WORKFLOW_FILE=".github/workflows/ios-production-delivery.yml"
# Every tool the delivery will run, directly or by import, and the record parser this gate delegates to. production_inheritance.py is the production
# counterpart of staging_inheritance.py; it loads staging_inheritance.py (the decision account and the comment form), magic.py (the allocation authority; only
# its version application and tag reading are used) and build_manifest.py (the published-version ledger) as they are, so all four are bound.
TOOL_FILES="tool/build_manifest.py tool/check_signing_authorization.sh tool/ipa_inspect.py tool/magic.py tool/production_inheritance.py tool/staging_inheritance.py tool/validate_handover_archive.py tool/verify_artifact.sh tool/verify_build_config.sh tool/verify_ipa.py"
# What does not exist yet: a missing one is a refusal (not a usage error, and never skipped). Empty since the delivery workflow exists (package 4 of step P9).
IMPLEMENTATION_PENDING=""
# What the promoted commit must have of the accepted staging delivery (the application: no documentation, no workflow, no authorization data). The list of the
# staging gate and the legacy workflow PLUS `assets`: pubspec.yaml declares `assets: - assets/`, so the files of that directory are bundled into the app and are
# application content. The staging gate and the legacy workflow do not compare it yet (FQ-07, STA-03 FW-DEFECT-08); they are not changed by this file.
CONTENT_PATHS="lib ios flutter_plugin pubspec.yaml pubspec.lock config/build android assets"

RE_SHA='^[0-9a-f]{40}$'
RE_VERSION='^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$'
RE_TEAM='^[A-Z0-9]{10}$'
RE_HEX64='^[0-9a-f]{64}$'
RE_DIGITS='^[0-9]{6,15}$'
RE_URL='^https://github\.com/CadenaBitcoin/signer_app/issues/(54|71)#issuecomment-[0-9]+$'
RECORD_PATH="config/release/authorization/production.record"
STAGING_RECORD_PATH="config/release/authorization/staging.record"
DEV_REF="refs/production-gate/development"
STG_REF="refs/production-gate/staging"

isexact() { # VALUE REGEX; whole-string match, a value with a line break never passes
  case "$1" in *$'\n'*|*$'\r'*) return 1 ;; esac
  [[ "$1" =~ $2 ]]
}

record=""; head=""; remote=""; bundle=""; team=""; tools=""; repo="."; print_expected=0; print_field=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --record) record="${2:-}"; shift 2 ;;
    --head) head="${2:-}"; shift 2 ;;
    --remote) remote="${2:-}"; shift 2 ;;
    --bundle-id) bundle="${2:-}"; shift 2 ;;
    --team-id) team="${2:-}"; shift 2 ;;
    --tools-root) tools="${2:-}"; shift 2 ;;
    --repo) repo="${2:-}"; shift 2 ;;
    --print-expected) print_expected=1; shift ;;
    --print-field) print_field="${2:-}"; shift 2 ;;
    *) echo "check_production_authorization.sh: unknown argument '$1'" >&2; exit 2 ;;
  esac
done

usage_err() { echo "check_production_authorization.sh: $1" >&2; exit 2; }
is_pending() { case " $IMPLEMENTATION_PENDING " in *" $1 "*) return 0 ;; esac; return 1; }
[ -n "$tools" ] && [ -d "$tools/tool" ] || usage_err "--tools-root must be a directory that holds tool/"
# What exists must be readable (the parser and the tools of the older gates); what is still pending is judged below, as a refusal.
for f in $WORKFLOW_FILE $TOOL_FILES; do
  is_pending "$f" && continue
  [ -r "$tools/$f" ] || usage_err "$tools/$f is not readable"
done
self="${BASH_SOURCE[0]}"
[ -r "$self" ] || usage_err "cannot read this script"
PARSER="$tools/tool/check_signing_authorization.sh"

blob() { git hash-object -- "$1"; }
blob_or_missing() { if [ -r "$1" ]; then blob "$1"; else printf 'MISSING'; fi; }
want_tool_blobs() { local f out=""; for f in $TOOL_FILES; do out="${out:+$out,}$f=$(blob_or_missing "$tools/$f")"; done; printf '%s' "$out"; }

if [ "$print_expected" -eq 1 ]; then
  echo "G2S-PRODUCTION-WORKFLOW-BLOB: $(blob_or_missing "$tools/$WORKFLOW_FILE")"
  echo "G2S-PRODUCTION-GATE-BLOB: $(blob "$self")"
  echo "G2S-PRODUCTION-TOOL-BLOBS: $(want_tool_blobs)"
  exit 0
fi

# One value of a record line, through the strict parser of the first gate (code blocks and comments hidden, exactly one line, LF only).
field_of() { # FILE KEY -> value on stdout, exit 1 when refused
  bash "$PARSER" --print-field "$2" --record "$1" --tools-root "$tools" 2>/dev/null
}

if [ -n "$print_field" ]; then
  isexact "$print_field" '^G2S-PRODUCTION-[A-Z0-9-]+$' || usage_err "--print-field needs a G2S-PRODUCTION-... key"
  [ -n "$record" ] && [ -r "$record" ] && [ ! -d "$record" ] || usage_err "--record must name a readable file"
  field_of "$record" "$print_field"
  exit $?
fi

[ -n "$record" ] && [ -r "$record" ] && [ ! -d "$record" ] || usage_err "--record must name a readable file"
isexact "$head" "$RE_SHA" || usage_err "--head must be 40 lower-case hex characters (the commit being delivered)"
[ -n "$remote" ] || usage_err "--remote must name the repository that holds the current production, staging and development (a URL or a path)"
isexact "$bundle" '^[A-Za-z0-9.-]+$' || usage_err "--bundle-id is missing or malformed"
isexact "$team" "$RE_TEAM" || usage_err "--team-id must be 10 upper-case letters or digits"
git -C "$repo" cat-file -e "$head^{commit}" 2>/dev/null || usage_err "--head is not a commit of --repo"

fail=0
no() { echo "NOT AUTHORIZED: $1"; fail=1; }
yes() { echo "ok: $1"; }

FIELD=""
getfield() { # KEY ; returns 1 when refused; value in FIELD
  FIELD="$(field_of "$record" "$1")" || { FIELD=""; no "$1 must appear exactly once at the start of a line outside code blocks and comments"; return 1; }
  return 0
}
expect() { # KEY EXPECTED
  getfield "$1" || return 0
  if [ "$FIELD" = "$2" ]; then yes "$1 = $2"; else no "$1 is '$FIELD', expected '$2'"; fi
}
shape() { # KEY REGEX DESCRIPTION
  getfield "$1" || return 0
  if isexact "$FIELD" "$2"; then yes "$1 is $3"; else no "$1 must be $3"; fi
}

# ---------------------------------------------------------------- the production identity: constants, never the record's say-so
[ "$bundle" = "$PRODUCTION_BUNDLE_ID" ] && yes "the workflow's bundle ID is the production bundle ID ($PRODUCTION_BUNDLE_ID)" \
  || no "the bundle ID passed by the workflow is '$bundle'; this gate authorizes only $PRODUCTION_BUNDLE_ID"
[ "$bundle" != "$STAGING_BUNDLE_ID" ] || no "the staging bundle ID can never be authorized by this gate"

# ---------------------------------------------------------------- the record on this commit
expect G2S-PRODUCTION-STATUS "AUTHORIZED"
expect G2S-PRODUCTION-OPERATION "$OPERATION"
expect G2S-PRODUCTION-BUNDLE-ID "$PRODUCTION_BUNDLE_ID"
expect G2S-PRODUCTION-TEAM-ID "$team"
if getfield G2S-PRODUCTION-APP-APPLE-ID; then
  if ! isexact "$FIELD" "$RE_DIGITS"; then no "G2S-PRODUCTION-APP-APPLE-ID must be the numeric Apple ID of the production App Store Connect application"
  elif [ "$FIELD" = "$STAGING_APP_APPLE_ID" ]; then no "G2S-PRODUCTION-APP-APPLE-ID is the STAGING application ($STAGING_APP_APPLE_ID); a production build can never be uploaded to it"
  elif [ "$FIELD" != "$PRODUCTION_APP_APPLE_ID" ]; then no "G2S-PRODUCTION-APP-APPLE-ID is '$FIELD', expected the production application $PRODUCTION_APP_APPLE_ID"
  else yes "G2S-PRODUCTION-APP-APPLE-ID is the production application ($FIELD)"; fi
fi
shape G2S-PRODUCTION-CERT-SHA256 "$RE_HEX64" "the recorded SHA-256 of the Apple Distribution certificate (64 lower-case hex characters)"
shape G2S-PRODUCTION-DLC-WALLET-SHA256 "$RE_HEX64" "a SHA-256 (64 lower-case hex characters)"
shape G2S-PRODUCTION-AUTHORIZATION "$RE_URL" "a comment on Issue #54 or #71 (https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-<digits>); existence and author are not checked here"
getfield G2S-PRODUCTION-ACCEPTED-STAGING-COMMIT && accepted="$FIELD" || accepted=""
if [ -n "$accepted" ] && ! isexact "$accepted" "$RE_SHA"; then no "G2S-PRODUCTION-ACCEPTED-STAGING-COMMIT must be the 40-character commit of the accepted staging delivery"; accepted=""; fi

# The implementation the authorization was given for: a change to any of it needs a new, reviewed authorization. What does not exist is refused below.
for f in $IMPLEMENTATION_PENDING; do
  [ -r "$tools/$f" ] || no "$f does not exist: the production delivery implementation is incomplete, so nothing can be bound to it and nothing could run the delivery"
done
if [ -r "$tools/$WORKFLOW_FILE" ]; then expect G2S-PRODUCTION-WORKFLOW-BLOB "$(blob "$tools/$WORKFLOW_FILE")"; else getfield G2S-PRODUCTION-WORKFLOW-BLOB >/dev/null; fi
expect G2S-PRODUCTION-GATE-BLOB "$(blob "$self")"
expect G2S-PRODUCTION-TOOL-BLOBS "$(want_tool_blobs)"

# ---------------------------------------------------------------- the acceptance (UNR-06, DEC-44) and the recovery statement (UNR-09, DEC-45)
# The functional acceptance of the staging delivery is a decision of its own, written BEFORE and apart from the authorization of the production delivery. Without a
# cited acceptance nothing is authorized (the default). The citation is a form here; its content is judged by tool/production_inheritance.py (see the header).
ACC=""; AUTHZ=""; REC=""
shape G2S-PRODUCTION-ACCEPTANCE "$RE_URL" "a comment on Issue #54 or #71 that records the CTO's acceptance of the staging delivery (existence, author and content are not checked here)"
ACC="$(field_of "$record" G2S-PRODUCTION-ACCEPTANCE)" || ACC=""
AUTHZ="$(field_of "$record" G2S-PRODUCTION-AUTHORIZATION)" || AUTHZ=""
if [ -n "$ACC" ] && [ -n "$AUTHZ" ]; then
  if [ "$ACC" = "$AUTHZ" ]; then no "G2S-PRODUCTION-ACCEPTANCE and G2S-PRODUCTION-AUTHORIZATION cite the same comment: the functional acceptance and the production delivery authorization are separate decisions"
  else yes "the acceptance and the authorization cite different comments (separate decisions)"; fi
fi
# The recovery line is optional. Present anywhere at the start of a line, it must satisfy the strict parser (exactly once, outside code blocks and comments): a hidden or
# repeated line refuses rather than being ignored.
if grep -q '^G2S-PRODUCTION-RECOVERY:' "$record" 2>/dev/null; then
  shape G2S-PRODUCTION-RECOVERY "$RE_URL" "a comment on Issue #54 or #71 that records that every earlier authorized attempt of this version did not deliver"
  REC="$(field_of "$record" G2S-PRODUCTION-RECOVERY)" || REC=""
  if [ -n "$REC" ] && { [ "$REC" = "$ACC" ] || [ "$REC" = "$AUTHZ" ]; }; then no "G2S-PRODUCTION-RECOVERY cites the same comment as the acceptance or the authorization: each is a decision of its own"; fi
fi

# ---------------------------------------------------------------- the version: INHERITED from the accepted staging delivery, nothing allocated
if getfield G2S-PRODUCTION-VERSION; then
  inherited="$FIELD"
  if ! isexact "$inherited" "$RE_VERSION"; then no "G2S-PRODUCTION-VERSION must be X.Y.Z+N (the version of the accepted staging delivery)"; inherited=""; fi
else
  inherited=""
fi
pub="$(git -C "$repo" show "$head:pubspec.yaml" 2>/dev/null | sed -n 's/^version:[[:space:]]*//p' | head -n1 | tr -d '[:space:]')"
if ! isexact "$pub" "$RE_VERSION"; then
  no "pubspec.yaml of $head has no valid version ('$pub')"
elif [ -n "$inherited" ]; then
  yes "pubspec.yaml of $head says $pub"
  pub_name="${pub%%+*}"; pub_build="${pub##*+}"; inh_name="${inherited%%+*}"; inh_build="${inherited##*+}"
  if [ "$pub_name" != "$inh_name" ]; then
    no "pubspec.yaml of $head is at version $pub_name, the inherited build is of $inh_name: a staging delivery of another version is not inherited"
  elif [ "${#pub_build}" -gt 12 ] || [ "${#inh_build}" -gt 12 ]; then
    no "a build number has more than 12 digits"
  elif [ "$((10#$pub_build))" -gt "$((10#$inh_build))" ]; then
    no "pubspec.yaml of $head declares build $pub_build, above the inherited build $inh_build: the numbers of a version are never lowered"
  else
    yes "the inherited version $inherited has the version name of pubspec.yaml and a build number that is not below its floor ($pub_build)"
  fi
fi

# ---------------------------------------------------------------- the live state, read now from the remote
tip="$(git -C "$repo" ls-remote "$remote" refs/heads/production 2>/dev/null | awk '$2 == "refs/heads/production" { print $1 }')"
live="$(mktemp "${TMPDIR:-/tmp}/production-live-record.XXXXXX")"; stgrec="$(mktemp "${TMPDIR:-/tmp}/production-accepted-staging-record.XXXXXX")"
trap 'rm -f "$live" "$stgrec"' EXIT
if git -C "$repo" fetch --quiet --no-tags "$remote" "+refs/heads/development:$DEV_REF" 2>/dev/null; then
  if git -C "$repo" show "$DEV_REF:$RECORD_PATH" > "$live" 2>/dev/null; then
    if live_status="$(field_of "$live" G2S-PRODUCTION-STATUS)"; then
      if [ "$live_status" = "AUTHORIZED" ]; then yes "the record on the current tip of development still says AUTHORIZED"
      else no "the record on the current tip of development says '$live_status': the authorization was withdrawn there"; fi
    else
      no "the record on the current tip of development has no single G2S-PRODUCTION-STATUS line: nothing is authorized"
    fi
  else
    no "development has no $RECORD_PATH: nothing is authorized"
  fi
else
  no "the current tip of development could not be read from the remote; signing stays refused"
fi

# ---------------------------------------------------------------- the target: the current tip of production
if ! isexact "$tip" "$RE_SHA"; then no "the current tip of production could not be read from the remote; signing stays refused"
elif [ "$head" = "$tip" ]; then yes "$head is the current tip of production"
else no "$head is not the current tip of production ($tip): a re-run of an old run, or a newer promotion, cannot deliver"; fi

# ---------------------------------------------------------------- the source: a reviewed merge of staging, identical to the accepted staging delivery
parents="$(git -C "$repo" cat-file commit "$head" | awk '/^$/ { h = 1 } !h && /^parent / { n++ } END { print n + 0 }')"
if [ "$parents" -eq 2 ]; then
  yes "$head is a merge commit (two parents), the only thing the branch rules let into production"
  p2="$(git -C "$repo" cat-file commit "$head" | awk '/^$/ { h = 1 } !h && /^parent / { n++; if (n == 2) print $2 }')"
  if git -C "$repo" fetch --quiet --no-tags "$remote" "+refs/heads/staging:$STG_REF" 2>/dev/null && git -C "$repo" rev-parse --verify --quiet "$STG_REF^{commit}" >/dev/null; then
    if git -C "$repo" merge-base --is-ancestor "$p2" "$STG_REF" 2>/dev/null; then yes "the merged side $p2 is part of the current staging"
    else no "the merged side $p2 is not an ancestor of the current staging: this promotion did not come from staging"; fi
    # A promotion is a merge commit that production alone owns. A commit that staging already contains is a staging merge commit that production was
    # fast-forwarded to: it has two parents too, but it is no reviewed promotion into production.
    if git -C "$repo" merge-base --is-ancestor "$head" "$STG_REF" 2>/dev/null; then no "$head is already part of staging: production was fast-forwarded to a staging commit, which is no promotion merge"
    else yes "$head is a merge commit that staging does not contain (a promotion into production)"; fi
  else
    no "staging could not be fetched: the origin of the merged side cannot be shown"
  fi
  # shellcheck disable=SC2086
  if git -C "$repo" diff --quiet "$p2" "$head" -- $CONTENT_PATHS 2>/dev/null; then yes "the application content of $head equals that of the merged staging side $p2"
  else no "the application content of $head differs from the merged staging side $p2 ($CONTENT_PATHS): the merge added or changed application content"; fi

  # The accepted staging delivery: ONE commit that the record names. It must be a promotion into staging that the merged side contains, and the content
  # of the promoted commit must be identical to it (DP-02, option A).
  if [ -n "$accepted" ]; then
    if ! git -C "$repo" cat-file -e "$accepted^{commit}" 2>/dev/null; then
      no "the accepted staging commit $accepted is not a commit of this repository"
    else
      ap="$(git -C "$repo" cat-file commit "$accepted" | awk '/^$/ { h = 1 } !h && /^parent / { n++ } END { print n + 0 }')"
      if [ "$ap" -ne 2 ]; then no "the accepted staging commit $accepted has $ap parent(s); a staging delivery runs on a promotion merge commit with exactly two"
      else
        # The first-parent history is read COMPLETELY into a variable and searched there, never through `git rev-list | grep -q`: under pipefail, grep -q leaves at the
        # first match, git is then killed by SIGPIPE while it is still writing and the pipeline fails although the commit IS in the history (run 46541091936). A history
        # that git cannot produce, or an empty one, refuses (fail closed); the match is on a whole line, so only the exact 40-character commit counts.
        fp="$(git -C "$repo" rev-list --first-parent "$p2" 2>/dev/null)"; fprc=$?
        if [ "$fprc" -ne 0 ] || [ -z "$fp" ]; then no "the first-parent history of the merged staging side $p2 could not be read (git exit $fprc): signing stays refused"
        elif case $'\n'"$fp"$'\n' in *$'\n'"$accepted"$'\n'*) true ;; *) false ;; esac; then
          yes "the accepted staging commit $accepted is a promotion on the history of the merged staging side"
        else no "the accepted staging commit $accepted is not a promotion on the first-parent history of the merged staging side $p2"; fi
      fi
      # shellcheck disable=SC2086
      if git -C "$repo" diff --quiet "$accepted" "$head" -- $CONTENT_PATHS 2>/dev/null; then yes "the application content of $head is IDENTICAL to that of the accepted staging delivery $accepted (DP-02, option A)"
      else no "the application content of $head differs from the accepted staging delivery $accepted ($CONTENT_PATHS): only identical content is promoted"; fi
      # The release identity of that delivery: the staging record the delivery ran on, read from the accepted commit itself (git only).
      if git -C "$repo" show "$accepted:$STAGING_RECORD_PATH" > "$stgrec" 2>/dev/null; then
        sst="$(field_of "$stgrec" G2S-STAGING-STATUS || true)"; sver="$(field_of "$stgrec" G2S-STAGING-VERSION || true)"; sbun="$(field_of "$stgrec" G2S-STAGING-BUNDLE-ID || true)"
        if [ "$sst" = "AUTHORIZED" ] && [ "$sbun" = "$STAGING_BUNDLE_ID" ]; then yes "the staging record of the accepted delivery was AUTHORIZED for the staging application"
        else no "the staging record of the accepted staging commit is '${sst:-missing}' for '${sbun:-no bundle}': it was not an authorized staging delivery"; fi
        if [ -n "$inherited" ] && [ "$sver" = "$inherited" ]; then yes "the accepted staging delivery carried the version $inherited that is inherited"
        elif [ -n "$inherited" ]; then no "the accepted staging delivery carried '${sver:-no version}', not the inherited version $inherited"; fi
      else
        no "the accepted staging commit $accepted has no $STAGING_RECORD_PATH: it is not a staging delivery"
      fi
    fi
  fi
else
  no "$head has $parents parent(s); a promotion into production is a merge commit with exactly two"
fi

if [ "$fail" -eq 0 ]; then
  echo "AUTHORIZED: automatic iOS production delivery of $inherited (inherited from the accepted staging delivery $accepted): ONE signing, verification and upload of the SAME verified IPA to the production application (no tester assignment, no App Review, no release)"
  exit 0
fi
echo "Signing stays refused. The CTO's written decision and a merged, reviewed record pull request set the lines of config/release/authorization/production.record (docs/70-state/production-baseline.adoc)."
exit 1
