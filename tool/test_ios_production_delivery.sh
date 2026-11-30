#!/usr/bin/env bash
# Static tests of the automatic iOS PRODUCTION delivery: .github/workflows/ios-production-delivery.yml (Issues #54 and #171, step P9; PRD-16: it replaces the manual hosted-signing
# workflow). They READ files; they run nothing on macOS, contact no Apple service and start nothing on GitHub.
#
#   tool/test_ios_production_delivery.sh
#
# What they protect: the workflow starts only for a push to `production`; it can handle only the PRODUCTION identity; it signs and uploads only after the
# production gate; the two steps that hold the Apple key stay small, isolated and cleaned up; and every step that holds a secret or judges the IPA is the
# SAME TEXT as the staging delivery's, which in turn is the text of the retired manual hosted-signing workflow that signed and uploaded a real IPA (run 45221165334),
# apart from a short, listed set of re-pointings. The export is a normal App Store Connect distribution, never TestFlight Internal Only. Exit 0 only if every check passes.
# (No `grep -q` at the end of a pipeline: under pipefail an early-closed pipe is a SIGPIPE failure.)
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
wf="${PRODUCTION_DELIVERY_WORKFLOW:-$root/.github/workflows/ios-production-delivery.yml}"
stg="$root/.github/workflows/ios-staging-delivery.yml"
pass=0; failed=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { failed=$((failed + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || echo "     $2"; }
chk() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1" "${3:-}"; fi; }

[ -f "$wf" ] || { echo "FAIL the workflow file is missing: $wf"; exit 1; }
[ -f "$stg" ] || { echo "FAIL the staging delivery workflow is missing: $stg"; exit 1; }
code="$(grep -vE '^[[:space:]]*#' "$wf")"
jobs="$(printf '%s\n' "$code" | sed -n '/^jobs:/,$p')"
job_text() { printf '%s\n' "$jobs" | awk -v j="$1" '$0 ~ "^  "j":$" {f=1; next} /^  [a-z][a-z-]*:$/ {f=0} f'; }
step_of() { printf '%s\n' "$1" | awk -v n="$2" '/^      - name:/ {f = (index($0, n) > 0)} f'; }
authorize="$(job_text authorize)"; inherit="$(job_text inherit)"; build="$(job_text build)"; sign="$(job_text sign)"

echo "== shape, triggers, permissions"
[ -n "$authorize" ] && [ -n "$inherit" ] && [ -n "$build" ] && [ -n "$sign" ] && [ "$(printf '%s\n' "$jobs" | grep -cE '^  [a-z][a-z-]*:$')" -eq 4 ]; chk "exactly the jobs authorize, inherit, build and sign" $?
triggers="$(printf '%s\n' "$code" | sed -n '/^on:/,/^permissions:/p' | grep -E '^  [a-z_]+:' | tr -d ' :' | tr '\n' ' ')"
[ "$triggers" = "push " ]; chk "starts only on push (found: $triggers)" $?
branches="$(printf '%s\n' "$code" | sed -n '/^on:/,/^permissions:/p' | grep -E '^    branches:' | tr -d ' ')"
[ "$branches" = "branches:[production]" ]; chk "and only for the branch staging (found: $branches)" $?
! printf '%s\n' "$code" | grep -E 'workflow_dispatch|pull_request|workflow_run|schedule:|repository_dispatch|workflow_call|tags:|paths:|paths-ignore:' >/dev/null; chk "no manual, pull-request, scheduled, reusable, tag or path trigger" $?
perm="$(printf '%s\n' "$code" | sed -n '/^permissions:/,/^concurrency:/p' | grep -E '^  [a-z-]+:' | tr -d ' ' | tr '\n' ' ')"
[ "$perm" = "contents:read " ]; chk "the workflow permissions are exactly contents: read (found: $perm)" $?
! printf '%s\n' "$code" | grep -E '^[[:space:]]+(permissions:|id-token|contents: write|actions: write|packages:|pull-requests:|issues:|checks:|statuses:|deployments:)' | grep -v '^permissions:' >/dev/null; chk "no job widens the permissions and the OIDC token is never requested" $?
printf '%s\n' "$code" | grep -E '^  group: ios-production-delivery$' >/dev/null && printf '%s\n' "$code" | grep -E '^  cancel-in-progress: false$' >/dev/null; chk "one run at a time, never cancelled mid-signing" $?
for j in build sign; do
  t="$(job_text $j)"
  printf '%s\n' "$t" | grep -E '^    runs-on: macos-15$' >/dev/null; chk "job $j runs on macos-15 (not macos-latest)" $?
  printf '%s\n' "$t" | grep -E '^    timeout-minutes: [0-9]+$' >/dev/null; chk "job $j has a timeout" $?
done
printf '%s\n' "$authorize" | grep -E '^    runs-on: ubuntu-latest$' >/dev/null && printf '%s\n' "$authorize" | grep -E '^    timeout-minutes: [0-9]+$' >/dev/null; chk "job authorize runs on a hosted Linux runner with a timeout" $?
! printf '%s\n' "$code" | grep -E 'runs-on:.*self-hosted' >/dev/null; chk "no self-hosted runner (public repository)" $?
bad_uses="$(printf '%s\n' "$code" | grep -E '^[[:space:]]*-?[[:space:]]*uses:' | grep -vE '@[0-9a-f]{40}( |$)' || true)"
[ -z "$bad_uses" ]; chk "every action is pinned to a full commit SHA" $?
! printf '%s\n' "$code" | grep -E '\$\{\{[[:space:]]*(inputs|github\.event)' >/dev/null; chk "no input and no event payload field is used (nothing can name a version, bundle, application or commit)" $?
! printf '%s\n' "$code" | grep -E 'github\.head_ref|github\.ref_name|github\.actor|github\.event_name' | grep -E '\$\{\{' >/dev/null; chk "no attacker-influenced context value reaches the shell through an expression" $?
! printf '%s\n' "$code" | grep -E -- '--build-name|--build-number' >/dev/null; chk "no version override of any kind" $?
! printf '%s\n' "$code" | grep -E 'continue-on-error' >/dev/null; chk "no continue-on-error anywhere" $?

echo "== the production identity, and no staging"
printf '%s\n' "$code" | grep -E '^  BUILD_ENV: production$' >/dev/null && printf '%s\n' "$code" | grep -E '^  BUILD_CONFIG_FILE: config/build/production\.json$' >/dev/null; chk "the build environment is production and the configuration file config/build/production.json" $?
printf '%s\n' "$code" | grep -E '^  BUNDLE_ID: com\.app\.cadenabitcoin$' >/dev/null && printf '%s\n' "$code" | grep -E '^  DISPLAY_NAME: Cadena Bitcoin$' >/dev/null; chk "the bundle ID is com.app.cadenabitcoin.staging and the display name Cadena Signer STAGING" $?
printf '%s\n' "$code" | grep -E '^  TEAM_ID: D65458CPDP$' >/dev/null; chk "the team is the committed one (D65458CPDP)" $?
! printf '%s\n' "$code" | grep -E 'com\.app\.cadenabitcoin\.staging' >/dev/null; chk "the staging bundle ID com.app.cadenabitcoin.staging appears nowhere" $?
! printf '%s\n' "$code" | grep -E 'staging\.json|--flavor staging|verify_ipa\.py verify staging|6839776198|APP_ENV=staging|BUILD_ENV: staging|ios-hosted-signing-stg|G2S-STAGING' >/dev/null; chk "no staging configuration, flavor, verifier mode, environment, record key or Apple application appears" $?
! printf '%s\n' "$code" | grep -E '^  APP_APPLE_ID:' >/dev/null; chk "the App Store Connect application is not a constant of the workflow (it comes from the record, and the gate refuses the production one)" $?
printf '%s\n' "$build" | grep -F -- 'flutter build ipa --release --no-codesign --flavor "$BUILD_ENV" --dart-define-from-file="$BUILD_CONFIG_FILE"' >/dev/null; chk "the one compile is flutter build ipa --release --no-codesign with the production flavor and the proging configuration file" $?
[ "$(printf '%s\n' "$code" | grep -cE '^[[:space:]]+flutter build ')" -eq 1 ]; chk "and it is the only flutter build in the workflow" $?
printf '%s\n' "$sign" | grep -E 'verify_ipa\.py.* verify production' >/dev/null && printf '%s\n' "$sign" | grep -F -- '--expect-cert-sha256 "$pin"' >/dev/null && printf '%s\n' "$sign" | grep -F -- '--forbid-entitlement aps-environment' >/dev/null && printf '%s\n' "$sign" | grep -E 'verify_ipa\.py.* certificate' >/dev/null && printf '%s\n' "$sign" | grep -E 'verify_ipa\.py compare' >/dev/null; chk "the IPA is verified in staging mode, pinned on the recorded certificate, no push entitlement, and compared with the archive (V3, V7, V8)" $?
printf '%s\n' "$sign" | grep -F -- '--unsigned-app "$BASELINE_APP"' >/dev/null && printf '%s\n' "$sign" | grep -F -- '--repo "$VERIFIER_REPO"' >/dev/null; chk "V8 compares with the archive that was exported (no second compile); the verifier's repository view is the assembled one" $?
printf '%s\n' "$sign" | grep -F 'verify_build_config.sh check-binary "$BUILD_ENV"' >/dev/null; chk "V6 checks the staging URL is in the app and the production URL is not" $?
printf '%s\n' "$sign" | grep -F 'CFBundleDisplayName' >/dev/null && printf '%s\n' "$sign" | grep -F '[ "$name" = "$DISPLAY_NAME" ]' >/dev/null && printf '%s\n' "$sign" | grep -F '[ "$bid" = "$BUNDLE_ID" ]' >/dev/null; chk "V1 checks the signed IPA's bundle ID and display name against the staging identity" $?
printf '%s\n' "$sign" | grep -F 'application-identifier=$TEAM_ID.$BUNDLE_ID' >/dev/null; chk "V4 checks the profile is the staging bundle's, for the team" $?

echo "== the authorization"
printf '%s\n' "$authorize" | grep -F 'check_production_authorization.sh' >/dev/null && printf '%s\n' "$authorize" | grep -F -- '--bundle-id "$BUNDLE_ID" --team-id "$TEAM_ID"' >/dev/null && printf '%s\n' "$authorize" | grep -F -- '--remote "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY.git"' >/dev/null; chk "the authorize job runs the staging gate against the repository's own remote, with the workflow's constants" $?
printf '%s\n' "$authorize" | grep -F '"$GITHUB_REF" != "refs/heads/production"' >/dev/null && printf '%s\n' "$authorize" | grep -F '"$GITHUB_EVENT_NAME" != "push"' >/dev/null; chk "the authorize job refuses any ref but refs/heads/production and any event but push" $?
printf '%s\n' "$authorize" | grep -E '^          fetch-depth: 0$' >/dev/null; chk "the authorize job has the full history (the gate shows where the merged side came from)" $?
printf '%s\n' "$authorize" | grep -F 'if [ "$authorized" != true ]; then' >/dev/null && printf '%s\n' "$authorize" | grep -E '^            exit 1$' >/dev/null; chk "an unauthorized promotion makes the run FAIL (visibly red), never a silent green" $?
printf '%s\n' "$authorize" | grep -F 'upload_authorized: ${{ steps.gate.outputs.upload_authorized }}' >/dev/null && printf '%s\n' "$authorize" | grep -F -- '--print-field G2S-PRODUCTION-OPERATION' >/dev/null && printf '%s\n' "$authorize" | grep -F '[ "$op" = "sign-verify-and-upload" ] && upload_authorized=true' >/dev/null; chk "the upload is authorized only when the record names the operation sign-verify-and-upload" $?
printf '%s\n' "$build" | grep -E '^    needs: \[authorize, inherit\]$' >/dev/null && printf '%s\n' "$inherit" | grep -E '^    needs: \[authorize\]$' >/dev/null && printf '%s\n' "$inherit" | grep -E "^    if: needs\.authorize\.outputs\.authorized == 'true'$" >/dev/null; chk "the inherit job runs only after the authorize job said yes, and the build job only after both passed" $?
printf '%s\n' "$sign" | grep -E "^    if: needs\.authorize\.outputs\.authorized == 'true'$" >/dev/null && printf '%s\n' "$sign" | grep -E '^    needs: \[authorize, inherit, build\]$' >/dev/null; chk "the signing job runs only when the authorize job said yes, after the inheritance check and the build" $?
! printf '%s\n' "$authorize" "$build" | grep 'secrets\.' >/dev/null; chk "the authorize and build jobs have no secret" $?
printf '%s\n' "$build" | grep -E '^    environment:' >/dev/null && bad_env=1 || bad_env=0; [ "$bad_env" -eq 0 ]; chk "the build job (third-party code) has no environment" $?
l_gate="$(printf '%s\n' "$sign" | grep -n 'check_production_authorization.sh' | head -1 | cut -d: -f1)"
l_sec="$(printf '%s\n' "$sign" | grep -n 'secrets\.' | head -1 | cut -d: -f1)"
[ -n "$l_gate" ] && [ -n "$l_sec" ] && [ "$l_gate" -lt "$l_sec" ]; chk "the authorization is re-checked before the first secret reference" $?
printf '%s\n' "$sign" | grep -F -- '--head "$GITHUB_SHA"' >/dev/null && printf '%s\n' "$sign" | grep -F -- '--tools-root tools --repo tools' >/dev/null; chk "the signing job's gate checks the commit it runs on, with the full-history checkout of its own tools" $?
printf '%s\n' "$sign" | grep -F 'G2S-PRODUCTION-CERT-SHA256' >/dev/null && printf '%s\n' "$sign" | grep -F 'echo "EXPECTED_CERT_SHA256=$pin" >> "$GITHUB_ENV"' >/dev/null; chk "the certificate pin is the RECORDED fingerprint, set before any signing (never discovered at run time)" $?
printf '%s\n' "$sign" | grep -F 'G2S-PRODUCTION-APP-APPLE-ID' >/dev/null && printf '%s\n' "$sign" | grep -F 'echo "APP_APPLE_ID=$app_apple_id" >> "$GITHUB_ENV"' >/dev/null; chk "the Apple application the IPA goes to is read from the record, immediately before the upload" $?
printf '%s\n' "$sign" | grep -F 'name: Enforce the authorized dlc_wallet framework hash (no secret yet)' >/dev/null && printf '%s\n' "$sign" | grep -F -- '--print-field G2S-PRODUCTION-DLC-WALLET-SHA256' >/dev/null && printf '%s\n' "$sign" | grep -F '[ "$actual" != "$authorized" ]' >/dev/null; chk "the native crypto library's framework must equal the recorded hash, before Xcode and before any secret" $?
l_dlc="$(printf '%s\n' "$sign" | grep -n 'Enforce the authorized dlc_wallet framework hash' | head -1 | cut -d: -f1)"
[ -n "$l_dlc" ] && [ -n "$l_sec" ] && [ "$l_dlc" -lt "$l_sec" ]; chk "(and that step is before the first secret reference)" $?

echo "== the secrets: three, two steps, one job, one environment"
nsec="$(printf '%s\n' "$code" | grep -c 'secrets\.')"
[ "$nsec" -eq 6 ]; chk "exactly six secret references: three in the export step and the same three in the upload step (found $nsec)" $?
names="$(printf '%s\n' "$code" | grep -o 'secrets\.[A-Z0-9_]*' | sort | tr '\n' ' ')"
[ "$names" = "secrets.APPLE_API_ISSUER_ID secrets.APPLE_API_ISSUER_ID secrets.APPLE_API_KEY_ID secrets.APPLE_API_KEY_ID secrets.APPLE_API_KEY_P8 secrets.APPLE_API_KEY_P8 " ]; chk "they are APPLE_API_KEY_P8, APPLE_API_KEY_ID and APPLE_API_ISSUER_ID, each twice" $?
! printf '%s\n' "$code" | grep -E 'secrets:[[:space:]]*inherit|\$\{\{[[:space:]]*secrets[[:space:]]*\}\}|toJSON\(secrets' >/dev/null; chk "secrets are never passed wholesale" $?
printf '%s\n' "$sign" | grep -E '^    environment: ios-hosted-signing$' >/dev/null && [ "$(printf '%s\n' "$code" | grep -c 'environment:')" -eq 1 ]; chk "the signing job is the only job with an environment, and it is ios-hosted-signing" $?
step_name='Export and sign with the cloud-managed Distribution certificate (the only step with secrets)'
secret_step="$(printf '%s\n' "$sign" | awk -v n="      - name: $step_name" '$0==n {f=1; print; next} /^      - name:/ {f=0} f')"
[ -n "$secret_step" ] && [ "$(printf '%s\n' "$secret_step" | grep -c 'secrets\.')" -eq 3 ]; chk "the export step exists and holds all three secrets at step level" $?
up_step="$(step_of "$sign" 'Validate and upload the verified IPA')"
[ "$(printf '%s\n' "$up_step" | grep -c 'secrets\.')" -eq 3 ]; chk "the upload step holds the other three" $?
! printf '%s\n' "$code" | grep -E 'set -[a-z]*x|xtrace|ACTIONS_STEP_DEBUG|ACTIONS_RUNNER_DEBUG' >/dev/null; chk "nothing traces (no set -x, xtrace or debug logging)" $?
! printf '%s\n' "$code" | grep -E 'printenv|^[[:space:]]*env[[:space:]]*(\||$)|^[[:space:]]*set[[:space:]]*\|' >/dev/null; chk "nothing dumps the environment" $?
! printf '%s\n' "$sign" | grep -E '(^|[;&|(])[[:space:]]*(flutter|dart|pod|gem|bundle|npm|yarn|pip3?|brew|gradle|gradlew|cargo|make|swift|fastlane)[[:space:]]' >/dev/null; chk "the signing job runs no build tool, package manager or dependency installer" $?
xb="$(printf '%s\n' "$sign" | grep -oE 'xcodebuild -[A-Za-z]+' | sort -u | tr '\n' ',')"
[ "$xb" = "xcodebuild -exportArchive,xcodebuild -version," ]; chk "the only xcodebuild commands of the signing job are -exportArchive and -version (found: $xb)" $?
! printf '%s\n' "$sign" | grep -E 'security (import|create-keychain|unlock-keychain|set-key-partition|default-keychain|list-keychains|add-trusted-cert)|\.p12|import-certificate|pkcs12|codesign (-s|--sign|-f|--force)' >/dev/null; chk "no keychain, .p12, certificate import or codesign signing (cloud-managed certificate only)" $?
! printf '%s\n' "$sign" | grep -E 'approved/tool|bash approved|python3? .*approved/|cd approved' >/dev/null; chk "no script of the promotion commit's checkout is executed in the signing job" $?

echo "== nothing is uploaded except through the gated steps"
up_names=('Probe Apple' 'Re-check the upload authorization' 'Validate and upload the verified IPA')
rest="$(printf '%s\n' "$code" | awk -v a="${up_names[0]}" -v b="${up_names[1]}" -v c="${up_names[2]}" '/^      - name:/ { skip = (index($0, a) > 0 || index($0, b) > 0 || index($0, c) > 0) } !skip')"
! printf '%s\n' "$rest" | grep -iE 'altool|iTMSTransporter|Transporter\.app|--upload|upload-app|upload-package|validate-app|api\.appstoreconnect|appstoreconnect\.apple|reviewSubmissions|betaAppReview|submitForReview|fastlane|pilot|(^|[^A-Za-z])deliver([^A-Za-z]|$)' >/dev/null; chk "outside the three upload steps nothing names Apple's upload tool or any App Store Connect, TestFlight or review route" $?
! printf '%s\n' "$code" | grep -iE 'iTMSTransporter|Transporter\.app|api\.appstoreconnect|appstoreconnect\.apple|reviewSubmissions|betaAppReview|submitForReview|fastlane|pilot|(^|[^A-Za-z])deliver([^A-Za-z]|$)|<string>upload</string>|destination.*upload' >/dev/null; chk "nowhere: no Transporter, no App Store Connect API, no tester or review call, no export destination upload" $?
probe_step="$(step_of "$sign" 'Probe Apple')"; pre_step="$(step_of "$sign" 'Re-check the upload authorization')"
[ "$(printf '%s\n' "$sign" | grep -cE '^      - name: (Probe Apple|Re-check the upload authorization|Validate and upload the verified IPA)')" -eq 3 ]; chk "the signing job has exactly the three upload steps" $?
for s in "$probe_step" "$pre_step" "$up_step"; do printf '%s\n' "$s" | grep -E "^        if: needs\.authorize\.outputs\.upload_authorized == 'true'$" >/dev/null || { bad_if=1; }; done; [ "${bad_if:-0}" -eq 0 ]; chk "each runs only when the authorize job said the upload is authorized" $?
! printf '%s\n%s\n%s\n' "$probe_step" "$pre_step" "$up_step" | grep -E 'always\(\)|failure\(\)|cancelled\(\)|success\(\) *\|\|' >/dev/null; chk "none of them can run after a failed step (no always(), failure(), cancelled())" $?
! printf '%s\n%s\n' "$probe_step" "$pre_step" | grep -E 'secrets\.|APPLE_API|\.p8|keychain' >/dev/null; chk "the probe and the pre-check hold no secret and touch no key" $?
[ "$(printf '%s\n' "$up_step" | grep -c -- '--upload-package')" -eq 1 ] && [ "$(printf '%s\n' "$code" | grep -c 'altool')" -eq "$(printf '%s\n' "$probe_step" "$up_step" | grep -c 'altool')" ]; chk "the upload command appears once, and altool is named only in the probe and the upload step" $?
l_pre="$(printf '%s\n' "$sign" | grep -n 'Re-check the upload authorization' | head -1 | cut -d: -f1)"; l_up="$(printf '%s\n' "$sign" | grep -n 'Validate and upload the verified IPA' | head -1 | cut -d: -f1)"; l_v9="$(printf '%s\n' "$sign" | grep -n 'Native library identity' | head -1 | cut -d: -f1)"
[ -n "$l_pre" ] && [ -n "$l_up" ] && [ -n "$l_v9" ] && [ "$l_v9" -lt "$l_pre" ] && [ "$l_pre" -lt "$l_up" ]; chk "the verifications V1 to V9 come before the pre-check, and the pre-check before the upload" $?
printf '%s\n' "$up_step" | grep -F -- '--apple-id "$APP_APPLE_ID"' >/dev/null && printf '%s\n' "$up_step" | grep -F -- '--bundle-id "$UPLOAD_BUNDLE_ID"' >/dev/null; chk "the upload names the application from the record and the bundle ID read from the verified IPA" $?

echo "== traceability and failure handling"
printf '%s\n' "$sign" | grep -F 'name: Record the delivery' >/dev/null && printf '%s\n' "$sign" | grep -F 'evidence/delivery-record.txt' >/dev/null && printf '%s\n' "$sign" | grep -F 'delivery_uuid=' >/dev/null && printf '%s\n' "$sign" | grep -F 'promotion_commit=$GITHUB_SHA' >/dev/null; chk "a delivery record ties the promotion commit to version, build, IPA digest and Apple's delivery identifier" $?
step_of "$sign" 'Record the delivery' | grep -E '^        if: always\(\)$' >/dev/null; chk "and it is written even when the delivery failed" $?
! step_of "$sign" 'Record the delivery' | grep -E 'secrets\.|APPLE_API|\.p8' >/dev/null; chk "(it holds no secret)" $?
kstep="$(step_of "$sign" 'Check that the key file is gone')"; k2="$(step_of "$sign" 'Check again that no key file remains')"
printf '%s\n' "$kstep" | grep -E '^        if: always\(\)$' >/dev/null && printf '%s\n' "$k2" | grep -E '^        if: always\(\)$' >/dev/null; chk "steps that run even after a failure check that no key file remains (after the export and after the upload)" $?
printf '%s\n' "$sign" | grep -E 'name: Upload the text evidence' >/dev/null && step_of "$sign" 'Upload the text evidence' | grep -E '^        if: always\(\)$' >/dev/null && step_of "$sign" 'Upload the text evidence' | grep -E '^          retention-days: 30$' >/dev/null; chk "the text evidence is kept for 30 days even after a failure" $?
step_of "$build" 'Upload the unsigned archive' | grep -E '^          retention-days: 1$' >/dev/null; chk "the unsigned hand-over archive is kept for one day only" $?
printf '%s\n' "$sign" | grep -F 'grep -rlE '"'"'PRIVATE KEY|BEGIN PKCS7' >/dev/null; chk "the evidence is scanned for key, profile and token material before it is uploaded" $?
up_paths="$(printf '%s\n' "$code" | awk '/^      - name:/ {u = 0} /actions\/upload-artifact@/ {u = 1} u && /^          path:/ {print $2}' | sort | tr '\n' ' ')"
[ "$up_paths" = "evidence/ evidence/ handover/Runner.xcarchive.tar inheritance/ " ]; chk "the only artifact paths are the text evidence (three times: build, delivery, inheritance) and the one-day unsigned archive: no IPA, key, profile or APK (found: $up_paths)" $?


echo "== parity with the staging delivery (steps that hold a secret or judge the IPA are the same text, apart from a listed set of re-pointings)"
# The production text, with every production name turned into its staging counterpart, must equal the staging step. A step that is NOT listed below is not compared.
norm_prod() { # FILE JOB FRAGMENT -> comment-free step text of the production workflow, in the staging form
  local file="$1" job="$2" frag="$3" t
  t="$(grep -vE '^[[:space:]]*#' "$file" | sed -n '/^jobs:/,$p' | awk -v j="$job" '$0 ~ "^  "j":$" {f=1; next} /^  [a-z][a-z-]*:$/ {f=0} f')"
  step_of "$t" "$frag" | sed \
    -e 's/ios-hosted-signing is missing (docs\/IOS_HOSTED_SIGNING\.md section 4)/ios-hosted-signing-stg is missing (docs\/IOS_STAGING_DELIVERY.md section 5)/' \
    -e 's/ios-production-/ios-staging-/g' \
    -e 's/check_production_authorization\.sh/check_staging_authorization.sh/g; s/G2S-PRODUCTION-/G2S-STAGING-/g; s/production\.record/staging.record/g' \
    -e 's/refs\/heads\/production/refs\/heads\/staging/g; s/Production delivery/Staging delivery/g; s/production record/staging record/g; s/production-record pull request/staging-record pull request/g' \
    -e 's/in the staging record (G2S-STAGING-CERT-SHA256)/in the staging release record (G2S-STAGING-CERT-SHA256)/' \
    -e 's/production application/staging application/g' \
    -e 's/verify production /verify staging /' \
    -e 's/the production backend URL at least once and the staging URL never/the staging backend URL at least once and the production URL never/' \
    -e 's/1\.0\.5+10005005/1.0.5+10005004/'
}
norm_step() { # FILE JOB FRAGMENT -> comment-free step text, unchanged
  local file="$1" job="$2" frag="$3" t
  t="$(grep -vE '^[[:space:]]*#' "$file" | sed -n '/^jobs:/,$p' | awk -v j="$job" '$0 ~ "^  "j":$" {f=1; next} /^  [a-z][a-z-]*:$/ {f=0} f')"
  step_of "$t" "$frag"
}
same() { # JOB FRAGMENT DESCRIPTION
  local a b
  a="$(norm_prod "$wf" "$1" "$2")"; b="$(norm_step "$stg" "$1" "$2")"
  if [ -n "$a" ] && [ "$a" = "$b" ]; then ok "identical to the staging delivery: $3"; else bad "identical to the staging delivery: $3" "$(diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | head -n 6)"; fi
}
same sign 'Validate the run' "the run validation (apart from the branch)"
same sign 'Re-check the authorization' "the authorization re-check before any secret (apart from the gate and the record)"
same sign 'Check that the approved checkout is the promotion commit' "the check of the approved checkout"
same sign "Assemble the verifier" "the verifier's repository view (with the inherited build number)"
same sign 'Download the inheritance evidence' "the evidence download"
same sign 'Download the unsigned archive' "the hand-over download"
same sign 'Check the archive digest' "the hand-over validation, before and after extraction"
same sign 'Enforce the authorized dlc_wallet' "the native-framework hash enforcement (apart from the record and its key)"
same sign 'Select Xcode 26.3' "the Xcode selection (sign)"
same sign 'Record the signing material' "the signing-material record"
same sign 'Probe Apple' "the probe of Apple's upload tool"
same sign 'Export and sign with the cloud-managed' "the export step (the first step with the key)"
same sign 'Check that the key file is gone' "the key-file check after the export"
same sign 'Unpack the exported IPA' "V1 (identity and version of the signed IPA)"
same sign 'Signature seals' "V2 and V3 (seals, certificate identity, fingerprint, pin)"
same sign 'Embedded profile and entitlements' "V4 and V5 (profile and entitlements)"
same sign 'Environment inside the app' "V6 (environment strings, apart from their direction)"
same sign 'Repository IPA verifier' "V7 and V8 (the verifier pinned on the certificate, apart from its mode)"
same sign 'Native library identity' "V9 (native library symbols)"
same sign 'Fix the IPA digest again' "the IPA digest check"
same sign 'Re-check the upload authorization' "the upload pre-check (apart from the gate and the record)"
same sign 'Validate and upload the verified IPA' "the upload step (the second step with the key)"
same sign 'Check again that no key file remains' "the key-file check after the upload"
same sign 'Capture the Info.plist' "the V8 evidence capture"
same sign 'Seal the evidence' "the evidence seal (binary and secret scan)"
same sign 'Upload the text evidence' "the evidence upload (apart from its name)"
for f in 'Select Xcode 26.3' 'Set up Flutter 3.35.3' 'Record and verify toolchain' 'Resolve dependencies exactly' 'Repository checks' 'Check that the prebuilt Rust' 'Apply the inherited build number' 'Build the unsigned archive' 'Verify the unsigned app' 'Pack the unsigned archive' 'Seal the build evidence' 'Verify the source'; do
  same build "$f" "build job: $f"
done
a="$(grep -vE '^[[:space:]]*#' "$wf" | sed -n '/^env:/,/^jobs:/p' | grep -E '^  (XCODE_APP|EXPECTED_[A-Z_]+|RUST_LIB|TEAM_ID):' | sort)"; b="$(grep -vE '^[[:space:]]*#' "$stg" | sed -n '/^env:/,/^jobs:/p' | grep -E '^  (XCODE_APP|EXPECTED_[A-Z_]+|RUST_LIB|TEAM_ID):' | sort)"
[ -n "$a" ] && [ "$a" = "$b" ]; chk "the toolchain, native-library and team pins of the environment are the staging delivery's" $?
echo "== the same steps as the RETIRED manual hosted-signing workflow that signed and uploaded 1.0.4 (run 45221165334), from its frozen copy"
legacy="$root/tool/fixtures/ios-hosted-signing.before-retirement.yml.txt"
[ -f "$legacy" ]; chk "the frozen copy of the retired workflow exists (the original blob identity is kept)" $?
lsame() { # JOB FRAGMENT DESCRIPTION  (production versus the retired workflow; its typed inputs and its 1.0.4 wording are the only re-pointings)
  local a b
  a="$(norm_step "$wf" "$1" "$2")"
  b="$(norm_step "$legacy" "$1" "$2" | sed -e 's/${{ inputs\.expected_version }}/${{ needs.authorize.outputs.version }}/' -e 's/(decision D6: none in 1\.0\.4)/(decision D6: no push entitlement)/')"
  if [ -n "$a" ] && [ "$a" = "$b" ]; then ok "identical to the retired hosted-signing workflow: $3"; else bad "identical to the retired hosted-signing workflow: $3" "$(diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | head -n 6)"; fi
}
lsame sign 'Export and sign with the cloud-managed' "the export step"
lsame sign 'Probe Apple' "the probe of Apple's upload tool"
lsame sign 'Check that the key file is gone' "the key-file check after the export"
lsame sign 'Check again that no key file remains' "the key-file check after the upload"
lsame sign 'Record the signing material' "the signing-material record"
lsame sign 'Select Xcode 26.3' "the Xcode selection"
lsame sign 'Check the archive digest' "the hand-over validation"
lsame sign 'Embedded profile and entitlements' "V4 and V5"
lsame sign 'Native library identity' "V9"
lsame sign 'Fix the IPA digest again' "the IPA digest check"
lsame sign 'Seal the evidence' "the evidence seal"
for f in 'Select Xcode 26.3' 'Set up Flutter 3.35.3' 'Record and verify toolchain' 'Resolve dependencies exactly' 'Repository checks' 'Check that the prebuilt Rust' 'Build the unsigned archive' 'Verify the unsigned app' 'Pack the unsigned archive' 'Seal the build evidence'; do
  lsame build "$f" "build job: $f"
done

echo "== the export is a normal App Store Connect distribution (never TestFlight Internal Only), and the options used are evidence"
exp_step="$(step_of "$sign" 'Export and sign with the cloud-managed')"
printf '%s\n' "$exp_step" | grep -F '<key>method</key><string>app-store-connect</string>' >/dev/null && printf '%s\n' "$exp_step" | grep -F '<key>destination</key><string>export</string>' >/dev/null && printf '%s\n' "$exp_step" | grep -F '<key>manageAppVersionAndBuildNumber</key><false/>' >/dev/null; chk "the export options name the App Store Connect method, destination export and no build-number management" $?
printf '%s\n' "$exp_step" | grep -F '<key>testFlightInternalTestingOnly</key><false/>' >/dev/null && ! printf '%s\n' "$code" | grep -E 'testFlightInternalTestingOnly</key><true|testFlightInternalTestingOnly.*true' >/dev/null; chk "testFlightInternalTestingOnly is explicitly false, and nothing in the workflow sets it true" $?
! printf '%s\n' "$code" | grep -E 'destination.*upload|<string>upload</string>' >/dev/null; chk "the export destination is never upload" $?
chk_step="$(step_of "$sign" 'Record the export options actually used')"
[ -n "$chk_step" ] && ! printf '%s\n' "$chk_step" | grep -E 'secrets\.|APPLE_API|\.p8' >/dev/null; chk "a step reads the export options back and holds no secret" $?
printf '%s\n' "$chk_step" | grep -F 'plistlib' >/dev/null && printf '%s\n' "$chk_step" | grep -F '"testFlightInternalTestingOnly": False' >/dev/null && printf '%s\n' "$chk_step" | grep -F 'evidence/export-options-check.txt' >/dev/null && printf '%s\n' "$chk_step" | grep -F 'sys.exit(1)' >/dev/null; chk "it refuses anything but testFlightInternalTestingOnly false (and the rest of a normal distribution) and writes evidence/export-options-check.txt" $?
l_exp="$(printf '%s\n' "$sign" | grep -n 'name: Export and sign with the cloud-managed' | head -1 | cut -d: -f1)"; l_chk="$(printf '%s\n' "$sign" | grep -n 'name: Record the export options actually used' | head -1 | cut -d: -f1)"; l_v1="$(printf '%s\n' "$sign" | grep -n 'name: Unpack the exported IPA' | head -1 | cut -d: -f1)"
[ -n "$l_exp" ] && [ -n "$l_chk" ] && [ -n "$l_v1" ] && [ "$l_exp" -lt "$l_chk" ] && [ "$l_chk" -lt "$l_v1" ]; chk "the export-options check runs after the export and before every verification and the upload" $?
step_of "$sign" 'Record the delivery' | grep -F 'export_test_flight_internal_only=$(val export-options-check.txt testFlightInternalTestingOnly)' >/dev/null && step_of "$sign" 'Report (job summary)' | grep -F 'evidence/export-options-check.txt' >/dev/null; chk "the delivery record and the job summary carry the export options that were used" $?
! printf '%s\n' "$code" | grep -iE 'betaGroup|betaTester|reviewSubmission|submitForReview|appStoreVersion|releaseType|api\.appstoreconnect|appstoreconnect\.apple' >/dev/null; chk "no tester assignment, App Review submission or release call of any kind (the only App Store Connect operation is altool's validate and upload)" $?

echo "== version inheritance (DEC-34, DEC-36, PRD-17): the version is the record's, from the accepted staging delivery, proved eligible, applied to the runner only"
! printf '%s\n' "$authorize" | grep -E "pubspec\.yaml \| head" >/dev/null && printf '%s\n' "$authorize" | grep -F -- '--print-field G2S-PRODUCTION-VERSION' >/dev/null; chk "authorize takes the version from the record's inherited version, never from pubspec.yaml" $?
! printf '%s\n' "$inherit" | grep -E 'secrets\.|environment:|contents: write' >/dev/null; chk "inherit holds no secret, no environment and no write access" $?
printf '%s\n' "$inherit" | grep -F 'python3 -I tool/production_inheritance.py verify' >/dev/null && printf '%s\n' "$inherit" | grep -F -- '--accepted-commit "$accepted" --head "$GITHUB_SHA"' >/dev/null && printf '%s\n' "$inherit" | grep -F -- '--content-paths "$CONTENT_PATHS" --authorization "$auth"' >/dev/null; chk "inherit runs the production inheritance tool on the accepted staging commit of the record, for the pushed commit" $?
printf '%s\n' "$inherit" | grep -E 'fetch-depth: 0' >/dev/null; chk "it checks out the full history (the accepted delivery and the two sources are compared)" $?
gate_paths="$(sed -n 's/^CONTENT_PATHS="\(.*\)"$/\1/p' "$root/tool/check_production_authorization.sh")"
wf_paths="$(printf '%s\n' "$code" | sed -n 's/^  CONTENT_PATHS: "\(.*\)"$/\1/p')"
[ -n "$gate_paths" ] && [ "$gate_paths" = "$wf_paths" ] && printf '%s\n' "$gate_paths" | grep -w assets >/dev/null; chk "the content paths handed to the inheritance tool are the gate's list, assets included (DEC-40; the tool refuses a shorter one)" $? "gate: $gate_paths / workflow: $wf_paths"
! printf '%s\n' "$code" | grep -E 'magic\.py (allocate|publish)|git/refs|gh release (create|edit|delete)|releases/latest|--latest|gh release list|git tag|create_tag' >/dev/null; chk "nothing allocates a number, creates a tag or a release, or selects 'the latest' anything" $?
[ "$(printf '%s\n' "$code" | grep -c 'tool/magic.py')" -eq 2 ] && ! printf '%s\n' "$code" | grep -E 'magic\.py (allocate|publish)' >/dev/null; chk "tool/magic.py appears only to apply the inherited number (runner build, verifier view)" $?
bapply="$(step_of "$build" 'Apply the inherited build number')"
printf '%s\n' "$bapply" | grep -F 'python3 -I tool/magic.py apply --build "${EXPECTED_VERSION##*+}"' >/dev/null && printf '%s\n' "$bapply" | grep -F 'echo "CADENA_ALLOW_PUBSPEC_BUILD=${EXPECTED_VERSION##*+}" >> "$GITHUB_ENV"' >/dev/null; chk "the build job writes the inherited number into ITS OWN pubspec.yaml (Magic's tool) and allows exactly that one change in the drift check" $?
l_chk="$(printf '%s\n' "$build" | grep -n 'Verify the source' | head -1 | cut -d: -f1)"; l_app="$(printf '%s\n' "$build" | grep -n 'Apply the inherited build number' | head -1 | cut -d: -f1)"; l_ver="$(printf '%s\n' "$build" | grep -n 'Repository checks' | head -1 | cut -d: -f1)"; l_bld="$(printf '%s\n' "$build" | grep -n 'Build the unsigned archive' | head -1 | cut -d: -f1)"; l_dr="$(printf '%s\n' "$build" | grep -n 'Verify the unsigned app' | head -1 | cut -d: -f1)"
[ -n "$l_chk" ] && [ "$l_chk" -lt "$l_app" ] && [ "$l_app" -lt "$l_ver" ] && [ "$l_ver" -lt "$l_bld" ] && [ "$l_bld" -lt "$l_dr" ]; chk "the order is: clean tree and floor, apply, repository checks, the one compile, verification and drift" $?
printf '%s\n' "$build" | grep -F 'tool/check_build_drift.sh' >/dev/null && ! printf '%s\n' "$build" | grep -E 'git (checkout|restore|stash|update-index)' >/dev/null; chk "the drift check still runs, and the build never hides the change with git" $?
step_of "$sign" 'Download the inheritance evidence' | grep -F 'name: ios-production-inheritance_${{ github.run_id }}-${{ github.run_attempt }}' >/dev/null && step_of "$sign" 'Record the delivery' | grep -F 'accepted_staging_commit=' >/dev/null && step_of "$sign" 'Record the delivery' | grep -F 'inherited_from_magic_tag=$MAGIC_TAG' >/dev/null; chk "the inheritance evidence is kept with the delivery evidence and the delivery record names the accepted staging commit and the Magic allocation" $?
expected_tools="$(bash "$root/tool/check_production_authorization.sh" --print-expected --tools-root "$root" | sed -n 's/^G2S-PRODUCTION-TOOL-BLOBS: //p' | tr ',' '\n' | cut -d= -f1 | tr '\n' ' ')"
for t in tool/magic.py tool/production_inheritance.py tool/staging_inheritance.py tool/build_manifest.py tool/verify_ipa.py tool/validate_handover_archive.py tool/verify_build_config.sh tool/verify_artifact.sh tool/ipa_inspect.py; do printf '%s' "$expected_tools" | grep -F "$t " >/dev/null || bad_t="${bad_t:-} $t"; done; [ -z "${bad_t:-}" ]; chk "the authorization binds every tool the workflow runs (found: $expected_tools)" $?
# The tools of the credential-free build job's own checks (they run on the promoted commit's files, without a secret, as in the staging delivery) and the gate itself (bound as G2S-PRODUCTION-GATE-BLOB) are the only ones not in the tool list.
for t in $(printf '%s\n' "$code" | grep -oE '(tools/)?tool/[A-Za-z_]+\.(py|sh)' | sed 's#^tools/##' | sort -u); do
  case "$t" in tool/check_build_drift.sh|tool/verify_version.sh|tool/check_production_authorization.sh) continue ;; esac
  printf '%s' "$expected_tools" | grep -F "$t " >/dev/null || bad_u="${bad_u:-} $t"
done; [ -z "${bad_u:-}" ]; chk "and no tool is run that the authorization does not bind (unbound: ${bad_u:-none}; the gate is bound as its own blob, the two build-job checks run without a secret as in the staging delivery)" $?

echo "== the credential model: temporary Admin key, approval before signing (DEC-28); the retired path is gone (PRD-16)"
grep -E '^# WHAT STARTS IT\.' "$wf" >/dev/null && grep -F 'waits for the approval of the protected environment `ios-hosted-signing`' "$wf" >/dev/null && grep -F 'removes them after the run' "$wf" >/dev/null; chk "the workflow header states the approval, the temporary provisioning and the removal" $?
printf '%s\n' "$sign" | grep -E '^    environment: ios-hosted-signing$' >/dev/null && printf '%s\n' "$sign" | grep -E '^    needs: \[authorize, inherit, build\]$' >/dev/null; chk "the signing job is the one that declares the approval environment, and it needs the credential-free jobs" $?
! printf '%s\n' "$authorize" | grep -E '^    environment:' >/dev/null && ! printf '%s\n' "$inherit" | grep -E '^    environment:' >/dev/null && ! printf '%s\n' "$build" | grep -E '^    environment:' >/dev/null; chk "so the credential-free jobs run by themselves and never wait for, or hold, the secrets" $?
arch_step="$(step_of "$build" 'Upload the unsigned archive')"
printf '%s\n' "$arch_step" | grep -E '^          retention-days: 1$' >/dev/null && printf '%s\n' "$arch_step" | grep -E 'handover/Runner\.xcarchive\.tar' >/dev/null; chk "the unsigned archive handed to the signing job is kept exactly ONE day (so the approval must come within it)" $?
! grep -F 'ios-hosted-signing-stg' "$wf" >/dev/null && ! grep -E 'ios-staging-signing' "$wf" >/dev/null; chk "the staging environment is never named in the production workflow" $?
! grep -vE '^[[:space:]]*#' "$stg" | grep -P 'ios-hosted-signing(?!-stg)' >/dev/null; chk "and the production environment is never named in the staging workflow's code" $?
[ ! -e "$root/.github/workflows/ios-hosted-signing.yml" ]; chk "the retired manual hosted-signing workflow no longer exists (PRD-16)" $?
[ "$(git hash-object "$legacy")" = "03d4bf70c909c840f45ee5e57518db5ca053150d" ] && [ "$(bash "$root/tool/check_signing_authorization.sh" --print-field G2S-WORKFLOW-BLOB --record "$root/docs/release-records/ios-1.0.4-1000035.md" 2>/dev/null)" = "03d4bf70c909c840f45ee5e57518db5ca053150d" ]; chk "its original blob identity is preserved: the frozen copy has the blob that the historical release record still names, and that record is unchanged" $?
grep -E '^G2S-STATUS: WITHDRAWN$' "$root/docs/release-records/ios-1.0.4-1000035.md" >/dev/null; chk "the historical release record of 1.0.4 still says WITHDRAWN" $?
! grep -rE 'workflow_dispatch' "$wf" >/dev/null; chk "no workflow_dispatch: nothing can start a production delivery by hand" $?
mg="$(grep -vE '^[[:space:]]*#' "$root/.github/workflows/magic.yml")"
[ "$(printf '%s\n' "$mg" | sed -n '/^on:/,/^permissions:/p' | grep -E '^  [a-z_]+:' | tr -d ' :' | tr '\n' ' ')" = "workflow_dispatch " ]; chk "Magic remains manual-only (workflow_dispatch), the one allocation mechanism" $?
# The committed production record is in one of the two legitimate states: WITHDRAWN (the resting state: nothing can be delivered), or AUTHORIZED for ONE delivery by a reviewed
# record pull request, and then COMPLETE and bound: every line that names the delivery present exactly once for the strict parser, the acceptance and the authorization cited
# as two lines, and the three bindings equal to the CURRENT blobs of the workflow, the gate and the tools. Any other status, and any AUTHORIZED record that lacks one of
# these, fails. (The gate and the inheritance check still judge the record at run time; this only keeps the committed file from being a state nobody decided.)
gate="$root/tool/check_production_authorization.sh"
rec_field() { bash "$gate" --print-field "G2S-PRODUCTION-$2" --record "$1" --tools-root "$root" 2>/dev/null; }
expected_bind="$(bash "$gate" --print-expected --tools-root "$root" 2>/dev/null)"
record_state() { # $1 = a record file; prints the state, returns 0 for a legitimate one
  local r="$1" s k v e
  s="$(rec_field "$r" STATUS)" || return 1
  case "$s" in
    WITHDRAWN) echo WITHDRAWN; return 0 ;;
    AUTHORIZED)
      for k in OPERATION BUNDLE-ID TEAM-ID APP-APPLE-ID VERSION ACCEPTED-STAGING-COMMIT CERT-SHA256 DLC-WALLET-SHA256 ACCEPTANCE AUTHORIZATION; do
        v="$(rec_field "$r" "$k")" || return 1; [ -n "$v" ] || return 1
      done
      [ "$(rec_field "$r" ACCEPTANCE)" != "$(rec_field "$r" AUTHORIZATION)" ] || return 1
      for k in WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS; do
        v="$(rec_field "$r" "$k")" || return 1
        e="$(printf '%s\n' "$expected_bind" | sed -n "s/^G2S-PRODUCTION-$k: //p")"
        [ -n "$v" ] && [ "$v" = "$e" ] || return 1
      done
      echo AUTHORIZED; return 0 ;;
    *) return 1 ;;
  esac
}
committed_rec="$root/config/release/authorization/production.record"
st="$(record_state "$committed_rec")"; rc=$?
[ "$rc" -eq 0 ] && { [ "$st" = "WITHDRAWN" ] || [ "$st" = "AUTHORIZED" ]; }; chk "the committed production record is in a legitimate state (found: ${st:-none}): WITHDRAWN, or AUTHORIZED with every delivery line, two distinct decision comments and the current bindings" $?
# The rule itself, on synthetic records (so that both states and each way of failing stay covered whatever the committed state is).
rtmp="$(mktemp -d)"; trap 'rm -rf "$rtmp"' EXIT
base_rec="$rtmp/base.record"
{ printf 'G2S-PRODUCTION-OPERATION: sign-verify-and-upload\nG2S-PRODUCTION-BUNDLE-ID: com.app.cadenabitcoin\nG2S-PRODUCTION-TEAM-ID: D65458CPDP\nG2S-PRODUCTION-APP-APPLE-ID: 6753348211\n'
  printf 'G2S-PRODUCTION-VERSION: 1.0.5+10005005\nG2S-PRODUCTION-ACCEPTED-STAGING-COMMIT: d2d847c84a152f0fa7e40f1e6175b766eafcdd5f\n'
  printf 'G2S-PRODUCTION-CERT-SHA256: %064d\nG2S-PRODUCTION-DLC-WALLET-SHA256: %064d\n' 1 2
  printf 'G2S-PRODUCTION-ACCEPTANCE: https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-1\nG2S-PRODUCTION-AUTHORIZATION: https://github.com/CadenaBitcoin/signer_app/issues/54#issuecomment-2\n'
  printf '%s\n' "$expected_bind"; } > "$base_rec"
