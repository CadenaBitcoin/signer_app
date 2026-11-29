# Release versioning, application identity, naming, and artifact traceability

> **Status: architecture consolidation / proposed replacement — 2026-11-24.**
>
> This document is a complete proposed rewrite of `docs/RELEASE_VERSIONING.md` for
> `CadenaBitcoin/signer_app`. It combines the established repository mechanisms with
> decisions made during the November 2026 versioning discussion. **It has not been
> merged, and writing it does not amend `docs/RELEASE_POLICY.md`, build tools,
> workflows, stores, or GitHub issues.** Items marked **DECIDED** are agreed design
> targets, not necessarily implemented. **CURRENT** describes the state evidenced
> by the supplied repository documents and November 24 audit. **PROPOSED** needs
> policy/implementation review. **OPEN** needs another decision or verification.

## 1. Purpose and authority

The release system must make it possible to determine:

- what functional product version an application implements;
- which environment (staging or production) it was configured for;
- which platform, package/bundle identity, and artifact format it targets;
- which independently allocated build number it carries;
- which source tree, static configuration, toolchain, native libraries, and CI run produced it;
- whether it was signed by the expected authority, validated, uploaded, tested,
  published, superseded, or withdrawn; and
- which evidence can be used to verify those claims independently.

**Authority:** `docs/RELEASE_POLICY.md` governs release authorization, promotion,
branching, and distribution. This document explains existing machinery and records
new decisions **pending corresponding policy amendments**. Do not silently treat a
proposal below as an existing release authorization.

Related sources:

| Source | Responsibility |
| --- | --- |
| `docs/RELEASE_POLICY.md` | Normative release/promotion/security policy; especially §§ 2, 3, 7–9, 11 |
| `docs/RELEASE_TRIGGERS.md` | Build triggers and branch/variant behavior |
| `docs/BUILD_CONFIGURATION.md` | Build flavors and environment wiring |
| `docs/RETAINED_ARTIFACTS.md` | Encrypted custody and retained-artifact rules |
| `docs/IOS_RELEASE.md`, `docs/IOS_SIGNING.md` | iOS signing and delivery |
| `docs/ANDROID_RELEASE.md` | Android signing and delivery |
| `docs/release-records/` | Individual, authorized release operations |
| `pubspec.yaml` | Current Flutter product version and current shared build number |
| `config/build/staging.json`, `config/build/production.json` | Current build-time environment inputs |
| `config/release/published_versions.json` | Existing ledger of confirmed store-published versions |
| `tool/verify_version.sh`, `tool/verify_artifact.sh`, `tool/build_manifest.py` | Version, artifact, manifest, and gate verification |

### 1.1 Historical reason for release traceability

The previously published Android application
`com.cadenabitcoin.mobile.signer`, version `1.0.3` (`versionCode=1000034`),
could not originally be unambiguously traced to a particular source commit:
there was no tag or adequate release record; the same version was associated
with different source bases; and the published application ID was absent from
old source revisions. Version labels alone must never be treated as proof of
source identity. The manifest/evidence system was introduced in Issue #69 to
address this gap.

## 2. Vocabulary — distinct categories

**DECIDED:** Do not call all of the following a “version.” They answer different
questions and are tracked separately.

| Category | Example | Meaning |
| --- | --- | --- |
| **Product version** | `1.2.3` | Functional version of the application, independent of platform and environment |
| **Build sequence** | `007` | Ordinal of a build within one product version **and one application identity** |
| **Numeric build number** | `10203007` | Store-compatible integer encoding product version and build sequence |
| **Environment** | `stg`, `prd` | Static configuration selected for a build; not a feature version |
| **Application identity** | `com.app.cadenabitcoin.staging` | OS/store package or bundle identity; defines separate install/update lineage |
| **User-facing app name** | `Cadena Bitcoin stg` | Label shown under icon / in relevant app UI |
| **Artifact base name** | `cadena-signer` | Stable, filesystem-friendly filename stem |
| **Artifact format** | `apk`, `aab`, `ipa` | Packaging/distribution format |
| **Source revision** | Full Git commit SHA | Exact checked-out revision |
| **Source content identity** | Git tree SHA | Contents being promoted across branches, even when merge SHAs differ |
| **CI execution identity** | `<run_id>.<attempt>:<variant>` | A particular build execution; **not** an app version or store build number |
| **Signed artifact digest** | SHA-256 of IPA/APK/AAB | Exact file identity; may change on rebuild/signing |
| **Distribution state** | Internal TestFlight / Google Play published | What happened to the artifact; not inferred from `X.Y.Z` |

A single product version can yield several build numbers, platform packages,
environment-specific binaries, formats, and CI executions. Equal product versions
do **not** assert that the binary files have identical SHA-256 values.

## 3. Product version: functional identity

**DECIDED:** A product version is exactly `X.Y.Z` (major, minor, patch).

A product version identifies a planned functional release throughout its development and staging lifecycle.

Before publication, multiple successive staging builds may carry the same product version while containing different functional implementations. Their distinct numeric build numbers identify these iterations.

Once published, the product version identifies the accepted production release.

The same product version is shared across Android, iOS, and any future supported platform. Environment-specific configuration differences do not constitute separate product versions.

A product version does not uniquely identify an executable artifact. The combination of product version, build number, application identity, source revision, and artifact evidence provides the necessary traceability.

Environment differences **do not constitute feature differences**, including:

- Bitcoin chain/network selection: **Signet** for staging, **Mainnet** for production;
- staging versus production backend base URLs and endpoint mappings;
- network-dependent key/XPUB validation and signing parameters, where applicable;
- platform/environment package or bundle IDs, display names, icons, and
  distribution channels.

The same maintained *functional source code* is used for both environments.
Environment differences must be selected through declarative static build
configuration rather than separate hand-maintained implementations. Platform
binaries and environment-configured binaries are necessarily different artifacts;
“same code” means one common functional codebase, **not byte-identical
executables**.

Changing only an environment setting **does not require changing `X.Y.Z`**.
Bug-fix, security-fix, backwards-compatibility, and major/minor/patch increment
semantics remain **OPEN**; no precise SemVer compatibility contract was adopted
in the discussion. Do not infer that only additions of features can change a
product version.

