# Android CI validation build

> **CI VALIDATION — A COMPILE CHECK; NO APK IS KEPT.**
> This workflow compiles and verifies a debug APK of the promoted source and discards
> it. Since the staging cutover (issue #54, step P6) it is **not** a way to obtain an
> APK: the staging APK is made, versioned, kept and published by **Magic** alone
> ([the Magic runbook](60-operations/magic-runbook.adoc)), by hand, on `development`. A promotion
> into `staging` delivers the iOS application only (`docs/IOS_STAGING_DELIVERY.md`).
>
> **It is built with the STAGING configuration** (`config/build/staging.json`:
> `https://staging.purabitcoin.com/app`, Signet), selected explicitly with
> `--dart-define-from-file`. The branch name does not select the environment, and
> a build without a complete configuration fails (see
> [BUILD_CONFIGURATION.md](BUILD_CONFIGURATION.md)). It is the **`staging` flavor**:
> the separate application `com.cadenabitcoin.mobile.signer.staging` ("Cadena Signer STAGING"),
> which installs next to production. It is still only a CI validation build.
>
> The five-variant compile validation (staging/production APK, production AAB, both iOS
> apps) is the separate `build-variants` workflow, described in
> [BUILD_CONFIGURATION.md](BUILD_CONFIGURATION.md#the-five-build-variants).

Workflow: `.github/workflows/android-ci-validation.yml`

## Trigger

- **Automatic, only:** every push to `staging`. Because `staging` is protected, a push
  only happens when an authorized maintainer merges a pull request into it
  (see `GOVERNANCE.md`). The workflow adds no authorization logic of its own.
- **No manual run.** The `workflow_dispatch` entry that built "an installable staging APK
  whenever it is wanted" was removed: it is superseded by Magic (Actions → *Magic* → *Run workflow*
  on `development`), and two ways to produce a staging APK would compete.

The workflow only runs where its file exists, so it first appears on `staging`
through the normal `development` → `staging` promotion pull request.

## What the build does

On a GitHub-hosted `ubuntu-latest` runner, with token permission
`contents: read` only and **no secrets**:

1. Check out the exact pushed commit.
2. Install JDK 17 (Temurin) and Flutter 3.35.3 (stable).
3. `flutter pub get --enforce-lockfile` (root), then `flutter pub get` in
   `flutter_plugin/flutter_plugin`.
4. `tool/verify_build_config.sh verify`: the configuration test matrix, release/AOT
   compile checks, the analyzer guard and the portability scan. Then record what
   the app itself resolves from `config/build/staging.json` with `--flavor staging`
   and require `APP_ENV=staging`.
5. `flutter analyze --no-fatal-infos --no-fatal-warnings`: only analyzer
   **errors** fail the build. The accepted baseline is 0 errors; the existing
   warnings/info are known technical debt (`CLAUDE.md` section 4).
6. `flutter build apk --debug --flavor staging --dart-define-from-file=config/build/staging.json`.
7. `tool/verify_artifact.sh apk staging ... --signing debug --debug-build`: read the
   application ID, display name, version name/code and signer **from the built APK**
   and compare them with the identity matrix and `pubspec.yaml`.
8. Write a text notice (the environment, the commit, the digest of the compiled APK) and upload **only the notice**. The APK itself is not copied, kept or uploaded.

There is deliberately **no `flutter test` step**: the repository has no `test/`
directory. Add it when tests exist.

The same commands run locally (JDK 17) as the bootstrap in `CLAUDE.md` section 4.

These builds are **debug-signed validation builds** (no `CADENA_SIGNING`, no secret). The
production-signed APK and AAB are made by the local release procedure of
[ANDROID_RELEASE.md](ANDROID_RELEASE.md), which no workflow runs.
Every build needs the configuration flag and the matching `--flavor`; see
[BUILD_CONFIGURATION.md](BUILD_CONFIGURATION.md).

## What it leaves behind

The run summary, a workflow annotation and a small text artifact (kept **14 days**) named

```text
CI-VALIDATION-NOT-A-DELIVERY_cadena-signer_v<version>_<environment>_<sha7>_run<run>-<attempt>
```

hold `CI-VALIDATION-NOTICE.txt`: the full commit SHA, the run URL, the resolved environment values, the file that selected them and the digest of the compiled debug APK (the APK is discarded). `<version>` is the
`version:` of `pubspec.yaml` as committed, which is only the **floor** of the build-number sequence: it is neither the number of a Magic build nor the number the staging iOS delivery inherits from one.

To get an installable staging APK, run Magic and download it from its GitHub pre-release.

## Known limitations

- **Staging configuration, compile-time validated only.** CI has not exercised this
  APK against the backend. Use disposable test accounts only, never a wallet
  holding value.
- **The debug APK cannot be checked by inspecting its binary.** A debug build embeds
  both environments' URLs, so the post-build string check
  ([BUILD_CONFIGURATION.md](BUILD_CONFIGURATION.md)) only works on release/AOT
  builds; this workflow's evidence is the verified resolved configuration plus the
  build command.
- **Debug-signed with an ephemeral key** (no signing policy yet; the persistent staging signing identity is `UNR-01 (a)`).
- **A debug build.** It is the debuggable, unoptimized Flutter debug build with the staging configuration; `build-variants` verifies the release/AOT build of the same variant, and Magic builds and publishes that release build.
- **Separate application ID** `com.cadenabitcoin.mobile.signer.staging` (the `staging` flavor:
  the production ID, the package published on Google Play, plus `.staging`), so it installs
  next to the production app. The staging ID is a proposal of
  [RELEASE_POLICY.md](RELEASE_POLICY.md) section 5 and is not registered anywhere.
- **Prebuilt Rust binaries:** the committed `.so` files are used as they are. The
  Rust library is not rebuilt, and its provenance is not verified here.
- **Version is not modified**, and the `versionCode` is not unique per run. The build number of a distributable staging APK is allocated by Magic.
- **Not a release:** no GitHub Release is created, no APK is kept and nothing is published.
- Staging builds are specified in [RELEASE_POLICY.md](RELEASE_POLICY.md): a merge
  into `staging` is designed to trigger a separate signed staging pipeline. This
  workflow only produces a short-lived validation artifact; it signs and deploys
  nothing and is not one of the five signed artifacts.
