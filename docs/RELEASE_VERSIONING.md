# Release versioning: the entry point

How the Cadena Signer is versioned, and where each rule is specified and implemented. **This page is
an entry point, not a second specification.** The requirements are the decisions of the adopted
release-framework specification ([specification book](release-process/index.adoc)); what the
repository does today is the [as-built overview](70-state/as-built.adoc); the procedures are the
runbooks. Where this page and the specification differ, the specification governs.

**Status: reconciled 2026-11-29 (WP-C3).** It replaces the text of 2026-11-17, which described the
pre-Magic procedure (a person edits `pubspec.yaml` on every merge into `staging`; `vX.Y.Z-rc.N`
identifiers). That text and two unmerged proposals are kept unchanged, as history, in the
[archive](90-archive/index.adoc). The path of this file stays because workflows and tools cite it.

## The binding rules

| Rule | Decision |
|---|---|
| One semantic product version `X.Y.Z` for all platforms and environments. Environment-specific application identities and configuration stay distinct; they are not separate versions. | `DEC-31`, `DEC-38` |
| One authoritative committed version declaration: `version:` in `pubspec.yaml`. Its build number is the **floor** of the allocated sequence, not the current build number. Android and iOS read the same name and build number, with no override on the command line. | `DEC-38`; `tool/verify_version.sh` |
| The numerical build number encodes the version and a development revision, `XX.YY.ZZ.RRR` (for example `1.0.5` revision 5 is `10005005`). One shared sequence for all platforms and environments. | `DEC-30`, `DEC-31` |
| **Magic** is the sole routine allocator of new build numbers. It allocates before it compiles and records the number as a git tag `magic/X.Y.Z+N` at the source commit. | `DEC-32`; `tool/magic.py`, `docs/60-operations/magic-runbook.adoc` |
| An allocated build number is **never reused**, whatever happens to the attempt: a failed, cancelled, refused or unintended delivery consumes it. Recovery is a new allocation. (This is the rule of the ALLOCATION by Magic for staging. The production iOS delivery allocates nothing: it inherits the accepted number and may repeat it after an operational failure, `DEC-45`.) | `DEC-32`, `DEC-13`; the `inherit` job and `check-promotion` refuse a version that already reached `staging` under an `AUTHORIZED` record |
| A **staging promotion inherits** the version of the **explicitly selected, successfully published Magic build**. It allocates nothing and edits no `pubspec.yaml`. | `DEC-33`; `tool/staging_inheritance.py`, `docs/IOS_STAGING_DELIVERY.md` |
| A **production promotion inherits** the version of the **specifically identified, accepted staging delivery**. It allocates nothing and does not consult the development counter. | `DEC-34`; not implemented (see the [production baseline](70-state/production-baseline.adoc)) |
| The `vX.Y.Z-rc.N` release candidate counter does not exist. | `DEC-29` |
| History is not rewritten and no store floor is reset: Magic continues the sequence from the highest build number already used on any platform. | `DEC-37` |

## Identifiers and where each comes from

| Identifier | Source | Note |
|---|---|---|
| Product version `X.Y.Z` | `pubspec.yaml` | the same on every platform |
| Build number | Magic (allocation), inherited by promotion; the runner applies it to its own copy of `pubspec.yaml` (`tool/magic.py apply`) | the committed value stays at its floor |
| Application identity | the flavor (`staging` or `production`) and `config/build/<env>.json` | `docs/BUILD_CONFIGURATION.md`; the [identifier inventory](50-infrastructure/firebase-registrations.adoc) |
| Source revision | the commit the build runs on; recorded in the Magic tag, the manifest and the delivery evidence | |
| Artifact evidence | `cadena-build-manifest/2` (`tool/build_manifest.py`), the SHA-256 of every artifact, the Magic release assets | |
| Delivery evidence | the delivery record and its sealed evidence under `docs/release-records/` | template in `docs/60-operations/templates/` |

The product version does not identify an executable artifact. The combination of product version,
build number, application identity, source revision and artifact digest does.

## Where it is implemented and checked

* Wiring of the version in both platforms and the flavors: `tool/verify_version.sh`, `tool/test_release_versioning.sh`.
* The artifact against its identity (application ID, name, version, signing, environment): `tool/verify_artifact.sh`, `tool/verify_build_config.sh`.
* Allocation, publication and the manifest check: `tool/magic.py`, `.github/workflows/magic.yml`; the tags are protected by the ruleset "Protect Magic allocations".
* Published store versions: `config/release/published_versions.json` records the Android version codes already published (`1.0.3` is `1000034`, `1.0.4` is `1000035`); `tool/build_manifest.py` blocks a release whose Android version code is not above the recorded floor (`blocked-not-above-floor`). It records the iOS build delivered to the production application (`1.0.5`, `10005005`; approved by App Review, public release not confirmed), which is the iOS floor. The gate is **not platform-scoped**: an iOS record also fails `gate --channel production` for a number at or below it, which currently blocks the Android release procedure (open; [outstanding requirements](70-state/outstanding-requirements.adoc)). A production delivery allocates no number: it inherits the accepted staging delivery's ([production procedure](60-operations/production-first-delivery.adoc)). Each platform is to consume numbers on its own, so that one platform's delivery does not block the other's ([continuation](70-state/deployment-continuation.adoc); not yet implemented for Android).
* Retention of binaries, encrypted: `docs/RETAINED_ARTIFACTS.md` (inactive: no recipient key).
* Which builds a promotion starts: `docs/RELEASE_TRIGGERS.md`.

## Not decided here

The identifiers of released builds beyond the Magic tags (`UNR-04`), the range of build numbers beyond the one verified (`FQ-03`), and `UNR-08` are open; they are in the [outstanding requirements](70-state/outstanding-requirements.adoc). The acceptance of a staging delivery is the CTO's explicit written decision (`DEC-44`, `UNR-06`). A version and a build number identify an accepted release, not a build attempt (`DEC-45`, `UNR-09`): an operational failure of the production iOS delivery is recovered with the same number by a freshly authorized promotion, a delivered build is never replaced, and production allocates nothing. The production delivery workflow that runs the inheritance check (`tool/production_inheritance.py`) exists and has not yet run.