mk() { { printf 'G2S-PRODUCTION-STATUS: %s\n' "$1"; cat "$base_rec"; } > "$rtmp/$2.record"; }
mk AUTHORIZED good; mk WITHDRAWN withdrawn; mk REVOKED unknown
printf 'G2S-PRODUCTION-STATUS: WITHDRAWN\nG2S-PRODUCTION-OPERATION: sign-verify-and-upload\n' > "$rtmp/bare.record"
record_state "$rtmp/good.record" >/dev/null; chk "RULE: a complete AUTHORIZED record with the current bindings is a legitimate state" $?
record_state "$rtmp/withdrawn.record" >/dev/null; chk "RULE: a WITHDRAWN record is a legitimate state" $?
record_state "$rtmp/bare.record" >/dev/null; chk "RULE: the bare WITHDRAWN resting record (facts only) is a legitimate state" $?
! record_state "$rtmp/unknown.record" >/dev/null; chk "RULE: an unknown status is refused" $?
for k in VERSION ACCEPTED-STAGING-COMMIT CERT-SHA256 DLC-WALLET-SHA256 ACCEPTANCE AUTHORIZATION WORKFLOW-BLOB GATE-BLOB TOOL-BLOBS; do
  grep -v "^G2S-PRODUCTION-$k:" "$rtmp/good.record" > "$rtmp/no-$k.record"
  ! record_state "$rtmp/no-$k.record" >/dev/null; chk "RULE: an AUTHORIZED record without $k is refused" $?
