# dlcplazacryptlib -- C interface of the DLC crypto library for the signer app

The signer app's native code:

- **`dlccryptlib`**, the DLC crypto library (key derivation, ECDSA signing, CET adaptor signatures). All
  cryptography is there. It is an external dependency, [from crates.io](https://crates.io/crates/dlccryptlib),
  pinned to exactly v4.0.0 (`Cargo.toml`; its checksum is in `Cargo.lock`). Its source includes the Oracle's signing with a given
  nonce, behind the features `attest` and `attest-legacy`. They are off by default and must stay off here, so
  that this code is not compiled into the app (Issue #22).
- this directory: **`dlcplazacryptlib`**, a thin wrapper with the C interface. `src/cbind.rs` is an
  unchanged copy of cryptlib's C bindings (`lib-cbind/src/lib.rs`, v4.0.0): `init_with_entropy_c`, `get_xpub_c`,
  `get_public_key_c`, `get_address_c`, `sign_hash_ecdsa_c`, `create_cet_adaptor_sigs_c`, `free_cstring`.
  `src/lib.rs` adds the two C functions the app needs and the bindings do not have: `init_from_file_c`
  (calls the library's `init`) and `lib_version_c`.
  It builds the binaries the app links, `libdlcplazacryptlib.so` (Android) and `libdlcplazacryptlib.a`
  (iOS), which export all of these.

All the C functions the binaries export (declared in `flutter_plugin/ios/Classes/dlc_wallet_bridge.h`,
documented in [DLC_FUNCTIONS_GUIDE.md](DLC_FUNCTIONS_GUIDE.md)); each returns its result as a C string
(an error as `ERROR: ...`), freed with `free_cstring`:
`lib_version_c`, `init_with_entropy_c`, `init_from_file_c`, `get_xpub_c`, `get_public_key_c`,
`get_address_c`, `sign_hash_ecdsa_c`, `create_cet_adaptor_sigs_c`, `free_cstring`.

`lib_version_c` returns the version of this wrapper crate (`Cargo.toml`); the Flutter plugin refuses a
binary of any other version.

Tests of the C interface: `cargo test --locked`. The library's own tests are in the cryptlib repository. How the binaries are built and committed:
[docs/NATIVE_LIBRARY_BUILD.md](../docs/NATIVE_LIBRARY_BUILD.md).

The Flutter plugin (`dlc_wallet`) that calls this library is in [flutter_plugin/](flutter_plugin/).