Examples of a **shared product version**:

| Variant | Functional product version | Runtime target |
| --- | --- | --- |
| Android staging APK | `1.2.3` | Signet / staging backend |
| Android production APK | `1.2.3` | Mainnet / production backend |
| Android production AAB | `1.2.3` | Mainnet / production backend |
| iOS staging IPA | `1.2.3` | Signet / staging backend |
| iOS production IPA | `1.2.3` | Mainnet / production backend |
| Hypothetical Ubuntu desktop | `1.2.3` | Its explicitly selected configuration |

### 3.1 Vendor-facing product version fields

- **Flutter:** `X.Y.Z` is currently defined by the portion before `+` in
  `pubspec.yaml`'s `version:` field.
- **Android:** `versionName` / `flutter.versionName`.
- **iOS:** `CFBundleShortVersionString` / `FLUTTER_BUILD_NAME`.

**DECIDED:** Keep `X.Y.Z` numeric on all platforms. Environment suffixes such
as `-stg`, `-prod`, or `-rc.N` must **not** be appended to Apple's
`CFBundleShortVersionString` or to the Flutter product version. The iOS
product version follows Apple's three-numeric-components format.

## 4. Build-number encoding

**DECIDED design target:** Encode the product version in the leading decimal
digits of a positive integer, followed by a three-digit build sequence:

```text
MM | mm | pp | BBB
 2    2    2     3 decimal digits
```

| Field | Meaning | Valid target range |
| --- | --- | --- |
| `MM` | Major product version | `01`–`99` |
| `mm` | Minor product version | `00`–`99` |
| `pp` | Patch product version | `00`–`99` |
| `BBB` | Build sequence for that version and app identity | `001`–`999` |

Numerically:

```text
build_number = major * 10_000_000
             + minor *    100_000
             + patch *      1_000
             + build_sequence
```

The number is an **integer**. When the nine-digit conceptual representation
starts with zero, that leading zero is omitted in the stored value. Decode
from **right to left**: last 3 digits = build sequence, preceding 2 = patch,
preceding 2 = minor, remaining 1 or 2 = major. Equivalently, pad left to
nine digits before splitting.

| Product version | Sequence | Conceptual groups | Actual Flutter `version:` |
| --- | ---: | --- | --- |
| `1.0.5` | 7 | `01-00-05-007` | `1.0.5+10005007` |
| `1.1.0` | 1 | `01-01-00-001` | `1.1.0+10100001` |
| `1.2.3` | 7 | `01-02-03-007` | `1.2.3+10203007` |
| `12.34.56` | 789 | `12-34-56-789` | `12.34.56+123456789` |
| `2.0.0` | 42 | `02-00-00-042` | `2.0.0+20000042` |

The maximum generated value is `999999999`, below Google Play's
`2100000000` version-code cap. The target format provides **999 build
sequences per product version per independent application identity**.

### 4.1 Allocation scope and progression

**DECIDED:** A build number is **not globally unique** across DLCPlaza,
platforms, or environments. Each distinct platform/application identity has
its own usable allocation sequence and store update history.

- Android staging and Android production are different package IDs.
- iOS staging and iOS production are different bundle IDs.
- Android and iOS are separate platform/store identities.
- The same number **may** be used by several of these applications.
- Prefer identical or nearby `BBB` values for equivalent cross-platform
  builds, but **do not require** them to remain synchronized.
- If only one application needs a rebuild or an additional testing iteration,
  advance its sequence without incrementing unaffected applications.
- An already accepted/uploaded build identity must not be reused for a
  different artifact within that application identity. Retire failed or
  withdrawn release allocations conservatively; skipped numbers are fine.
- Updates to an existing installed application must preserve the applicable
  package/bundle identity, signing lineage, and increasing store build order.
- The exact reservation/commit protocol for concurrent CI builds, abandoned
  candidates, rejected uploads, and store acknowledgements is **OPEN**.

For example, all of the following may validly represent product version `1.1.0`:

| Application identity | Build number |
| --- | ---: |
| Android staging | `10100010` |
| Android production | `10100003` |
| iOS staging | `10100007` |
| iOS production | `10100002` |

The proposal does **not** assign different numeric ranges to platforms or
reserve prefixes for staging/production: the package/bundle identity supplies
that separation. Production and staging artifact names supply visual context.

### 4.2 Legacy numbers and migration baseline

**CURRENT:** The existing repository's `pubspec.yaml` was reported at
`1.0.4+1000035`. This is a historical build number, **not** an instance of
the new `MMmmppBBB` encoding. Do not decode historical values under the
new convention.

**PROPOSED:** At the end of the deployment migration, establish a deliberate
new baseline—**tentatively** `1.1.0+10100001`—and apply the new policy
prospectively. `1.1.0` is a suggested transition version, not an approved
product-version bump. The user has explicitly accepted a non-backwards-
compatible change to the *numbering convention*, but existing **store update
history, signed identities, and historical release evidence cannot be reset**.

Before committing that transition, check the highest consumed build number
for **each** existing store application identity. The new number must still
be valid as an upgrade. Never alter historical records to make old versions
appear to follow the new formula.

### 4.3 Current implementation versus target allocation

**CURRENT:** `pubspec.yaml` provides **one shared build number** for all
Android/iOS variants. `tool/verify_version.sh`, `tool/verify_artifact.sh`, and
the manifests check this equality. Workflows must not silently override
`--build-name` or `--build-number`. The repository does **not yet** support
independent build numbers per app identity.

**TARGET:** Preserve one authoritative `X.Y.Z` while allowing environment-/
platform-specific `BBB` values **when needed**. The approved numeric value
for each build must be explicit, reviewable, reproducible, and present in its
manifest, source/configuration evidence, and built artifact.

**OPEN implementation decision:** Whether to retain the shared `pubspec.yaml`
number as a default, introduce a reviewed per-identity version/build manifest,
or another deterministic allocator. Existing checks may be changed only by
reviewed, tested changes—not bypassed using command-line overrides.

**CURRENT policy conflict to reconcile:** `RELEASE_POLICY.md` §7.3 option A
currently requires raising the build number through a reviewed edit on **every
merge into `staging`**, including documentation-only merges, with a required
pre-merge check described but not fully implemented. That policy is broader
than the new per-application-distributable-build concept. Reconcile it
explicitly before implementation; neither requirement can silently replace
the other.