done
sed -E 's/^(G2S-PRODUCTION-WORKFLOW-BLOB: ).{40}$/\1'"$(printf '%040d' 0)"'/' "$rtmp/good.record" > "$rtmp/stale.record"
! record_state "$rtmp/stale.record" >/dev/null; chk "RULE: an AUTHORIZED record whose workflow binding is stale is refused" $?
sed -E 's/^(G2S-PRODUCTION-TOOL-BLOBS: .*)$/\1,tool\/extra.sh=0000000000000000000000000000000000000000/' "$rtmp/good.record" > "$rtmp/tools.record"
! record_state "$rtmp/tools.record" >/dev/null; chk "RULE: an AUTHORIZED record whose tool bindings differ from the current ones is refused" $?
sed -E 's#^(G2S-PRODUCTION-AUTHORIZATION: ).*#\1https://github.com/CadenaBitcoin/signer_app/issues/54\#issuecomment-1#' "$rtmp/good.record" > "$rtmp/same.record"
! record_state "$rtmp/same.record" >/dev/null; chk "RULE: an AUTHORIZED record that cites one comment for the acceptance and the authorization is refused" $?
{ cat "$rtmp/good.record"; echo 'G2S-PRODUCTION-VERSION: 1.0.5+10005006'; } > "$rtmp/dup.record"
! record_state "$rtmp/dup.record" >/dev/null; chk "RULE: an AUTHORIZED record with a repeated line is refused (strict parser)" $?

echo
echo "ios-production-delivery: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
