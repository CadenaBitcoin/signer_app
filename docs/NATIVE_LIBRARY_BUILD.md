# Native library build (dlcplazacryptlib)

The app's cryptography (key derivation, ECDSA signing, CET adaptor signatures) is the Rust library
`dlcplazacryptlib` in `flutter_plugin/` (source `flutter_plugin/src`). The Flutter plugin `dlc_wallet`
(`flutter_plugin/flutter_plugin`) calls it through a C interface: by FFI from Dart on Android
(`lib/dlc_wallet.dart`), and from the Objective-C plugin on iOS (`ios/Classes/DlcWalletPlugin.m`).

This page describes which binaries the app uses, how they are built, how a mismatch between code and
binary is refused, and how the committed binaries are replaced.

## 1. The committed binaries, and what uses them

The app builds (`build-variants.yml`, the validation and delivery workflows, Magic) do **not** compile
Rust. They package the binaries committed in the repository, and pin them:

| File | Used by | Pinned by |
|---|---|---|
| `flutter_plugin/flutter_plugin/android/src/main/jniLibs/<abi>/libdlcplazacryptlib.so` (arm64-v8a, armeabi-v7a, x86_64) | Gradle packages it; Dart opens it (`DynamicLibrary.open`) | `config/release/native_libs.json` (SHA-256 of the stripped form the APK/AAB carries), checked by `tool/verify_android_release.py` |
| `.../jniLibs/<abi>/libsecp256k1_zkp-<hash>.so` | nothing loads it: `libdlcplazacryptlib.so` does not depend on it and already contains secp256k1 | `config/release/native_libs.json` (as above) |
| `flutter_plugin/flutter_plugin/ios/Classes/libdlcplazacryptlib.a` (arm64 device + x86_64 simulator) | the `dlc_wallet` podspec links it (`vendored_libraries`, `-force_load`) | `EXPECTED_RUST_LIB_SHA256` in the iOS workflows |
| `.../ios/Classes/device/`, `.../ios/Classes/simulator/`, `libdlcplazacryptlib_selected.a`, `select_library.sh` | nothing (the podspec never runs `select_library.sh`) | nothing |

