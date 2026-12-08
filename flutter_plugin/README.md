# dlcplazacryptlib -- C interface of the DLC crypto library for the signer app

The signer app's native code. Two crates, one Cargo workspace:

- `cryptlib-core/`: **`dlccryptlib`**, the DLC crypto library (cryptlib v3.0.0: key derivation, ECDSA
  signing, CET adaptor signatures), without the Schnorr signing with a given nonce (see its
  [README](cryptlib-core/README.md)). All cryptography is there, and most of the C interface:
  `init_with_entropy_c`, `get_xpub_c`, `get_public_key_c`, `get_address_c`, `sign_hash_ecdsa_c`,
  `create_cet_adaptor_sigs_c`, `free_cstring`.
- this directory: **`dlcplazacryptlib`**, a thin wrapper that adds the two C functions the app needs and
  the library does not have: `init_from_file_c` (calls the library's `init`) and `lib_version_c`.
  It builds the binaries the app links, `libdlcplazacryptlib.so` (Android) and `libdlcplazacryptlib.a`
  (iOS), which export the library's C functions and its own.

All the C functions the binaries export (declared in `flutter_plugin/ios/Classes/dlc_wallet_bridge.h`,
documented in [DLC_FUNCTIONS_GUIDE.md](DLC_FUNCTIONS_GUIDE.md)); each returns its result as a C string
(an error as `ERROR: ...`), freed with `free_cstring`:
`lib_version_c`, `init_with_entropy_c`, `init_from_file_c`, `get_xpub_c`, `get_public_key_c`,
`get_address_c`, `sign_hash_ecdsa_c`, `create_cet_adaptor_sigs_c`, `free_cstring`.

`lib_version_c` returns the version of this wrapper crate (`Cargo.toml`); the Flutter plugin refuses a
binary of any other version.

Tests of both crates: `cargo test --workspace --locked`. How the binaries are built and committed:
[docs/NATIVE_LIBRARY_BUILD.md](../docs/NATIVE_LIBRARY_BUILD.md).

The Flutter plugin (`dlc_wallet`) that calls this library is in [flutter_plugin/](flutter_plugin/).
