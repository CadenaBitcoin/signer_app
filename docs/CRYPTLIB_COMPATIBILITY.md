# Backend, Signer and cryptlib compatibility contract

Status: established under Issue #35, observed 2026-12-10; updated 2026-12-10 for the integration of PR #199 (`development` at
`b3c765d`); updated 2026-12-17 for the `signer_index4` mapping (Issue #2). This page is the compatibility contract between the DLCPlaza
backend, the Signer app, its native adapter and the cryptlib library. It records facts, decisions and open items, and keeps
them apart:

- **Fact**: observed, with the evidence named in section 9.
- **Decision**: made by the owner (the CTO).
- **Open**: not established, or not decided.
- **Target**: intended, not yet in the repository. (Nothing is a Target now: cryptlib 3.0.0 is integrated; what remains is
  release verification, section 8.)

The build, pinning and replacement of the native binaries are described in [NATIVE_LIBRARY_BUILD.md](NATIVE_LIBRARY_BUILD.md).
This page does not repeat them. Production data of the backend is not recorded here.

## 1. Decision

**Decision (CTO, 2026-12-10, Issue #35):** cryptlib **3.0.0** is the Signer app's development baseline. It was integrated by PR #199
(the library split into the `cryptlib-core` crate and a thin C-interface wrapper) with a normal merge commit, `b3c765d`, which
preserves the contributor's commit history; the binaries are tied to those commits.

- **Fact:** the Signer's copy of cryptlib v3.0.0 (`flutter_plugin/cryptlib-core`) differs from the public v3.0.0 in one respect:
  the Schnorr signer that takes a caller-supplied nonce and the attestation signing are removed (Issue #22). A diff against
  the v3.0.0 tag shows removals only.
- **Fact (observed on `development` at `b3c765d`, 2026-12-10):** the integrated tree carries the verified binaries and pins
  (section 9). Before the integration `development` contained the historical library 0.2.0 (one derivation index); section 5
  still describes both generations, because the historical one is what existing releases contain.
- The releases named in the text of #35 (v2.0.1, v2.1.0) were audit references. They were not adopted.
- **Integration is not release authorization.** Whether a Signer release may contain 3.0.0 needs the release authorization and the
  production release blocker and the verification requirements of section 8 resolved.

### Three states that must not be confused

| State | Content | Where |
|---|---|---|
| **Established compatibility** (fact) | Wire format, message construction and derivation of the 3.0.0 source are compatible with the deployed backend and with the historical library, for every valid template (sections 2 to 4 and 9). | Evidence in section 9 |
| **Integrated baseline** (fact, observed 2026-12-10) | cryptlib 3.0.0 is on `development` (`b3c765d`, PR #199). The committed binaries correspond to the source, the pins match, the declared version is 3.0.0 (section 9). | PR #199; Issue #89 stays open |
| **Outstanding release verification** (open) | Not established and required before a release: the runtime behaviour of the iOS build with the rebuilt library (its archive builds, section 8), an end-to-end signing run against a running staging backend, the explicit handling of a missing or malformed template (#210, a production release blocker), and the runtime behaviour of the version guard. | Section 8; Issues #210, #205 |

History: an earlier head of #199 (`600c22e8b9`, after a rebase) declared 3.0.0 but still carried the 0.2.0 binaries and pins; it
was reported, not accepted, and corrected before the merge (section 9). Compatibility of the source does not by itself establish
that a committed binary implements it; that is why the correspondence was verified separately (Issue #205 describes the gap in
the automatic checks).

## 2. Backend signing-request contract (fact)

*Provenance of this section:* the backend facts were established by a read-only inspection of the deployed backend (code, databases
and installed versions) carried out by the backend maintainers' side and reported to the Signer side on 2026-12-10. They were
not re-run by the Signer side, and the detailed report is kept privately.

The Signer reads these fields of the signing requirements the backend returns:

| Part | Fields |
|---|---|
| Funding inputs and refund | `signer_index`, `signer_index4`, `signer_pubkey`, `sighash`, `sighash_type` |
| CET groups | `num_digits`, `num_cets`, `digit_string_template`, `oracle_pubkey`, `signer_index`, `signer_index4`, `signer_pubkey`, `nonces`, `interval_wildcards`, `sighashes` |

- `digit_string_template` is copied by the backend, unchanged, from the oracle's event announcement. It has the form
  `Outcome:<event id>:{digit_index}:{digit_outcome}`. The backend has no default and never sends a placeholder-less template.
  Every template stored for the deployed contracts contains both placeholders.
- Keys: the backend derives the owner's key at `(0, N)` from the owner's XPUB (`N` is `signer_index`). For every existing
  contract, the funding, refund and CET signing keys are at `(0, N)`.
- `signer_index4`: the backend deployed when this section was established sent no `signer_index4`. The backend source now
  sends it (backend PR #233, commits `9bc6958` and `8e6186c`, observed on the API's
  `staging` branch, not on a deployed server): in every funding and refund input request and in the CET request. The Signer reads it (section 4).
  **Fact (stated by the backend owner, 2026-12-17):** the backend always sends 0, because it selects only non-change (regular,
  `index4 = 0`) UTXOs as funding inputs: a released Signer cannot sign for change UTXOs. The backend will use change UTXOs
  (`index4 = 1`) only after a Signer with the `signer_index4` mapping is released; see section 8 for what that requires.
- The backend verifies every funding, refund and CET adaptor signature it receives before it stores anything. It rejects
  missing, empty, wrong-count and malformed adaptor signatures, and a contract cannot reach the signed state without valid CET
  adaptor signatures from both parties.
- The backend does not use the Signer's library version in any field, header or handshake.
- cryptlib in the deployed backend: both deployed API servers link **dlccryptlib 2.0.0** (observed 2026-12-10). **Open:** the
  version used by the oracle servers was not established. The conclusions of this page do not depend on it.

## 3. Message construction and the template rule

For a digit position `d` (from 0) and a digit value `v` (0 to 9), the signed message is the SHA-256 hash of the template with
`{digit_index}` replaced by `d` and `{digit_outcome}` by `v` (decimal, no padding, every occurrence replaced). The
construction is the same in cryptlib 2.0.0, 2.0.1 and 3.0.0.

cryptlib 3.0.0 adds one rule (`validate_digit_string_template`, applied when creating or verifying CET adaptor signatures):
the template must contain both exact, case-sensitive substrings `{digit_index}` and `{digit_outcome}`. Any other text, order
and repetition is accepted. Earlier versions accepted any string. Without `{digit_outcome}` every value of a digit would give
the same message, so one attestation would decrypt the adaptor signatures of other CETs.

- **Fact:** the Signer falls back to the literal template `BTCUSD` when the backend sends none (`lib/services/auto_signing_service.dart`,
  `lib/src/ui/screens/SignTransactionScreen.dart`). That string is not a valid template: cryptlib 3.0.0 refuses it, and
  signatures made under it do not verify against the contract's real template.
- **Open (Issue #210, production release blocker, not a development integration blocker):** remove the fallback and handle a
  missing or malformed template, and every native error, explicitly on Android and iOS.

## 4. Signer mapping and derivation

- **Fact:** manual signing (`SignTransactionScreen`) and automatic signing (`auto_signing_service`) use the same request models, which
  read `signer_index` and `signer_index4`, and the same `DlcWallet` entry points. Default values applied by the app:
  `signer_index4` 0 when it is missing or null, `num_digits` 2, `num_cets` the number of wildcards, and the template fallback in
  section 3. A `signer_index4` that is not an integer makes the request fail to parse.
- **Fact:** derivation is `m/84'/coin'/0'/index4/index5`. For signing (funding, refund and CET adaptor signatures) the Signer uses
  `index4 = signer_index4` and `index5 = signer_index` of the request, on Android (FFI in `dlc_wallet.dart`) and on iOS
  (`DlcWalletPlugin.m`) alike. The other key-deriving functions of the plugin (`getPublicKey`, `getAddress`, `generateAddresses`,
  `signTransaction`) take `index4` explicitly too; the plugin has no implicit `index4`. The app itself calls none of them.
  **Decision (CTO, 2026-12-17, Issue #2):** a missing `signer_index4` means 0, and every index from 0 to 2^31-1 is accepted.
- **Fact:** before calling the library, the Dart API and the iOS plugin refuse an index outside 0 to 2^31-1. The library panics on a
  hardened index (2^31 or more), which aborts the app, and the Dart `Uint32` conversion would otherwise truncate a negative or
  wider value silently.
- **Fact:** the historical single-index library fixed `index4 = 0`, so the historical index `N` is the pair `(0, N)`. For the same
  entropy the historical and the 3.0.0 library give identical XPUB, public keys, addresses and ECDSA signatures. No wallet
  persistence is touched, so no migration is needed. With `signer_index4` absent or 0 the Signer signs with exactly the keys it
  used before.
- **Fact:** the library refuses a signer or signing public key that it does not derive itself at `(0, N)`, so a derivation mismatch
  between backend and Signer fails closed.
- **Fact:** CET adaptor signatures are randomized. They are checked by verification, not by comparing bytes.
- **Fact (by code reading, 2026-12-17):** a Signer without the mapping (every release before Issue #2) ignores `signer_index4` and
  signs at `(0, N)`. For a request with `signer_index4 = 1`, the request's `signer_pubkey` is the key at `(1, N)`. Both library
  generations compare it with the key they derive and return an error on a mismatch (0.2.0: `verify_child_public_key_intern` in
  `flutter_plugin/src/hd_wallet_storage.rs` at `b3c765d^1`; 3.0.0: `sign_hash_ecdsa` in `cryptlib-core/src/lib_struct.rs`). So no
  signature is made with a key other than the requested one. On Android the error becomes an exception and signing stops; on iOS
  the plugin passes the `ERROR: ` string on as the signature (#210) and the backend rejects it when it verifies the signature.
  Either way, a contract that needs a change-UTXO signature from such a Signer cannot reach the signed state. Not exercised at runtime.
- **Open:** signing with a non-zero `signer_index4` has not been exercised end to end.
  The library's own pubkey check (above) still fails closed if backend and Signer disagree on the key.

## 5. Native interface

Both generations export nine C functions. The names are the same; the parameters of the four functions that take a key index
differ, so a library of one generation must not be called with the other's signatures. By its code, the version guard refuses a library of
another version: `lib_version_c` is compared with `expectedNativeLibVersion` (Dart) and `kExpectedNativeLibVersion` (iOS plugin).
This was established by reading the code; it has not been exercised at runtime (Issue #205). The repository check
`tool/check_native_lib_version.sh` compares only the three declared versions with each other, not the committed binary.

| Function | Historical (library 0.2.0, in earlier releases) | Integrated (library 3.0.0, on `development`) |
|---|---|---|
| `get_public_key_c` | `(index)` | `(index4, index5)` |
| `get_address_c` | `(index)` | `(index4, index5)` |
| `sign_hash_ecdsa_c` | `(hash, signer_index, signer_pubkey)` | `(hash, signer_index4, signer_index5, signer_pubkey)` |
| `create_cet_adaptor_sigs_c` | `(num_digits, num_cets, template, oracle_pubkey, signing_key_index, signing_pubkey, nonces, wildcards, sighashes)` | `(num_digits, num_cets, template, oracle_pubkey, signing_key_index4, signing_key_index5, signing_pubkey, nonces, wildcards, sighashes)` |
| `init_with_entropy_c`, `init_from_file_c`, `get_xpub_c`, `free_cstring`, `lib_version_c` | unchanged | unchanged |

- Integer widths: `uint32` for indices and `num_cets`, `uint8` for `num_digits`.
- Ownership: a returned string is freed with `free_cstring`; the string of `lib_version_c` is static and must not be freed.
- Errors: a native error is a returned string beginning `ERROR: `.
  - **Fact:** on Android the Dart layer turns it into an exception.
  - **Fact:** the iOS plugin checks only for a NULL result and passes an `ERROR:` string on as a result. This is tracked in #210.
- Exports: exactly the nine functions above. The native-libs workflow enforces the export list, the dependencies
  (`libc.so` and `libdl.so` on Android) and the absence of the removed signer's symbols. Oracle-side code that the Signer does not
  use is not exported; its compile-time exclusion is tracked in #211 (Backlog).
- Source and binary are different properties: source compatibility is shown by the tests; the correspondence of the committed
  binaries with the source is shown by the workflow's manifests and the pins in `config/release/native_libs.json` and
  `EXPECTED_RUST_LIB_SHA256`.

## 6. Compatibility matrix

| Backend | Signer request mapping | Native adapter | cryptlib | Status |
|---|---|---|---|---|
| Deployed API (cryptlib 2.0.0), no `signer_index4` | `signer_index` only | single-index ABI, library 0.2.0 | embedded historical copy | **Historical**: what earlier releases contain |
| Deployed API (cryptlib 2.0.0), no `signer_index4` | `signer_index` only, `index4 = 0` | two-index ABI, library 3.0.0 (on `development`) | 3.0.0 | **Integrated; compatible by the evidence in section 9** for a valid template. Not yet released: iOS archive verification, an end-to-end run and #210 are outstanding (section 8) |
| Backend that sends `signer_index4` (backend PR #233) | `signer_index` and `signer_index4` (missing = 0) | two-index ABI, library 3.0.0 | 3.0.0 | **Implemented (Issue #2), not exercised end to end** |
| Backend that sends `signer_index4 = 1` (change UTXOs; not used yet, section 2) | `signer_index` only (any Signer without Issue #2) | any | any | **Incompatible, fails closed**: the signature is refused, the contract cannot be signed (section 4); gating is open (section 8) |
| Oracle (announcement and attestation only) | not applicable | not applicable | version not established | **Open** (version); message construction observed to match |

## 7. Historical Signer branches

All are reference-only (`CLAUDE.md`). None is authoritative because it is newer.

| Branch | What it attempted | Status |
|---|---|---|
| `cryptlib`, `cryptlib1` (identical tips, `b3b8da6`, based on the 2025-11-05 import) | Switch to the external crate `dlccryptlib = "=2.0.1"` (two indices) and drop `init_from_file` and `create_final_cet_sig`. Dart and iOS hard-code `index4 = 0`. The committed binaries are not rebuilt, and there is no version guard. | Historical, **incomplete**, superseded |
| `cryptlib2` (the same seven commits rebased onto `7b63c97`, tip `47d9b5f`) | As above on the production baseline. | Historical, **incomplete**, superseded by PR #199 |
| `index4_0` (on the older base), `index4_1` (on `7b63c97`) | `cryptlib` / `cryptlib2` plus optional `signer_index4` in the request models (default 0), forwarded through Dart (manual and automatic). The iOS plugin still passes a literal 0, so Android and iOS differ. Binaries not rebuilt; no version guard. | **Incomplete**; `index4_1` is a **reference** for a future `signer_index4` mapping |
| `cryptlib-v100`, `cryptlib-v300`, `cryptlib-core` | The branches of PRs #196, #198 and #199. | #199 is **integrated** (`b3c765d`) and contains the commits of the other two (patch-equivalent); #196 and #198 are **superseded**, not merged, and await administrative closure with the contributor's confirmation |

Do not mechanically merge any of the historical branches. The `signer_index4` mapping is implemented under Issue #2 (section 4);
`index4_1` was used as a reference only.

## 8. Open items

| Item | Owner / where |
|---|---|
| Template fallback and native error handling (production release blocker, not a development integration blocker) | #210 |
| Compile-time exclusion of oracle-side code (Backlog) | #211 |
| iOS archive verification with the rebuilt library. **Archive construction established** (2026-12-10): the credential-free preflight run `48609339967` on `development` `9b9d4ba` compiled, linked and validated the unsigned staging archive with the 3.0.0 library `7cf58dbe…` and failed only at the expected framework hash comparison (new `dlc_wallet` framework `de4bc50b…`); evidence in `docs/release-records/evidence/staging-1.0.5-10005006/preflight/`. **Not established:** the signed build, its runtime behaviour on a device and the version guard at run time | the staging delivery of `1.0.5+10005006` (#54) and its end-to-end run; mandatory before a release |
| End-to-end signing run on Android and iOS against a running staging backend and oracle | before a release |
| Version of cryptlib in the oracle servers | backend maintainers |
| End-to-end signing with a non-zero `signer_index4` (the mapping is implemented, section 4) | #2 |
| **Rollout of change UTXOs (`index4 = 1`):** the backend may select them only after a Signer with the mapping is released. A release alone is not enough: installed Signers without it stay in use and cannot sign such a contract (section 4), and the backend receives no Signer version (section 2), so it cannot tell which users can. **Open decision (CTO, with the backend maintainers):** how the backend establishes that a user's Signer supports `signer_index4` before selecting a change UTXO for that user, e.g. an enforced minimum app version, a capability or version sent by the Signer, or accepting that contracts fail until the user updates | CTO / backend maintainers; #2 |
| Runtime behaviour of the version guard (established by code reading only) | #205 |

## 9. Evidence (2026-12-10)

- **Derivation:** old and new library give identical XPUB, public keys at five indices, addresses and ECDSA signatures for the same
  entropy; all earlier key and address test vectors are retained.
- **Wire compatibility:** CET adaptor signatures made by the historical and by the 3.0.0 library verify under the public cryptlib
  `verify_cet_adaptor_sigs` of v1.0.0, v2.0.0, v2.0.1, v2.1.0, v2.5.0 and v3.0.0, and are rejected for another event id, another
  signer key or a corrupted byte. Signatures made with the `BTCUSD` fallback do not verify against the real template.
- **Backend (read-only inspection of the deployed servers):** all stored templates have both placeholders; all stored CET adaptor
  signatures re-verify against their own contract; settled contracts closed through confirmed CETs; all funding keys are at
  `(0, N)`.
- **Native build (earlier head, kept as history):** [native build run 48052264515](https://github.com/CadenaBitcoin/signer_app/actions/runs/48052264515) and
  [integration run 48504892927](https://github.com/CadenaBitcoin/signer_app/actions/runs/48504892927) established the correspondence of the committed
  binaries with the source at the **former** head `ec146f1523` of PR #199. After the rebase (head `600c22e8b9`) the binaries were no longer
  those, so this evidence did **not** apply to that head; the contributor corrected it.
- **Corrected head `d5fc0b12f4` (PR #199, as merged):** the artifacts of [native build run 48526173051](https://github.com/CadenaBitcoin/signer_app/actions/runs/48526173051)
  (this head) and of [run 48522253018](https://github.com/CadenaBitcoin/signer_app/actions/runs/48522253018) (the source-identical commit `600c22e8b9` cited by the pins) are
  byte-identical to the committed binaries (arm64-v8a `b0b25305…`, armeabi-v7a `ef5ebfc5…`, x86_64 `d4f6a20e…`, iOS archive `7cf58dbe…`); the
  stripped Android hashes (`b52cec93…`, `7a802be0…`, `d353a46c…`) equal the pins and were recomputed locally; all 7 iOS workflow pins equal the archive;
  the pull-request native build and the credential-free release tests passed (runs 48526173051 and 48526173100). The source is byte-identical to the head
  evaluated on 2026-12-08.
- **Post-merge check (`development` at `b3c765d`, 2026-12-10):** the committed binaries and the pins are as above; the library reports
  3.0.0 and `check_native_lib_version.sh` agrees with the three declared versions; nine exports; no forbidden symbols; `lib/` unchanged by
  the integration. The only automatic run on the merge commit was CodeQL (success); the native and release workflows do not run on a push to `development`.
- Not established here: the cryptography of the core was not independently reviewed; iOS runtime behaviour is unverified.