**Current state (observed on `development` at `63b3bb5`, 2026-12-08).** All of these were committed in the
first commit (`df269f6`, 2025-11-05) and never rebuilt. They were built by hand outside the repository,
on two different Macs, the Android files with rustc 1.88.0 and NDK r25b, the iOS file with rustc 1.89.0,
with different dependency versions (there was no `Cargo.lock`). They predate the removal of the nonce
helper (PR #97) and still export `create_deterministic_nonce_c` (Issue #22), and they have no
`lib_version_c` (section 3). See `UNR-07` in
[outstanding requirements](70-state/outstanding-requirements.adoc) and Issue #89.

## 2. How the binaries are built: `native-libs.yml`

`.github/workflows/native-libs.yml` builds the library from source and publishes the result. It runs on
every pull request that changes the library, its version declarations or the workflow (path filter), and
by hand (*Actions → Native library build → Run workflow*). It is read-only, uses no secret, and commits or
pins nothing.

Pinned inputs:

| Input | Where |
|---|---|
| Rust toolchain (1.89.0) | `flutter_plugin/rust-toolchain.toml` |
| Dependency versions | `flutter_plugin/Cargo.lock`, built with `--locked`. The versions are those of the shipped iOS library (bitcoin 0.32.7, bip39 2.2.0, secp256k1 0.29.1, secp256k1-zkp 0.11.0, ...). Changing them is a reviewed change |
| cargo-ndk, NDK (27.0.12077973, the app's), Android API level (21) | the workflow's `android` job |
| Xcode (26.3, as `build-variants.yml`), minimum iOS (14.0, the Runner's) | the workflow's `ios` job |

Jobs:

1. `check`: `tool/check_native_lib_version.sh` and the unit tests (`cargo test --locked`).
2. `android`: `cargo ndk` for arm64-v8a, armeabi-v7a, x86_64. It checks that each ABI directory holds
   exactly `libdlcplazacryptlib.so`, that it exports exactly the expected C functions, and that no
   forbidden symbol (the custom Schnorr signer and the nonce helper, Issue #22) is present. It reports
   the segment alignment (16 KB pages; not enforced), and records the SHA-256 of the stripped form
   (`llvm-strip --strip-unneeded`, as the Android Gradle plugin ships it).
3. `ios`: `cargo build` for `aarch64-apple-ios` and `x86_64-apple-ios`, joined with `lipo` into one
   universal `libdlcplazacryptlib.a` (the layout the podspec links). The same export and forbidden-symbol
   checks, per architecture.

Each platform's artifact (`native-libs-android-<commit>`, `native-libs-ios-<commit>`, kept 30 days)
is built from, and named after, one commit: on a pull request its **head commit** (the workflow checks it
out instead of GitHub's temporary merge commit), on a manual run the selected branch's commit. It
holds the binaries and a `manifest.json` (`tool/native_libs_manifest.py`): the source commit and
workflow run, the library version, the SHA-256 of `Cargo.lock`, the toolchain versions, the size and
SHA-256 of every file (and of its stripped form for Android), and the exported C functions. The manifest is
evidence of what the run reported, not a signature.

The artifacts are readable binaries of the library (not of the app). They are the files that a
replacement commits to this public repository (section 4).

## 3. Version guard: a stale binary is refused

The library reports its version (`version` in `flutter_plugin/Cargo.toml`) through `lib_version_c()`.
The plugin is written for one version and refuses any other:

- Dart (`lib/dlc_wallet.dart`, `expectedNativeLibVersion`): before binding any function, the library must
  export `lib_version_c` and report exactly that version, otherwise every call throws.
- iOS (`DlcWalletPlugin.m`, `kExpectedNativeLibVersion`): every method that calls the library first checks
  the version and returns the error `NATIVE_LIB_VERSION` on a mismatch. Because the plugin references
  `lib_version_c`, an iOS library without it **does not link**.

Without this guard a binary built from other source would be called with the interface of the current
code, which can silently derive other keys or produce wrong signatures (for example a change of the key
index parameters). `tool/check_native_lib_version.sh` checks that the three declarations agree; the
`check` job runs it.

Consequence: whenever the library's interface or behavior changes, its version changes in all three
places, and the committed binaries are replaced **in the same pull request** (section 4). A pull request
that changes the version but not the binaries fails: the iOS build does not link, and the Android app
refuses the library.

## 4. Replacing the committed binaries

One pull request carries the source change, the version change and the binaries built from it:

1. Change the source; set the new version in `Cargo.toml`, `dlc_wallet.dart` and `DlcWalletPlugin.m`.
2. Push. `native-libs.yml` runs on the pull request. Download both artifacts of the run for the pull
   request's **head commit**, and check that each manifest names that commit.
3. Copy the binaries: each `jniLibs/<abi>/libdlcplazacryptlib.so` into
   `flutter_plugin/flutter_plugin/android/src/main/jniLibs/<abi>/`, and `libdlcplazacryptlib.a` into
   `flutter_plugin/flutter_plugin/ios/Classes/`.
4. Update the pins from the manifests: the `stripped_sha256` of each ABI in `config/release/native_libs.json`,
   and `EXPECTED_RUST_LIB_SHA256` (the `sha256` of the `.a`) in every iOS workflow that declares it. Update
   the documents that quote the old values or the old export list (`docs/IOS_RELEASE.md` symbol inspection).
5. The commit with the binaries changes no source, so the last run's artifacts stay the ones that match it:
   note the run URL in the pull request.

The first replacement must also settle the leftovers of the hand-built set: the new build produces no
`libsecp256k1_zkp-*.so`, so those files go, together with their entries in `native_libs.json` and the
"two libraries per ABI" expectation in `tool/test_android_release.sh`. The unused iOS files of section 1 can
go in the same change or separately.

## 5. Limits

- The build is pinned and recorded, not proven byte-for-byte reproducible: two runs of the same commit
  are expected, not verified, to give identical files.
- The macOS and Ubuntu runner images are not pinned beyond their labels; the manifest records the
  toolchain each run used.
- The workflow is new: until it has run, nothing in this section has been demonstrated.
