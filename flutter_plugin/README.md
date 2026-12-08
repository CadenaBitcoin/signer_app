# dlcplazacryptlib -- C interface of the DLC crypto library for the signer app

The signer app's native code. Two crates, one Cargo workspace:

- `cryptlib-core/`: **`dlccryptlib`**, the DLC crypto library (cryptlib: key derivation, ECDSA
  signing, CET adaptor signatures). All cryptography is there. See its [README](cryptlib-core/README.md).
- this directory: **`dlcplazacryptlib`**, a thin wrapper that is only the C interface the app uses.
  Each C function converts its parameters, calls the same-named function of `dlccryptlib`, and returns
  the result as a C string (an error as `ERROR: ...`); `free_cstring` frees a returned string.
  It builds the binaries the app links: `libdlcplazacryptlib.so` (Android) and `libdlcplazacryptlib.a` (iOS).

The C functions (declared in `flutter_plugin/ios/Classes/dlc_wallet_bridge.h`, documented in
[DLC_FUNCTIONS_GUIDE.md](DLC_FUNCTIONS_GUIDE.md)):
`lib_version_c`, `init_with_entropy_c`, `init_from_file_c`, `get_xpub_c`, `get_public_key_c`,
`get_address_c`, `sign_hash_ecdsa_c`, `create_cet_adaptor_sigs_c`, `free_cstring`.

`lib_version_c` returns the version of this wrapper crate (`Cargo.toml`); the Flutter plugin refuses a
binary of any other version.

Tests of both crates: `cargo test --workspace --locked`. How the binaries are built and committed:
[docs/NATIVE_LIBRARY_BUILD.md](../docs/NATIVE_LIBRARY_BUILD.md).

The Flutter plugin (`dlc_wallet`) that calls this library is in [flutter_plugin/](flutter_plugin/).