## 5. Environment identity and human-visible naming

**DECIDED:** Staging and production are fundamentally different operational
use cases. The environment must be immediately visible to a person looking
at an installed application or a distributable filename.

**DECIDED naming rule:** Production is the unqualified user-facing default.
Only staging receives a visible suffix. Explicit `prd` / `stg` identifiers
are welcome in **internal** technical metadata, CI, manifests, and logging.

| Property | Production | Staging |
| --- | --- | --- |
| **Currently retained display name** | `Cadena Bitcoin` | **Target:** `Cadena Bitcoin stg` |
| **Target icon** | Existing full-color icon | Black-and-white variant of the **same** icon |
| **User-facing environment suffix** | None | ` stg` for display name; `-stg` for files/labels |
| **Internal environment shorthand** | `prd` | `stg` |
| **Bitcoin network** | Mainnet | Signet |
| **Backend** | Production | Staging |
| **Install/store identity** | Production package/bundle ID | Separate staging package/bundle ID |

### 5.1 Branding is deliberately frozen

**CURRENT observation (2026-11-24):**

- Android launcher name: `Cadena Bitcoin`.
- Apple TestFlight application name: `Cadena Bitcoin`.
- Google Play listing: `Cadena DLC Signer`.
- Staging launcher name in the audited source: `Cadena Signer STAGING`
  (on both platforms)—**not** yet the desired `Cadena Bitcoin stg`.
- Current artifact base-name convention: `cadena-signer`.

**DECIDED:** Do **not** rebrand or rename the artifact base name during this
versioning discussion. The preferred future consumer brand might be
`Cadena Signer`, but **Kevin must decide**; do not present that as approved.
In the meantime retain existing production `Cadena Bitcoin` and the
`cadena-signer` artifact base. The target staging display name is
`Cadena Bitcoin stg` **under the existing brand**, subject to the eventual
branding decision. No branding-related code change is authorized by this
document.

### 5.2 Static icon and display-name selection

**DECIDED design target:** Include two distinct icon assets and select one at
build time from the **same selected environment** used for network/backend
configuration. The full-color production icon and monochrome staging icon
must never be selected independently of environment identity. The same
requirement applies to the native launcher label. Official release
verification should inspect both name and icon/configuration mapping.

**CURRENT:** Android uses Gradle `manifestPlaceholders["appLabel"]` for flavor
labels; iOS uses `APP_DISPLAY_NAME` in `ios/Flutter/Flavor-*.xcconfig`.
There is presently only one icon resource family shared by flavors: Android
`mipmap-*/ic_launcher.jpg` and iOS `AppIcon.appiconset`. This change is
**not implemented**. Icon selection uses native build resources/asset catalog
settings, so it cannot be achieved merely by reading JSON at runtime.

### 5.3 Qualifying a human-readable version

The user wants an environment indication **when discussing a version**, not
only when reading an artifact filename.

**DECIDED direction (human-readable, not a vendor version field):**

| Context | Production | Staging |
| --- | --- | --- |
| Numeric product version, common to both | `1.2.3` | `1.2.3` |
| Environment-qualified display | `v1.2.3` | `v1.2.3-stg` |
| Optional build-inclusive display | `v1.2.3+10203001` | `v1.2.3-stg+10203001` |
| OS product-version field | `1.2.3` | `1.2.3` |

`v` and `-stg` here are **presentation/technical labels**, not part of
`CFBundleShortVersionString`, Android `versionName`, or `pubspec.yaml`'s
`X.Y.Z`. This vocabulary is a target naming convention; the exact About-screen
layout and release-tag syntax are **not yet implemented or authorized**.

### 5.4 The `-rc.N` proposal is not adopted as a user-facing convention

**CURRENT legacy release policy:** `RELEASE_POLICY.md` and the previous
versioning document define staging release candidates as `vX.Y.Z-rc.N`
and production releases as `vX.Y.Z`; `-rc.N` is not placed in the app's
numeric product version. In current compile manifests, `release_id` is
`null`; candidate tags and automation were not implemented in the supplied
versioning audit.

**LATEST decision:** The user sees **no value in an `-rc.N` suffix that cannot
appear in the actual vendor-facing product version** and does not want to
adopt it as the primary naming mechanism. Do not introduce `-rc.N` into new
filenames, About screens, or the proposed environment-qualified version.

**OPEN policy reconciliation:** `-rc.N` still appears in existing policy,
validators, and requirements. Removing or replacing its *governance*
semantics requires a separate explicit policy decision, including how an
approved/tested build is named and linked to a particular commit. Until that
change is reviewed, **do not silently disable existing validation**. Build
number, source tree, release record, and explicit approval can provide
traceability, but their exact replacement for the legacy `release_id` is not
yet specified.

### 5.5 Current application identifiers and Firebase registration inventory (2026-11-25)

**CURRENT, verified in the repository:** These are the established OS/store
application identifiers. This table records existing identities, **not** a
request to rename them. Platform identity is independent of application display
name, Kotlin namespace, product version, and Firebase project.

| Platform | Environment | OS/store application identifier |
| --- | --- | --- |
| Android | Production | `com.cadenabitcoin.mobile.signer` |
| Android | Staging | `com.cadenabitcoin.mobile.signer.staging` |
| iOS | Production | `com.app.cadenabitcoin` |
| iOS | Staging | `com.app.cadenabitcoin.staging` |

The Android **Kotlin namespace** is `com.app.cadenabitcoin` for both
flavors. It is a code namespace, **not** Android's installed `applicationId`.
The Android production identifier is the existing Google Play application's
package identity, deliberately aligned in Issue #72. The iOS production bundle
identifier is the existing App Store Connect application's identity. Neither
should be changed merely to make cross-platform identifier strings equal.

**CURRENT, reported Firebase Console state and verified against downloaded
local configuration for iOS:** The existing Firebase registrations retain
historical application identifiers:

| Firebase project | Platform | Existing registered package/bundle identifier | Matches current app? |
| --- | --- | --- | --- |
| `signer-app-ca780` (production) | Android | `com.app.cadenabitcoin` | **No** |
| `signer-app-ca780` (production) | iOS | `com.app.cadenabitcoin` | **Yes** |
| `signer-app-staging` (staging) | Android | `com.app.cadenabitcoin` | **No** |
| `signer-app-staging` (staging) | iOS | `com.app.cadenabitcoin` | **No** |

These Firebase entries are **legacy registrations, not evidence that the
current repository application IDs should be changed**. Historic Issue #110
(2026-11-19) explicitly requested that the staging Firebase iOS registration
reuse the then-existing Apple production bundle ID. Earlier Android Firebase
registrations similarly reused `com.app.cadenabitcoin` because they predated
Android flavor/package-ID separation (Issues #27/#28). Issue #65 introduced
separate Android/iOS staging identities; Issue #72 aligned the Android
production ID with the published Play package. Those changes and the Firebase
workstreams were not subsequently reconciled. The reasoning for the iOS reuse
beyond using an existing Apple identity was not fully documented.

**CAUTION:** Firebase projects (`signer-app-staging`, `signer-app-ca780`), the
Firebase-registered platform package/bundle identifiers, and Firebase's own
unique per-app identifiers are **different categories of identifier**. The
same package/bundle string may appear on Android and Apple without a
cross-platform collision, but a configuration consumed by a particular build
must refer to the **correct platform-specific installed application**.

**CURRENT application integration:** The audited `development` source has
no active Firebase SDK integration or Firebase client configuration files
tracked. Its successful iOS TestFlight build intentionally carried **no**
`aps-environment` entitlement. Existing Firebase registrations should **not**
be deleted or altered on the assumption that they are erroneous: their
historical use and any external/backend consumers first need to be audited.

**TARGET — separate Firebase management workstream (not implemented):**
Establish one auditable configuration/registration matrix covering Android
and iOS in both staging and production; map each built application to the
intended Firebase project and Firebase app identity; verify selected client
configuration against its actual Android `applicationId` or iOS bundle ID;
reconcile legacy registrations additively before considering retirement;
coordinate Android/iOS SDK, APNs, push-entitlement and backend FCM integrations;
and test token registration, notification delivery, update/recovery behavior,
and optional Firebase-free open-source builds. Preserve access controls and
credential custody for provider-side keys. This work must reconcile Issues
#27, #28, #30, #71, #110 and the cross-platform umbrella #54. A separate
implementation plan and reviewed GitHub issue ownership are required; this
versioning document does not authorize changing Firebase, Apple, or CI.

## 6. Artifact naming and distribution formats

**DECIDED:** Retain the established artifact filename base **`cadena-signer`**.
Avoid a user-facing `-prod` or `-prd` suffix. Append `-stg` to files intended
for the staging environment. Technical manifests may still use full
`production`/`staging` variant names.

### 6.1 Short illustrative names

| Platform | Environment | Format | Illustrative short name |
| --- | --- | --- | --- |
| Android | Staging | APK | `cadena-signer-stg.apk` |
| Android | Production | APK | `cadena-signer.apk` |
| Android | Production | AAB | `cadena-signer.aab` |
| iOS | Staging | IPA | `cadena-signer-stg.ipa` |
| iOS | Production | IPA | `cadena-signer.ipa` |

- **Android staging:** APK for installation/testing; no staging AAB is required.
- **Android production:** APK may be generated for approved direct testing;
  AAB is the intended Google Play publishing format. The APK and AAB should
  agree on product version, build number, package ID, and source/configuration
  family where built as paired artifacts.
- **iOS staging:** signed IPA uploaded to the **staging** application's
  App Store Connect/TestFlight identity. Testers install using TestFlight,
  not by normally downloading an IPA.
- **iOS production:** production-signed IPA may first be distributed to
  **internal TestFlight** testers under the production app, then the **same
  accepted build** may be submitted for public App Store review without a
  needless rebuild. TestFlight access and public App Store availability are
  distinct release states.

### 6.2 Versioned filename proposals

Short names above are not enough for custody or repeated builds. **PROPOSED**
human-facing distributable filenames (no extra production suffix):

```text
cadena-signer-stg-1.2.3+10203007.apk
cadena-signer-1.2.3+10203007.apk
cadena-signer-1.2.3+10203007.aab
cadena-signer-stg-1.2.3+10203007.ipa
cadena-signer-1.2.3+10203007.ipa
```

For storage, CI, audit, or concurrent delivery, **also** include platform,
commit abbreviation, run/attempt identifier, or an equivalent collision-proof
identity, and always store the manifest and hash alongside the artifact.
The exact canonical file-name grammar is **OPEN**; do not overwrite the
existing `tool/build_manifest.py name` behavior before its tests and its
manifest schema are updated together.

**CURRENT:** The older canonical name includes the literal environment and
platform, e.g.:

```text
cadena-signer-production-1.0.3+1000034-android-apk-7b63c97-run39237471969.1.apk
```

That *internal* convention is not evidence that users must see `production`
in their filename. Migration to short user-facing forms must preserve
traceability and avoid collisions.

## 7. Build-time static configuration and open-source verification

**DECIDED:** The official staging/production differences must be selected
from static configuration files. We want **verifiability**, not a technical
prohibition on users modifying open-source software.

### 7.1 Current sources and consumers

| Input | Current location and behavior |
| --- | --- |
| Environment | `APP_ENV` in `config/build/{staging,production}.json` → `BuildConfig` via `--dart-define-from-file` |
| Backend base URL | `API_BASE_URL` in JSON, also duplicated as hardcoded Dart constants in `lib/config/build_config.dart` |
| Bitcoin network | `NETWORK_ENVIRONMENT`, `USE_TESTNET` in JSON; compile-time consistency checks in `BuildConfig` |
| Android ID | Gradle application ID with staging `applicationIdSuffix`, separate install identity |
| iOS ID | `PRODUCT_BUNDLE_IDENTIFIER` in `ios/Flutter/Flavor-*.xcconfig`, separate install identity |
| Android display label | Gradle flavor placeholders |
| iOS display label | Flavor `.xcconfig` / `Info.plist` |
| Icons | Native Android/iOS icon assets; currently identical across flavors |
| Rust network | Network string passed from `BuildConfig` through Dart FFI to Rust `init_with_entropy` |

**CURRENT:** BuildConfig rejects missing/contradictory environment values;
flavor, URL, and Signet/Mainnet combination are checked. The backend URL JSON
is a **cross-check**, not yet the sole source of truth, because the two URLs
are also embedded in Dart code. Source, native build settings, and Rust
parameters must be auditable as one configuration chain.

**TARGET:** One explicit build-environment choice must consistently determine
network, backend, native app identity, display name, icon, and Rust network
parameter. Deterministic verification must make it possible to establish
which settings an **official distributed binary** uses. The user is free to
fork the source, change settings, and sign a different binary; the official
publisher must simply avoid misrepresenting that altered binary as an
approved Cadena release.

### 7.2 Runtime endpoint configuration — future, separate work

**CURRENT:** Individual API paths are hardcoded in
`lib/services/dataService/apiService.dart`. They are mostly appended to a
common base URL by `DataService`; `/dlca/v0/` is repeated rather than
centrally defined. No general endpoint lookup/fallback system is active.

`lib/models/appVersionEPModel.dart` already parses an endpoint dictionary
with keys inherited from the earlier reference implementation, including:
`GET_SERVICE_VERSION_INFO`, `GET_XPUB_VALIDATION`,
`GET_USER_OFFER_DLC_IDS_POLL`, `GET_USER_SIGREQS_BY_ID_LIST`,
`GET_USER_RELATED_DLC_BY_ID`, and `POST_OFFER_DLC_SIGNATURES`.
The fetched endpoints are **not currently used** for request routing.

**FUTURE IDEA, NOT APPROVED FOR IMPLEMENTATION:** A QR code may eventually
carry an endpoint dictionary (and perhaps a backend URL) that the user can
import, inspect, and select. If implemented, explicitly distinguish:

- the configuration with which an **official artifact was built**;
- the **effective runtime configuration** after any user-selected override;
- the claimed **origin/verification** of the imported endpoint information.

User control is legitimate; self-reported runtime labels alone cannot
cryptographically prove what a modified executable does. An official binary's
provenance and any active override should be independently inspectable.

**Separate security investigation required:** The audit reported a
not-yet-runtime-reproduced possible QR pairing URL redirection involving
`upgradeURL`, an XPUB, and a bearer JWT. This is not part of versioning or
naming implementation and must not be conflated with an approved endpoint
import feature. Record and investigate it independently.

## 8. Store identities, upload floors, and release ledgers

### 8.1 Existing store records

**CURRENT historic evidence (as of 2026-11-24):**

| Store/platform | Identity | Version / build | Distribution state |
| --- | --- | --- | --- |
| Google Play, Android | `com.cadenabitcoin.mobile.signer` | `1.0.3` / `1000034` | Previously fully rolled out; recorded 2026-10-19 |
| Google Play, Android | `com.cadenabitcoin.mobile.signer` | `1.0.4` / `1000035` | Published; ledger entry recorded 2026-11-04 |
| App Store Connect, iOS | `com.app.cadenabitcoin` | `1.0.4` / `1000035` | **Internal TestFlight Testing**, not public App Store publication |
| iOS staging | `com.app.cadenabitcoin.staging` (target configured identity) | None confirmed as uploaded | Staging App Store Connect/TestFlight record not yet established |

Successful hosted iOS sign/verify/upload: GitHub Actions run
`45221165334` on 2026-11-23, release record
`docs/release-records/ios-1.0.4-1000035.md`, closeout PR #137
(merged). **Authorization E was consumed and withdrawn.** The unsigned
archive of that successful run was preserved locally and SHA-256 verified;
the signed iOS IPA itself was not retained as an ordinary publicly
accessible binary. The App Store Connect build is an actual consumed
**TestFlight** build identity even though it is not publicly released.

### 8.2 Existing `published_versions.json` ledger

**CURRENT:** `config/release/published_versions.json` records versions
**confirmed as published** in a store and establishes the published floor.
It did not record internal TestFlight iOS builds or staging APKs. The
existing `tool/build_manifest.py gate --channel production` checks at least:

1. that the build number is above the applicable published floor; and
2. that Android production uses the published Google Play application ID.

It also needs the correct signing lineage for an actual update. Compile-
validation builds are intentionally not store releases and may be built
at a number that is already published.

At `1.0.4+1000035`, the Android production version floor check intentionally
fails because Google Play has already published `1000035`. Its configured
production package ID matches the established Play package, so that
particular gate condition is satisfied.

**OPEN design improvement:** A **consumed-upload/build-number ledger** should
be distinguished from the **publicly published-version ledger**. TestFlight
uploads consume Apple build identities; internal Play testing may also
consume numbers, even when not in a public production track. Do not label
TestFlight as publicly published merely to populate the existing ledger.
Per-application numbering needs a store-aware history that prevents
accidental reuse while retaining the current public-publication history.

Ledger entries are factual records after store confirmation; they must not
themselves authorize an upload or publication.

### 8.3 Per-identity update rules

- Android/Google Play: `versionCode` must satisfy Play's update progression
  and maximum (`2100000000`); package name and signing lineage must match the
  intended update identity. A staging package is a **separate** application.
- iOS/App Store Connect: product version is numeric `X.Y.Z` and build
  number is a permitted numeric build string. The same combination of
  bundle identity, product version, and build number cannot represent a
  second different accepted build. A staging bundle ID is a separate app.
- **Conservative internal rule:** once a build has been accepted by a store,
  assigned to a signed release operation, or otherwise intentionally
  consumed, do not reuse that build identity for different content.
- A test build that was never uploaded does **not** automatically become a
  published version; its internal allocation treatment is part of the
  outstanding counter-reservation design.

## 9. Release promotion and environment-specific validation

**DECIDED target:** Staging is the place to validate functionality against
Signet and the staging backend before a corresponding public production
release. Production-configured builds may **also** be validated privately
before publication:

```text
functional source/version
    ├── Android staging APK          → direct staging testing
    ├── iOS staging IPA              → staging App Store Connect / TestFlight
    ├── Android production APK       → authorized production-config testing
    ├── Android production AAB       → Google Play submission
    └── iOS production IPA           → production App Store Connect
                                         ├── internal TestFlight
                                         └── App Store review/public release
```

The production IPA for TestFlight and App Store should, when accepted by
Apple, be **one retained/uploaded binary identity**, not an untracked
rebuild. There is no requirement to generate an Android staging AAB.

**IMPORTANT:** Staging/production have different config, package identities,
and compiled artifacts, even with the **same functional source tree**.
“Tested in staging” therefore proves functional source and behavior in the
staging context; the eventual production configuration and binary still
need their own validation appropriate to Mainnet risk.

**CURRENT versus target:** Existing documentation describes promotion
through `development → staging → production`, but the `staging-before-
production` rule is not yet fully expressed/enforced in
`RELEASE_POLICY.md`. The November 2026 first iOS TestFlight upload was a
one-time, production-configured exception under Issue #71, **not** proof
that iOS staging delivery is operational. The hosted signing workflow in
the November 24 audit was fixed to production and needs controlled
per-environment support and new authorizations before staging signing.

### 9.1 Historical candidate and source-tree rules

**CURRENT legacy documentation:** The prior release policy uses
`vX.Y.Z-rc.N` for staging release candidates and `vX.Y.Z` for a production
release; each release identifier must name an immutable commit. Candidate
withdrawal consumes its identifier/build number. This is a policy history,
**not** an approved new product-version format; see §5.4 for the user
preference against relying on `-rc.N`.

A promotion through a GitHub merge can change the commit SHA without
changing the source tree. For example, with a production merge commit
`<p>`, check its tree against the promoted staging second-parent tree:

```bash
git rev-parse <p>^{tree} <p>^2^{tree}
```

The old document recorded equal trees for the first promotion
`fceeb66` (PR #75) and its staging source `e198139` (tree `2eff33b0…`),
and for staging `a4df412` (PR #77) versus development `465a367`
(tree `2af980a3…`). Equal trees demonstrate equal content, **not** tester
sign-off, binary equality, release approval, or signing provenance.
Promotion checks remain incompletely automated and must not be asserted as
already enforced.

A transient delivery retry of a **verified retained artifact** should
operate on that **same artifact**, not silently recompile it. An earlier
failure before a verified artifact exists may require a fresh build; the
resulting build/allocation semantics must follow the approved release policy.

### 9.2 Staging iterations and production promotion

**DECIDED design target:** A product version may undergo multiple staging iterations before being accepted and published as a production release.

Each iteration represents a distinct build of the same upcoming product version.

The product version remains unchanged between staging iterations. The build number identifies the iteration and must advance whenever a new staging application build is intended to replace a previously accepted or distributed build of the same application identity.

#### Example: Product version 1.0.6

Assume product version `1.0.5` has already been publicly released on Android and iOS.

The next intended product release is `1.0.6`.

| Date | Operation | Product version | Build sequence | Numeric build number |
| --- | --- | --- | --- | --- |
| 2026-11-25 | Development → Staging | `1.0.6` | `001` | `10006001` |
| 2026-11-26 | Development → Staging | `1.0.6` | `002` | `10006002` |
| 2026-11-28 | Development → Staging | `1.0.6` | `003` | `10006003` |
| 2026-11-30 | Staging → Production | `1.0.6` | `003` | `10006003` |

The numeric values illustrate the proposed `MMmmppBBB` encoding from Section 4.

In this example, equivalent Android and iOS staging builds deliberately use the same build sequence. Their separate application identities permit independent sequences when necessary.

The first three operations produce successive testing iterations of the upcoming `1.0.6` release.

The fourth operation promotes the accepted third iteration into production.

#### Staging build rules

1. Merging approved functional changes from `development` into `staging` initiates a new staging build.
2. The product version remains `1.0.6` until another product version is explicitly selected.
3. A new staging iteration receives an appropriate, previously unused numeric build number for each affected application identity.
4. Android and iOS may share the same build number when their allocations permit it.
5. Every build retains its source revision, configuration, application identity, and verification evidence.
6. Staging builds remain distinguishable from production through their application identities, environment configuration, naming, and icon.
7. A CI execution retry does not itself require a new build number unless the resulting artifact must receive a new store-facing build identity.
8. A previously accepted store build identity must not be reused for different application content.

The existing reviewed-version-change policy remains authoritative until the build-number allocation mechanism and automated checks are implemented and approved.

#### Production promotion

Production promotion selects an accepted staging iteration.

The promoted production application must:

- retain the accepted product version;
- preferably retain the accepted staging iteration's build number, provided that number is valid and unused for the production application identity;
- preserve the accepted functional source content;
- use production-specific configuration, application identifiers, assets, and signing credentials;
- pass the production-specific verification and release gates.

For the example above:

**Accepted staging iteration:**

`1.0.6+10006003`

**Resulting production release:**

`1.0.6+10006003`

**Public product version:**

`1.0.6`

The resulting production binaries are independently compiled and signed. They are not copies of the staging binaries.

The production merge must not introduce untested functional changes. The promoted source tree must correspond to the accepted staging revision, subject to the applicable promotion and verification rules.

Production-specific store build-number requirements remain authoritative. If a production identity requires a different build number, that exception must be explicitly recorded and validated rather than silently changing the accepted release identity.

#### Completion of the release cycle

Once product version `1.0.6` has been publicly released, its production identity becomes immutable for historical and audit purposes.

Subsequent development intended for another functional release must select an appropriate new product version, such as `1.0.7`.

Existing installations receive updates according to their platform-specific application identity, signing lineage, and build-number progression.

**OPEN implementation requirement:** Establish automatic validation of staging build-number progression, store-upload consumption, and promotion consistency. The current shared `pubspec.yaml` version mechanism does not, by itself, implement these lifecycle guarantees.

## 10. Manifest, integrity, and verification architecture

The manifest format and checks described here predate the proposed naming
transition. Preserve these verifications while adapting them.

### 10.1 Build evidence and identifiers

**CURRENT:** `.github/workflows/build-variants.yml` generates
`evidence/<variant>.txt` and `evidence/<variant>.manifest.json` using
`tool/verify_artifact.sh` and `tool/build_manifest.py create`. The schema is
`cadena-build-manifest/1`. The GitHub CI build identifier is
`<run-id>.<attempt>:<variant>`; it changes on each execution but does **not**
change the app's numeric build number.

The manifest contains or derives:

| Section | Required evidence |
| --- | --- |
| Variant/application | Environment, platform, kind, native package/bundle ID, display name |
| Source | Commit SHA, ref, event, recorded release identifier where applicable |
| CI | Repository, workflow, run ID/attempt, URL, execution identifier |
| Version | `pubspec` product/build values, platform product/build values |
| Configuration | Selected config file, SHA-256, build command, actual environment checks |
| Toolchain | Flutter/Dart/Java or Xcode/SDK/CocoaPods versions, runner and tools |
| Native libraries | SHA-256 of recorded Rust artifacts for the relevant ABIs/platforms |
| Artifact | Canonical name, type, SHA-256, digest basis, byte size |
| Signing | Status, signer certificate/fingerprint, signing authority evidence |
| Distribution | Classification, distributable/retained flags, upload/publication status where recorded |
| Verification/gates | Known issues, ledger-derived minimums, validation outcome |

**Exact digest semantics matter:** APK/AAB/IPA hashes identify files. The
unsigned iOS `Runner.app` is a directory: the compile-validation manifest
uses a **directory-manifest digest** (sorted content hashes), not an IPA
file digest. A signed IPA must be separately identified by its exact SHA-256.
Do not compare different digest kinds as though they were interchangeable.

### 10.2 Signing classifications

The preexisting compile-manifest machinery distinguishes:

| Status | Meaning |
| --- | --- |
| `unsigned` | iOS compile-only, no codesign |
| `debug` | Android debug key, not an official distributable release |
| `release` | Official signing identity with recorded certificate evidence |

`unsigned` and `debug` cannot be represented as official signed releases.
`release-candidate`/`release` classifications or `distributable: true` must
not bypass an applicable version floor or application-ID mismatch.

**Current-status caveat:** The original versioning document said no CI
build signs/uploads; **that is outdated for iOS** as of successful hosted
run `45221165334`. The independent iOS signing/verification/upload workflow
and `docs/release-records/ios-1.0.4-1000035.md` now provide evidence for an
official **internal TestFlight** upload. The compile-validation manifests
still follow their distinct schema/classification; do not claim that the
hosted signer automatically uses exactly the same manifest format.

### 10.3 Existing verifier protections

`tool/verify_version.sh`, `tool/verify_artifact.sh`, and
`tool/build_manifest.py verify` check consistency between source,
configuration, build metadata, and actual built artifact. Existing rejection
rules cover, among other things:

- missing/unknown manifest fields and malformed source or run identities;
- variant/branch/environment mismatch, including staging versus production;
- version mismatch among `pubspec.yaml`, platform values, and manifest;
- Google Play version-code overflow;
- package/name/configuration mismatch or changed configuration digests;
- unapproved build-command overrides;
- missing toolchain/native-library digests;
- wrong artifact digest kind or canonical filename;
- contradictory signing, classification, and distribution states;
- unreconciled published floors / known issue flags; and
- mismatched text and JSON evidence.

`tool/build_manifest.py verify-dir` and `tool/check_verdict.sh` validate the
required variants in a run, cross-variant source/version consistency, and
paired Android production APK/AAB update-family agreement. Existing
`-rc.N` release-id checks are **legacy requirements pending policy review**,
not approved extensions to numeric product versions.

The versioning migration must **update these tools and their tests together**,
not simply remove validations to make new numbers or names pass.

### 10.4 Recorded provenance versus independently authenticated provenance

A matching hash proves that the file matches **the artifact described by
that manifest**, assuming the manifest is trusted. Commit, runner,
configuration, and compiler entries are workflow-recorded claims; an
unauthenticated manifest does not cryptographically establish that the
binary really came from the claimed source. Flutter AOT output need not be
bit-reproducible across machines, so a different digest after an independent
rebuild is not by itself evidence of fraud.

Verification should therefore include:

1. hash the acquired artifact and compare its exact file/directory digest;
2. obtain authoritative workflow evidence/manifest from the intended run;
3. verify source/configuration against the claimed commit using the tools;
4. examine platform package/bundle IDs, environment, version, and signing
   certificate or official store-signing lineage;
5. check the release record, authorization, and actual distribution state.

Signed attestations from a workflow identity would provide stronger
cryptographically authenticated provenance and remain an **OPEN** separately
authorized improvement.

## 11. Retention, custody, and historical tests

### 11.1 Encrypted retained artifacts

**CURRENT:** The Stage 2 design under Issue #54 permits verified artifacts
to be retained encrypted to custodian public keys
(`docs/RETAINED_ARTIFACTS.md`). Public GitHub Actions output contains
ciphertext/checksums/manifests, not distributable plaintext binaries.
`config/release/artifact_recipients.txt` governs recipients through
reviewed changes. The retained-artifact manifest
(`cadena-retained-artifact/1`) is distinct from the compile-build manifest.

Canonical artifact names must remain collision-resistant, retained files
must travel with verification evidence, and debug-signed Android APKs must
not be described as official update-compatible releases. A production-
configured debug-signed evaluation APK is **not** interchangeable with a
store-signed update, even if it carries the production application ID.

### 11.2 First successful iOS hosted delivery evidence

- **Version:** `1.0.4+1000035` (legacy numbering).
- **Application:** production iOS `com.app.cadenabitcoin` (Mainnet).
- **GitHub Actions run:** `45221165334`; Apple TestFlight internal group
  `Cadena Internal Testing` received the build, reported as **Testing**.
- **Release record:** `docs/release-records/ios-1.0.4-1000035.md`.
- **Authorization:** E executed once, then withdrawn in merged PR #137;
  no rerun under that authorization.
- **Local unsigned archive:** `~/Downloads/g2s-45221165334-unsigned-archive/`;
  `Runner.xcarchive.tar` SHA-256
  `13687dd0e6f711d8b3b632f65c750efc72198331cb066e1dec127aafc7e09572`;
  local original GitHub ZIP and tar were verified.
- **Signed IPA:** verification and upload were successful; the release
  record contains its exact SHA-256. Do not conflate it with the unsigned
  `.xcarchive.tar` or claim a retained IPA file exists merely because the
  digest was recorded.
- **Evidence retention:** the GitHub evidence artifacts were reported as
  available through 2026-12-23; make independent custody copies before
  expiration if required. Artifact retention is not publication status.

### 11.3 Historical Issue #69 transition test

The previous document proposed an isolated disposable branch
`test/69-version-transition` to validate an old `1.0.3+1000035`
transition without changing `development`, `staging`, or `production`.
That exercise was authorized only within its historical context and was
**not** permission to change the current official version. Preserve its
record; do not reuse its example as instructions for the new scheme.

## 12. Implementation status and work remaining

| Area | Status at this document's preparation | Required next action |
| --- | --- | --- |
| One cross-platform functional `X.Y.Z` | **DECIDED**; shared `pubspec` currently used | Preserve through migration |
| `MMmmppBBB` build encoding | **DECIDED design target**, not implemented | Define allocator/validators and migrate at approved baseline |
| Per-platform/app-identity build sequences | **DECIDED**, not supported by current shared build number | Design reviewed source of build-number truth and concurrency rules |
| Production no suffix; staging `-stg` | **DECIDED human-facing convention** | Apply to end-user artifact names and UI metadata |
| Internal `prd` / `stg` | **PERMITTED** shorthand | No need to rewrite current `production`/`staging` config keys |
| Artifact base `cadena-signer` | **DECIDED retain** | Keep unchanged |
| Production app name `Cadena Bitcoin` | **CURRENT / retain pending branding** | Kevin decides any rebrand |
| Staging app name `Cadena Bitcoin stg` | **DECIDED target**, not implemented | Change Android/iOS flavor labels after approval |
| Separate color/monochrome icons | **DECIDED target**, not implemented | Add native assets and build/verification wiring |
| Backend/chain static environment selection | **CURRENT partly implemented** | Remove duplicated URL sources without weakening verifiability |
| Android/iOS separate app identities | **CURRENT configured** | Complete Apple staging registration and TestFlight delivery (#71) |
| iOS production TestFlight upload | **DONE once** | Preserve release evidence; it is not public publication |
| iOS staging TestFlight upload | **NOT DONE** | Complete Issue #71 and associated Apple prerequisites |
| Staging validation before public production release | **DECIDED target**; enforcement not established | Amend release policy and tests |
| `-rc.N` governance/tags | **LEGACY / unresolved** | Explicitly reconcile or replace in `RELEASE_POLICY.md` |
| Uploaded/consumed build ledger | **OPEN** | Keep separate from published-version ledger |
| Google Play signing lineage / future releases | **Requires ongoing verification** | Use #66/#72 records and actual Play Console data |
| QR endpoint dictionary import | **FUTURE concept only** | Design after endpoint audit/security defect investigation |
| Authenticated provenance attestations | **OPEN** | Separate, reviewed security change if desired |

### 12.1 Ordered policy-and-tool change requirements (not an execution order)

Before the new convention is considered operational:

1. Amend `docs/RELEASE_POLICY.md` to reconcile current §7.3 and `-rc.N`
   candidate rules with the chosen model; obtain normal approvals.
2. Set an approved transition product version and verify store floors for
   all live identities; preserve historical releases as legacy data.
3. Implement a reviewed, deterministic source and reservation policy for
   per-identity `BBB` allocation, supporting CI concurrency and store
   acknowledgements without reuse.
4. Update build manifests, release gates, artifact-name generator,
   `pubspec`/platform mapping, and their verification tests consistently.
5. Verify native labels/icons, chain/backend selection, and separately
   installable identities against the **built** artifacts, not just config
   declarations.
6. Document staged functional/Signet testing, production-configured
   TestFlight validation, and public-release authorization independently.
7. Maintain authenticated custody and retain evidence for every official
   signed release operation.

**This is a handoff and policy-development document, not an instruction to
start these changes now.** GitHub issue updates were explicitly paused while
versioning and naming were discussed.

## 13. Existing verification commands (current repository)

```bash
tool/test_release_versioning.sh
tool/test_release_triggers.sh
tool/verify_version.sh
tool/build_manifest.py verify M.json --repo . --evidence M.txt
tool/build_manifest.py check-file M.json app-production-release.apk
tool/build_manifest.py gate --channel production
```

The original versioning tests run in the `plan` job of
`.github/workflows/build-variants.yml` and were designed with mutation
checks for failure behavior. These commands describe the **existing
implementation**. They do **not yet enforce** the newly decided
`MMmmppBBB`, per-application counters, staging naming, or icon rules.

## 14. Decision log

| Date | Topic | Recorded conclusion |
| --- | --- | --- |
| 2026-11-17 | Existing repository version bump | Policy §7.3 option A: reviewed `pubspec.yaml` change before staging merge; required check not yet active |
| 2026-11-23 | iOS hosted upload | Production `1.0.4+1000035` reached internal TestFlight; legacy numbering, Authorization E |
| 2026-11-24 | Product version | Same functional `X.Y.Z` across Android, iOS, possible desktop, staging and production |
| 2026-11-24 | Build number | Proposed fixed-width decimal `MMmmppBBB`; 999 per product version per app identity; no global uniqueness |
| 2026-11-24 | Migration | Prospective clean transition, tentatively `1.1.0+10100001`; no rewriting history or resetting store upload floors |
| 2026-11-24 | Visible environment | Production unqualified; staging indicated by `stg` in display name, label, artifact filename and monochrome icon |
| 2026-11-24 | Branding | Keep `Cadena Bitcoin` in production for now; proposed `Cadena Signer` awaits Kevin; keep `cadena-signer` artifact stem |
| 2026-11-24 | Release candidates | No benefit seen in vendor-invisible `-rc.N`; legacy policy usage remains to be explicitly reconciled |
| 2026-11-24 | Configuration | Static, auditable official build configuration; open-source forks/overrides are allowed; independent artifact verification is the priority |
| 2026-11-25 | Staging version lifecycle | Multiple staging iterations retain the same upcoming product version `X.Y.Z`, with increasing build numbers. An accepted staging iteration is promoted to production without changing its product version; its build number should also be retained when valid for the production identity. |
---

**End of proposed replacement.** Preserve the existing committed version
until its normative rules and implementation have been reviewed together.