# Staging authorization: decisions, evidence and history of the automatic iOS staging delivery (TestFlight)

> **Documentation only (documentation step P2, controlled-change window W1, 2026-11-28).** The machine-read authorization is the data file [`config/release/authorization/staging.record`](../../config/release/authorization/staging.record), and nothing else. This document is not read by the gate, the workflows or any tool as authorization, and it carries no authorization line. **The authorization was withdrawn after the successful delivery of `1.0.5+10005002`** (run `46005605593`, 2026-11-27); the data file keeps the values given for that one delivery as history (the CTO's decisions of 2026-11-27, section 3, and the recovery decision named by its `G2S-STAGING-AUTHORIZATION` line), and with the status `WITHDRAWN` they authorize nothing. The first attempt, `1.0.5+10005001`, failed before signing and its number is consumed; the second, `1.0.5+10005002`, succeeded (section 5). A new delivery needs a new version, a reviewed pull request and a new CTO decision.
> The staging delivery workflow
> (`.github/workflows/ios-staging-delivery.yml`) reads the data file, and `tool/check_staging_authorization.sh` refuses to let it sign or upload unless it says `AUTHORIZED` and
> binds the version, the implementation and the source of the run. Before step P2 the same lines were part of this document; a gate that still looked for them here would find none and refuse. Design, prerequisites and the meaning of every line: [docs/IOS_STAGING_DELIVERY.md](../IOS_STAGING_DELIVERY.md).

This is **not** a production record and not part of `ios-1.0.4-1000035.md`. The production gate, its record and its consumed authorizations are untouched. This
record can only ever authorize the **staging** bundle ID and a **staging** App Store Connect application: both are constants of the gate, not values of the data file.

## 1. What the authorization allows when it is AUTHORIZED

Exactly this, and nothing else:

- one automatic run of the staging delivery workflow for **each merge commit that is pushed to `staging`** and whose `pubspec.yaml` carries the version name and a build number
  not above those of `G2S-STAGING-VERSION` of the data file, the version **inherited from the Magic build `G2S-STAGING-MAGIC-TAG`** (a new delivery needs the Magic lines, the version and the
  decision updated in the reviewed record pull request; `pubspec.yaml` is not edited to communicate the number, and nothing is allocated by the promotion);
- that run builds the unsigned archive of that commit and then **waits for the approval of the environment `ios-hosted-signing-stg`** (the CTO's deployment confirmation, S2/S3);
  only after that approval does it sign with Apple's cloud-managed Distribution certificate named by `G2S-STAGING-CERT-SHA256`, verify the signed IPA, and upload **that same IPA**
  to the staging App Store Connect application `G2S-STAGING-APP-APPLE-ID`;
- the only secrets involved are the three of the GitHub environment `ios-hosted-signing-stg`, **provisioned by the CTO for that run and removed after it** (never stored permanently).

The environment approval is **not** an authorization: without the data file in the state `AUTHORIZED` nothing is signed, whoever approves. And without the approval and the temporary secrets nothing is signed, whatever this record says.

It does **not** authorize: tester assignment, App Review, a public or external TestFlight group, a release, the production bundle ID or application, any other
team, a different certificate, a different native library, a different workflow, gate or tool than the blobs below name, or any commit that is not a reviewed
merge of `development` into `staging`.

## 2. The authorization data (moved to the data file)

The 16 lines of the authorization are in [`config/release/authorization/staging.record`](../../config/release/authorization/staging.record). Each is read by the production gate's strict parser: at column 0, exactly once, LF only, outside code blocks and comments. This document contains none of them, on purpose. The values in the data file are the state **WITHDRAWN**, and every other line is the authorization that was given for version `1.0.5+10005002` (the CTO's decisions, section 3, and the recovery decision named by `G2S-STAGING-AUTHORIZATION`), kept as history. The certificate value is the one observed in the production runs (decision C1: accepted with that provenance, corroborated by the attributes of Apple's certificate records but not by a fingerprint comparison), and the native-library value is the STAGING archive's own hash (section 2.1; decision C2).

| Key (all prefixed `G2S-STAGING-`) | Meaning |
|---|---|
| `STATUS` | `AUTHORIZED` or `WITHDRAWN`. Anything else refuses. |
| `OPERATION` | `sign-verify-and-upload`. |
| `VERSION` | `X.Y.Z+N`, the version **inherited from the selected Magic build**: it is the version of `MAGIC-TAG`, and `pubspec.yaml` of the commit being delivered has the same `X.Y.Z` and a build number that is not above `N` (the floor of the sequence). |
| `MAGIC-TAG` | `magic/X.Y.Z+N`: the ONE successful Magic build the delivery inherits from, selected by the CTO (never "the latest"). |
| `MAGIC-COMMIT` | The source commit of that build's APK (the commit its allocation tag points at). Compared with the promoted source and reported; a difference does not refuse (DEC-33, EXC-13). |
| `MAGIC-APK-SHA256` | The SHA-256 of that build's published APK, checked against the release, `SHA256SUMS.txt` and the build manifest by `tool/staging_inheritance.py`. |
| `BUNDLE-ID`, `TEAM-ID` | The staging bundle ID and the Apple team (the bundle ID is also a constant of the gate). |
| `APP-APPLE-ID` | The numeric staging App Store Connect application (never the production one, which is a constant of the gate). |
| `CERT-SHA256` | The recorded Apple Distribution certificate; the signed IPA must carry exactly this one. |
| `DLC-WALLET-SHA256` | The native library's framework that may be signed (section 2.1). |
| `WORKFLOW-BLOB`, `GATE-BLOB`, `TOOL-BLOBS` | The implementation this authorization was given for. They are refreshed with `--print-expected`. |
| `AUTHORIZATION` | The CTO's written decision (a comment on Issue #54 or #71). It must name the exact `MAGIC-TAG`, be unedited, and be written by the designated decision account `CadenaWizard` (constant of the bound `tool/staging_inheritance.py`; an owner or member, but no other maintainer account), which must also be the name in the `DECISION-S1` to `S4` lines; the `inherit` job checks this with GitHub's API (AUT-01), and `apple_credentials.py check-promotion` shows the same before the merge. |
| `DECISION-S1` to `DECISION-S4` | `Decided by <name> on YYYY-MM-DD` (section 3). |

### 2.1 Provenance of the native-library line (a proposal, not an approval)

The line `G2S-STAGING-DLC-WALLET-SHA256` is the SHA-256 of `Frameworks/dlc_wallet.framework/dlc_wallet` inside the **unsigned staging archive**, the file the delivery's `sign` job hashes before any secret exists.

- **Value:** `92231f38c71864833cd6bcdf03c4849c72e6e0a7d66bd59b826dd2798680646d`. It replaces the first proposal, the production archives' value `9a2d1d98ee4cf7aa608a161cff3d57aa380fec227876ab9c4b2b93f3f381fc13`, which stays the (unchanged) value of the production record.
- **Measured by** two independent runs of the credential-free `iOS staging archive preflight`: `45967581978` and `45969558826` (https://github.com/CadenaBitcoin/signer_app/actions/runs/45967581978 and https://github.com/CadenaBitcoin/signer_app/actions/runs/45969558826), both on `development` commit `2aac65d2b3ee33918f4a636c7442d52e139abdec` (tree `a94a58588209aaa57233a916b0217bdf08aa3bcb`), version `1.0.5+10005001`, `flutter build ipa --release --no-codesign --flavor staging --dart-define-from-file=config/build/staging.json`, runner image `macos15 20261118.0550.1`, macOS 15.8.2, Xcode 26.3 (17C529), iPhoneOS SDK 26.2, Flutter 3.35.3, Dart 3.9.2, CocoaPods 1.17.0, Rust library `203dcd7abe4187de0b756638a55f691b2d5c680b17d4fbfa7dda550ed703949b`.
- **Reproducibility:** both runs gave this exact hash although their archive tars differ (`d288829b…500b`, `d13a735b…20e5`), as the production archives' tars did while their framework stayed equal. Both used the same runner image, so equality across images is **not** shown here.
- **Why the production value cannot be reused:** the compiled framework embeds Xcode's object-file paths, which carry the flavor and the build action (production archive: `…/ArchiveIntermediates/production/IntermediateBuildFilesPath/Pods.build/Release-production-iphoneos/dlc_wallet.build/…`; staging: `…/Release-staging-iphoneos/dlc_wallet.build/…`). With those four path strings normalized, the two binaries' string tables are identical; the bytes still differ. A staging archive can never equal the production hash.
- **Limitation:** any change of Xcode, the runner image's tools or paths, the runner work directory, the Pods build layout or other compiler-generated paths can change this hash. The delivery then stops before Xcode and before any secret, and the promotion's build number is consumed (RELEASE_POLICY.md 7.3). Run the preflight again on the final `development` tip before the promotion.
- Run `45976062284` (on `f754453`, build content identical to `2aac65d`) is the one run that is a `MATCH` against this value as recorded in the pin; runs `45967581978` and `45969558826` measured it while the pin still held the production value. The same framework hash was therefore measured three times, and matched the corrected pin once.
- The CTO accepted this value as decision C2 on 2026-11-27 (section 3), acknowledging the toolchain and runner-image limitation above: a hash mismatch stops the delivery before any secret.

## 3. The decisions (taken by the CTO on 2026-11-27)

A decision line has the form `Decided by <name> on YYYY-MM-DD`. The gate checks the form, not the person: the CTO's written decision on the issue named by
`G2S-STAGING-AUTHORIZATION` is the authority, and the reviewed pull request that sets these lines is its record. The CTO (account `CadenaWizard`) approved S1 to S4 and
C1 to C4 in that comment on 2026-11-27; the table below is the content of S1 to S4, as approved.

| ID | Decision | Notes |
|---|---|---|
| S1 | **Staging identity and application.** Staging is delivered to its own App Store Connect application, bundle ID `com.app.cadenabitcoin.staging` ("Cadena Signer STAGING"), never to the production record. | The record must exist in App Store Connect before the first run; its numeric Apple ID is `G2S-STAGING-APP-APPLE-ID`. This also ends the one-release exception of the production record's D4 for later releases. |
| S2 | **Credential: temporary provisioning of the Admin key, with an environment approval.** The Admin-role App Store Connect Team API key (the existing key of D16 to D18 or a dedicated new one, the CTO's choice) is held **offline** by the CTO. It is registered as the three secrets of the GitHub environment `ios-hosted-signing-stg` **only while the `sign` job waits for approval**, the CTO then approves the job, and **removes the three secrets at once after the run**, whatever its result. **Permanent storage of the key in GitHub is not authorized.** | The production runs established that cloud-managed signing needed the **Admin** role (Developer and App Manager keys failed with identical errors; whether Admin is strictly necessary is not proven) and that a team key cannot be limited to one application: the same accepted risks as D16 apply (account-wide scope, broad administrative capabilities, temporary exposure to the protected environment, deferred independent backup, no guarantee of success), and removing the secrets does not revoke the key (a separate CTO decision). The environment is restricted to the branch `staging` and has required reviewers (docs/IOS_STAGING_DELIVERY.md section 5). |
| S3 | **Authorization model.** The reviewed merge into `staging`, carrying this record, is the authorization; the environment approval after the merge **confirms the deployment only** and neither replaces nor creates an authorization (as D12 for production; the reviewers are one person and no independence is claimed). This record is bound to the version, identity, certificate, native library and implementation, and is withdrawn on `development`. | Replaces the per-operation, consumed, manually dispatched authorization of the production workflow for staging only. RELEASE_POLICY.md 2.3 ("no step follows the merge") and IOS_SIGNING.md section 6 ("required reviewers are not used") still read otherwise: reconciling them is a reviewed amendment, not made here. |
| S4 | **Zero-value rule.** Staging is Signet (`config/build/staging.json`); the delivered application never holds mainnet funds. | The gate and the workflow check the staging configuration and the absence of the production backend URL in the signed app (V6). |

**C1 to C4 and the operational decisions** (same comment; C1 and C2 are the values of the lines above, C3 and C4 have no line):

- **C1** The certificate with SHA-256 `G2S-STAGING-CERT-SHA256` is accepted on its provenance from the previously signed production IPAs. On 2026-11-27 the CTO inspected the Apple Developer certificate records and found: name Cadena Bitcoin S.A. de C.V., type Distribution Managed, expiration 2027-07-09, automatic rotation 2027-04-10, and only one managed distribution certificate listed; these corroborate the certificate seen in the production signing runs. Direct fingerprint verification was not possible in Apple's interface; the CTO accepted that limitation. A certificate fingerprint mismatch prevents the upload.
- **C2** The framework hash `G2S-STAGING-DLC-WALLET-SHA256` (section 2.1) and the Rust library hash are accepted; the toolchain and runner-image limitation is acknowledged; a hash mismatch stops the delivery.
- **C3** Build number `10005001` is consumed when the promotion reaches `staging`, whatever the outcome. After a failure the next attempt is a reviewed pull request with a new number; reruns and reuse are prohibited. Applied once: `10005001` failed (section 5), the next attempt is `10005002`.
- **C4** This delivery has no `-rc.N` identifier and no Git tag; traceability is the version, the build number, the commit, this record and the workflow run.
- The debug-signed Android staging validation APK is accepted for this delivery (public retrievability through Actions and an ephemeral signing key acknowledged).
- No separate experiment on the timing of environment secrets is required: GitHub's documented lifecycle is accepted, this exact sequence being not yet exercised here. If it fails, the secrets are removed and the next reviewed attempt may provision them before the promotion.
- No further credential-free preflight is required while the build content (`lib`, `ios`, `flutter_plugin`, `pubspec.yaml`, `pubspec.lock`, `config/build`, `android`) and the bound implementation files stay unchanged and no concrete technical reason arises.
- Reconciliation of the release-policy documents (RELEASE_POLICY.md 2.3, 3.1, 7.1 to 7.4; IOS_SIGNING.md section 6) is deferred until after the first successful staging delivery; the deviations are authorized for this delivery only.
- Not authorized: production delivery, public release, external TestFlight distribution, tester assignment by this record.

**Recovery decision of 2026-11-27 for `1.0.5+10005002`** (https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-7218186057, the line `G2S-STAGING-AUTHORIZATION`; failure evidence: https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-7217999694):

- **R1** One merge-triggered delivery of `1.0.5+10005002` under S1 to S4 and C1 to C4, subject to R2 and R3; identities, certificate fingerprint, native-library hashes and security controls unchanged. The CodeQL alert #1 risk acceptance is extended to this delivery while the relevant workflow, cache configuration and assessed security conditions stay unchanged. All other restrictions and temporary policy exceptions of the first authorization remain in effect.
- **R2** The three secrets `APPLE_API_KEY_P8`, `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID` are provisioned in `ios-hosted-signing-stg` **before** the merge into `staging` (preferably immediately before it, after review and CI), and their existence is verified by name and count before the promotion. The increased credential-exposure window is accepted. The environment approval remains mandatory; the secrets are removed immediately after completion, failure or cancellation. This amends S2 for this delivery only.
- **R3** No additional preflight is required solely because of the build-number increment; other changed build-relevant inputs or bound files require reassessment.

## 4. How to authorize, and how to withdraw

**Authorize** (one reviewed pull request into `development`; the CTO's procedure with Magic is docs/IOS_STAGING_DELIVERY.md section 1.4):

1. Complete the Apple and GitHub prerequisites of docs/IOS_STAGING_DELIVERY.md section 5 (they are not repository changes): the environment exists with the branch restriction and the required reviewers, and **holds no secret**.
2. Take the decisions S1 to S4 in writing on Issue #71 (the CTO's revised credential decision of 2026-11-26 is the basis of S2 and S3) and write the decision that names the selected Magic tag as a new comment on Issue #54 or #71; its URL goes into `G2S-STAGING-AUTHORIZATION`.
3. In the data file `config/release/authorization/staging.record`: set `G2S-STAGING-AUTHORIZATION` and the four decision lines (`G2S-STAGING-APP-APPLE-ID` is already the verified `6839776198`); confirm or correct the certificate line from the production evidence and the native-library line from section 2.1 (and a fresh preflight on the final `development` tip); set `G2S-STAGING-VERSION`, `G2S-STAGING-MAGIC-TAG`, `G2S-STAGING-MAGIC-COMMIT` and `G2S-STAGING-MAGIC-APK-SHA256` to the Magic build selected in section 1.4 of the delivery document (`pubspec.yaml` is not edited); refresh the three blob lines with
   `bash tool/check_staging_authorization.sh --print-expected --tools-root .`; and only then set `G2S-STAGING-STATUS` to `AUTHORIZED`.
4. `tool/test_check_staging_authorization.sh` refuses an AUTHORIZED record whose blobs are not those of the checkout.

**Withdraw** (done after the delivery of `1.0.5+10005002`; immediately effective for every later run): a pull request into `development` that sets `G2S-STAGING-STATUS` to `WITHDRAWN` in the data file. The gate reads that file on the
**current tip of `development`** at run time, so a withdrawal there stops a delivery even if the promotion already carries `AUTHORIZED`. To stop at once without a merge:
**reject** the waiting `sign` job, or do not provision the secrets (the environment holds none between deliveries); if they were already provisioned, remove them.

**Per delivery** (not part of this record's lines; docs/IOS_STAGING_DELIVERY.md section 1.1; for `10005002` the three secrets are provisioned and checked **before** the merge, section 5): the run waits at the environment approval; the CTO provisions the three secrets, approves within one day of the
build (the unsigned archive is kept one day), and removes the secrets after the run.

## 5. Delivery history

| Attempt | Version | Run | Outcome |
|---|---|---|---|
| 1 | `1.0.5+10005001` | https://github.com/CadenaBitcoin/signer_app/actions/runs/45995314041 (push of PR #150, `staging` at `a6ed42f`, 2026-11-27) | **Failed before signing.** `authorize` and `build` passed; the framework hash check passed on the real merge commit; `sign` was approved by `CadenaWizard` about 31 seconds after it began waiting and its step "Export and sign ... (the only step with secrets)" stopped with `A secret of the environment ios-hosted-signing-stg is missing`: all three secrets were empty in the step, and the environment, the production environment and the repository held none. No key file was written, nothing was exported, signed or uploaded. The number `10005001` is **consumed** (C3). Recorded on Issue #71: https://github.com/CadenaBitcoin/signer_app/issues/71#issuecomment-7217999694 |
| 2 | `1.0.5+10005002` | https://github.com/CadenaBitcoin/signer_app/actions/runs/46005605593 (push of PR #152, `staging` at `f31e598`, 2026-11-27) | **Succeeded technically.** The three secrets had been provisioned and checked by name and count before the merge; the environment approval came about 72 seconds after `sign` began waiting. The `dlc_wallet` framework equalled the pin; the IPA was signed with the pinned certificate `7ee3f6ce…ef418e`; V1 to V9 passed; `altool` validated and uploaded the same IPA (SHA-256 `b08cc7c2…ab4f07`); delivery UUID `4baabc47-2809-445c-a7ec-4cd24998923b`; the key file was removed; the maintainer then removed the three secrets and the API showed 0 secrets everywhere. Apple's two warnings (deployment target 14.0, SDK 26.2; both dated April 2027) did not block. **CTO-reported afterwards (2026-11-27, verified by the CTO in App Store Connect):** processing completed, export compliance (including the France-specific questions) completed, internal group assignment confirmed, TestFlight status "Testing", 90 days remaining. **Also CTO-reported (2026-11-27):** an internal tester installed the build through TestFlight, launched it, completed the initial setup and logged in; the CTO considers the basic end-to-end acceptance satisfied. This is a basic smoke test, **not** a test of wallet or DLC functionality (not tested). Full record and checksums: [staging-delivery-1.0.5-10005002.adoc](staging-delivery-1.0.5-10005002.adoc). No workflow, gate or tool changed (the blob lines above are unchanged). |
