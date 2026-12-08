// Copyright (c) 2025-present Cadena Bitcoin
// Distributed under the MIT software license, see the accompanying
// file COPYING or http://www.opensource.org/licenses/mit-license.php.

// Tests of the C interface the binaries export: the library's own C functions and the two of this crate.
// The library itself is tested in cryptlib-core (cargo test --workspace).

use crate::lib_version_c;
// The library's own C functions, exported from this crate's binaries as they are
use dlccryptlib::{
    create_cet_adaptor_sigs_c, free_cstring, get_address_c, get_public_key_c, get_xpub_c,
    init_with_entropy_c, sign_hash_ecdsa_c,
};
use std::ffi::{CStr, CString};
use std::os::raw::c_char;

const DUMMY_ENTROPY_STR: &str = "0000000000000000000000000000000000000000000000000000000000000000";
const DEFAULT_NETWORK: &str = "signet";
const XPUB: &str = "tpubDCWivZp6qaqCALCt8MyLqAb3awnWm4hfbBPjdZqirYFXYeZ5YsfbWVaPacULZTGtK1RPBSZ92UWNjnhL4fB9UVrF2FjgW8cgmBjxPBmB4iB";
const PUBKEY_0_0: &str = "0298720ece754e377af1b2716256e63c2e2427ff6ebdc66c2071c43ae80132ca32";
const PUBKEY_0_3: &str = "03b74dc470965932fc976459096526b08a0f939a95e4b72db8f9aadce18a08a72e";

/// Take a string returned by the library, and free it as a caller must
fn take(s: *mut c_char) -> String {
    assert!(!s.is_null());
    let res = unsafe { CStr::from_ptr(s) }.to_str().unwrap().to_string();
    free_cstring(s);
    res
}

fn c(s: &str) -> CString {
    CString::new(s).unwrap()
}

/// Initialize the (global) library with the dummy entropy; every test uses the same, so the tests can run in parallel
fn init() -> String {
    take(init_with_entropy_c(
        c(DUMMY_ENTROPY_STR).as_ptr(),
        c(DEFAULT_NETWORK).as_ptr(),
    ))
}

#[test]
fn test_lib_version_c() {
    let version = unsafe { CStr::from_ptr(lib_version_c()) };
    assert_eq!(version.to_str().unwrap(), env!("CARGO_PKG_VERSION"));
    // The same static string on every call (it is never freed)
    assert_eq!(lib_version_c(), lib_version_c());
}

#[test]
fn test_init_with_entropy_c() {
    assert_eq!(init(), XPUB);
    assert_eq!(take(get_xpub_c()), XPUB);
}

#[test]
fn test_init_with_entropy_c_error() {
    let res = take(init_with_entropy_c(
        c("not hex").as_ptr(),
        c(DEFAULT_NETWORK).as_ptr(),
    ));
    assert!(res.starts_with("ERROR: "), "{}", res);
}

#[test]
fn test_get_public_key_c() {
    init();
    assert_eq!(take(get_public_key_c(0, 0)), PUBKEY_0_0);
    assert_eq!(take(get_public_key_c(0, 3)), PUBKEY_0_3);
    assert_eq!(
        take(get_public_key_c(1, 0)),
        "02eb2522e05e5b4656aec2e97c85b57c2a9e2c036f4843ae4a21322fe4e6aabcaf"
    );
}

#[test]
fn test_get_address_c() {
    init();
    let address = take(get_address_c(0, 3));
    assert_eq!(address, dlccryptlib::get_address(0, 3).unwrap());
    assert!(address.starts_with("tb1q"), "{}", address);
}

#[test]
fn test_sign_hash_ecdsa_c() {
    init();
    let hash = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f";
    let sig = take(sign_hash_ecdsa_c(
        c(hash).as_ptr(),
        0,
        3,
        c(PUBKEY_0_3).as_ptr(),
    ));
    assert_eq!(
        sig,
        dlccryptlib::sign_hash_ecdsa(hash, 0, 3, PUBKEY_0_3).unwrap()
    );
    // The signer pubkey must be that of the key at the indices
    let err = take(sign_hash_ecdsa_c(
        c(hash).as_ptr(),
        0,
        0,
        c(PUBKEY_0_3).as_ptr(),
    ));
    assert!(err.starts_with("ERROR: "), "{}", err);
}

#[test]
fn test_create_cet_adaptor_sigs_c_error() {
    init();
    // A template without the placeholders is refused by the library
    let err = take(create_cet_adaptor_sigs_c(
        1,
        1,
        c("BTCUSD").as_ptr(),
        c(PUBKEY_0_0).as_ptr(),
        0,
        3,
        c(PUBKEY_0_3).as_ptr(),
        c(PUBKEY_0_0).as_ptr(),
        c("1").as_ptr(),
        c("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f").as_ptr(),
    ));
    assert!(
        err.starts_with("ERROR: Invalid digit string template"),
        "{}",
        err
    );
}

#[test]
fn test_free_cstring_null() {
    // Freeing a null pointer is allowed and does nothing
    free_cstring(std::ptr::null_mut());
}
