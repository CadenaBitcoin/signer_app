# Backend, Signer and cryptlib compatibility contract

Status: established under Issue #35, observed 2026-12-10. This page is the compatibility contract between the DLCPlaza
backend, the Signer app, its native adapter and the cryptlib library. It records facts, decisions and open items, and keeps
them apart:

- **Fact**: observed, with the evidence named in section 9.
- **Decision**: made by the owner (the CTO).
- **Open**: not established, or not decided.
- **Target**: intended, not yet in the repository.

The build, pinning and replacement of the native binaries are described in [NATIVE_LIBRARY_BUILD.md](NATIVE_LIBRARY_BUILD.md).
This page does not repeat them. Production data of the backend is not recorded here.

## 1. Decision

**Decision (CTO, 2026-12-10, Issue #35):** cryptlib **3.0.0** is the intended next development baseline of the Signer app. It is
integrated by PR #199 (the library split into the `cryptlib-core` crate and a thin C-interface wrapper).

- **Fact:** the Signer's copy of cryptlib v3.0.0 (`flutter_plugin/cryptlib-core`) differs from the public v3.0.0 in one respect:
  the Schnorr signer that takes a caller-supplied nonce and the attestation signing are removed (Issue #22). A diff against
  the v3.0.0 tag shows removals only.
- Until #199 is merged, the embedded historical library (version 0.2.0, one derivation index) is what `development` contains.
  This page describes both generations (section 5) and marks the 3.0.0 generation as **Target** until then.
- The releases named in the text of #35 (v2.0.1, v2.1.0) were audit references. They were not adopted.
- Whether a Signer release may contain 3.0.0 is a separate matter: it needs the release authorization and the production
  release blocker in section 8 resolved.

### Three states that must not be confused

| State | Content | Where |
|---|---|---|
| **Established compatibility** (fact) | Wire format, message construction and derivation of the 3.0.0 source are compatible with the deployed backend and with the historical library, for every valid template (sections 2 to 4 and 9). This concerns the **source**. | Evidence in section 9 |
| **Approved target** (decision) | cryptlib 3.0.0 as the intended next development baseline, in the split `cryptlib-core` plus wrapper form of PR #199. | Section 1 |
| **Current integration state** (fact, observed 2026-12-10) | PR #199 is **not integrated and not accepted**. At its head `600c22e8b9` (after a rebase onto `development`) the source and the declared version are 3.0.0, but the committed binaries and their integrity pins are still the 0.2.0 set of `development`. Source and binaries do not correspond, and the plugin would refuse the library at runtime. The contributor was asked to restore the matching binaries (comment on #199). | PR #199; the general verification gap is Issue #205 |

Until #199 is merged in a corrected form, `development` contains the historical library 0.2.0, and no statement about binaries in
this page applies to 3.0.0. Compatibility of the source does not establish that a committed binary implements it.

## 2. Backend signing-request contract (fact)

*Provenance of this section:* the backend facts were established by a read-only inspection of the deployed backend (code, databases
and installed versions) carried out by the backend maintainers' side and reported to the Signer side on 2026-12-10. They were
not re-run by the Signer side, and the detailed report is kept privately.

The Signer reads these fields of the signing requirements the backend returns:

| Part | Fields |
|---|---|
| Funding inputs and refund | `signer_index`, `signer_pubkey`, `sighash`, `sighash_type` |
| CET groups | `num_digits`, `num_cets`, `digit_string_template`, `oracle_pubkey`, `signer_index`, `signer_pubkey`, `nonces`, `interval_wildcards`, `sighashes` |

- `digit_string_template` is copied by the backend, unchanged, from the oracle's event announcement. It has the form
  `Outcome:<event id>:{digit_index}:{digit_outcome}`. The backend has no default and never sends a placeholder-less template.
  Every template stored for the deployed contracts contains both placeholders.
- Keys: the backend derives the owner's key at `(0, N)` from the owner's XPUB (`N` is `signer_index`). For every existing
  contract, the funding, refund and CET signing keys are at `(0, N)`.
- `signer_index4`: the deployed backend sends no `signer_index4`. A draft that would send it exists in the backend and is
  not merged; in it, a missing value means 0. The Signer ignores such a field today (section 4).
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
  read `signer_index` and not `signer_index4`, and the same `DlcWallet` entry points. Default values applied by the app:
  `num_digits` 2, `num_cets` the number of wildcards, and the template fallback in section 3.
- **Fact:** derivation is `m/84'/coin'/0'/index4/index5`. The Signer always uses `index4 = 0` and `index5 = N` (one constant in Dart, two
  literals in the iOS plugin). The historical single-index library fixed `index4 = 0`, so the historical index `N` is the
  pair `(0, N)`. For the same entropy the historical and the 3.0.0 library give identical XPUB, public keys, addresses and ECDSA
  signatures. No wallet persistence is touched, so no migration is needed.
- **Fact:** the library refuses a signer or signing public key that it does not derive itself at `(0, N)`, so a derivation mismatch
  between backend and Signer fails closed.
- **Fact:** CET adaptor signatures are randomized. They are checked by verification, not by comparing bytes.
- **Open:** if the backend ever sends a non-zero `signer_index4`, the Signer needs an explicit mapping first (historical branches
  `index4_0` and `index4_1` contain a partial one; section 7).

## 5. Native interface

Both generations export nine C functions. The names are the same; the parameters of the four functions that take a key index
differ, so a library of one generation must not be called with the other's signatures. By its code, the version guard refuses a library of
another version: `lib_version_c` is compared with `expectedNativeLibVersion` (Dart) and `kExpectedNativeLibVersion` (iOS plugin).
This was established by reading the code; it has not been exercised at runtime (Issue #205). The repository check
`tool/check_native_lib_version.sh` compares only the three declared versions with each other, not the committed binary.

| Function | Historical (library 0.2.0, on `development`) | Target (library 3.0.0, PR #199) |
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
| Deployed API (cryptlib 2.0.0), no `signer_index4` | `signer_index` only | single-index ABI, library 0.2.0 | embedded historical copy | **Historical; current on `development`** |
| Deployed API (cryptlib 2.0.0), no `signer_index4` | `signer_index` only, `index4 = 0` | two-index ABI, library 3.0.0 (PR #199) | 3.0.0 | **Supported by the evidence in section 9** for a valid template; pending: iOS archive verification and an end-to-end run |
| Backend draft that sends `signer_index4` (not merged) | `signer_index` only | any | any | **Incomplete**: the Signer ignores the field |
| Oracle (announcement and attestation only) | not applicable | not applicable | version not established | **Open** (version); message construction observed to match |

## 7. Historical Signer branches

All are reference-only (`CLAUDE.md`). None is authoritative because it is newer.

| Branch | What it attempted | Status |
|---|---|---|
| `cryptlib`, `cryptlib1` (identical tips, `b3b8da6`, based on the 2025-11-05 import) | Switch to the external crate `dlccryptlib = "=2.0.1"` (two indices) and drop `init_from_file` and `create_final_cet_sig`. Dart and iOS hard-code `index4 = 0`. The committed binaries are not rebuilt, and there is no version guard. | Historical, **incomplete**, superseded |
| `cryptlib2` (the same seven commits rebased onto `7b63c97`, tip `47d9b5f`) | As above on the production baseline. | Historical, **incomplete**, superseded by PR #199 |
| `index4_0` (on the older base), `index4_1` (on `7b63c97`) | `cryptlib` / `cryptlib2` plus optional `signer_index4` in the request models (default 0), forwarded through Dart (manual and automatic). The iOS plugin still passes a literal 0, so Android and iOS differ. Binaries not rebuilt; no version guard. | **Incomplete**; `index4_1` is a **reference** for a future `signer_index4` mapping |
| `cryptlib-v100`, `cryptlib-v300`, `cryptlib-core` | The stacked branches of PRs #196, #198 and #199. | Not historical: the integration under review (#199 contains the other two) |

Do not mechanically merge any of the historical branches. A `signer_index4` mapping is Phase 2 work of #35 and needs a backend
that sends the field.

## 8. Open items

| Item | Owner / where |
|---|---|
| Template fallback and native error handling (production release blocker, not a development integration blocker) | #210 |
| Compile-time exclusion of oracle-side code (Backlog) | #211 |
| iOS archive verification with the rebuilt library (`ios-staging-archive-preflight.yml`, credential-free) | before a release |
| End-to-end signing run on Android and iOS against a running staging backend and oracle | before a release |
| Version of cryptlib in the oracle servers | backend maintainers |
| A `signer_index4` mapping, if the backend starts to send it | #35 Phase 2 |

## 9. Evidence (2026-12-10)

- **Derivation:** old and new library give identical XPUB, public keys at five indices, addresses and ECDSA signatures for the same
  entropy; all earlier key and address test vectors are retained.
- **Wire compatibility:** CET adaptor signatures made by the historical and by the 3.0.0 library verify under the public cryptlib
  `verify_cet_adaptor_sigs` of v1.0.0, v2.0.0, v2.0.1, v2.1.0, v2.5.0 and v3.0.0, and are rejected for another event id, another
  signer key or a corrupted byte. Signatures made with the `BTCUSD` fallback do not verify against the real template.
- **Backend (read-only inspection of the deployed servers):** all stored templates have both placeholders; all stored CET adaptor
  signatures re-verify against their own contract; settled contracts closed through confirmed CETs; all funding keys are at
  `(0, N)`.
- **Native build (superseded head):** [native build run 48052264515](https://github.com/CadenaBitcoin/signer_app/actions/runs/48052264515) and
  [integration run 48504892927](https://github.com/CadenaBitcoin/signer_app/actions/runs/48504892927) established the correspondence of the committed
  binaries with the source at the **former** head `ec146f1523` of PR #199. After the rebase (head `600c22e8b9`) the binaries were no longer
  those, so this evidence does **not** apply to the current head. It must be re-established on the corrected head.
- Not established here: the cryptography of the core was not independently reviewed; iOS runtime behaviour is unverified.
