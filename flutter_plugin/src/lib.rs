// Copyright (c) 2025-present Cadena Bitcoin
// Distributed under the MIT software license, see the accompanying
// file COPYING or http://www.opensource.org/licenses/mit-license.php.

//! The C interface of the DLC crypto library for the signer app (Android .so, iOS .a).
//!
//! A thin wrapper: every function converts its C parameters, calls the same-named function of
//! `dlccryptlib` (the library, in `cryptlib-core`), and returns the result as a C string,
//! or an error as a C string with an "ERROR: " prefix. All cryptography is in `dlccryptlib`.
//! A returned string is freed with `free_cstring`, except the static one of `lib_version_c`.

#[cfg(test)]
mod test_lib;

use dlccryptlib::{
    create_cet_adaptor_sigs, get_address, get_public_key, get_xpub, init, init_with_entropy,
    sign_hash_ecdsa,
};
use std::ffi::{CStr, CString};
use std::os::raw::c_char;

/// Return the version of this library (the package version from Cargo.toml of this wrapper crate).
/// Callers compare it with the version they were written for, and refuse to work with any other build,
/// so that a stale prebuilt binary is detected instead of being called with a mismatching interface.
/// The result points to a static string: it must NOT be freed (do not pass it to `free_cstring`).
#[no_mangle]
pub extern "C" fn lib_version_c() -> *const c_char {
    concat!(env!("CARGO_PKG_VERSION"), "\0").as_ptr() as *const c_char
}

/// Initialize the library, provide the secret as parameter. Return the XPUB.
#[no_mangle]
pub extern "C" fn init_with_entropy_c(
    entropy: *const c_char,
    network: *const c_char,
) -> *mut c_char {
    // Convert input parameter from raw pointer to Rust string
    let entropy_str = unsafe {
        CStr::from_ptr(entropy)
            .to_str()
            .unwrap_or("Error in entropy parameter")
    };
    let network_str = unsafe {
        CStr::from_ptr(network)
            .to_str()
            .unwrap_or("Error in network parameter")
    };

    match init_with_entropy(entropy_str, network_str) {
        Ok(xpub) => {
            // Return as a C string
            CString::new(xpub).unwrap().into_raw()
        }
        Err(e) => error_as_cstr_prefix(e),
    }
}

/// Return a child public key (specified by its index).
#[no_mangle]
pub extern "C" fn get_public_key_c(index4: u32, index5: u32) -> *mut c_char {
    match get_public_key(index4, index5) {
        Ok(pubkey) => {
            // Return as a C string
            CString::new(pubkey).unwrap().into_raw()
        }
        Err(e) => error_as_cstr_prefix(e),
    }
}

/// Sign a hash with a child private key (specified by its index).
#[no_mangle]
pub extern "C" fn sign_hash_ecdsa_c(
    hash: *const c_char,
    signer_index4: u32,
    signer_index5: u32,
    signer_pubkey: *const c_char,
) -> *mut c_char {
    // Convert input parameter from raw pointer to Rust string
    let hash_str = unsafe {
        CStr::from_ptr(hash)
            .to_str()
            .unwrap_or("Error in hash parameter")
    };
    let signer_pubkey_str = unsafe {
        CStr::from_ptr(signer_pubkey)
            .to_str()
            .unwrap_or("Error in signer_pubkey parameter")
    };

    match sign_hash_ecdsa(hash_str, signer_index4, signer_index5, signer_pubkey_str) {
        Ok(sig) => {
            // Return as a C string
            CString::new(sig).unwrap().into_raw()
        }
        Err(e) => error_as_cstr_prefix(e),
    }
}

/// Create adaptor signatures for a number of CETs
#[no_mangle]
pub extern "C" fn create_cet_adaptor_sigs_c(
    num_digits: u8,
    num_cets: u32,
    digit_string_template: *const c_char,
    oracle_pubkey: *const c_char,
    signing_key_index4: u32,
    signing_key_index5: u32,
    signing_pubkey: *const c_char,
    nonces: *const c_char,
    interval_wildcards: *const c_char,
    sighashes: *const c_char,
) -> *mut c_char {
    // Convert input parameter from raw pointer to Rust string
    let digit_string_template_str = unsafe {
        CStr::from_ptr(digit_string_template)
            .to_str()
            .unwrap_or("Error in digit_string_template parameter")
    };
    let oracle_pubkey_str = unsafe {
        CStr::from_ptr(oracle_pubkey)
            .to_str()
            .unwrap_or("Error in oracle_pubkey parameter")
    };
    let signing_pubkey_str = unsafe {
        CStr::from_ptr(signing_pubkey)
            .to_str()
            .unwrap_or("Error in signing_pubkey parameter")
    };
    let nonces_str = unsafe {
        CStr::from_ptr(nonces)
            .to_str()
            .unwrap_or("Error in nonces parameter")
    };
    let interval_wildcards_str = unsafe {
        CStr::from_ptr(interval_wildcards)
            .to_str()
            .unwrap_or("Error in interval_wildcards parameter")
    };
    let sighashes_str = unsafe {
        CStr::from_ptr(sighashes)
            .to_str()
            .unwrap_or("Error in sighashes parameter")
    };

    match create_cet_adaptor_sigs(
        num_digits,
        num_cets as u64,
        digit_string_template_str,
        oracle_pubkey_str,
        signing_key_index4,
        signing_key_index5,
        signing_pubkey_str,
        nonces_str,
        interval_wildcards_str,
        sighashes_str,
    ) {
        Ok(sigs) => {
            // Return as a C string
            CString::new(sigs).unwrap().into_raw()
        }
        Err(e) => error_as_cstr_prefix(e),
    }
}

#[no_mangle]
pub extern "C" fn get_xpub_c() -> *mut c_char {
    match get_xpub() {
        Ok(xpub) => CString::new(xpub).unwrap().into_raw(),
        Err(e) => error_as_cstr_prefix(e),
    }
}

#[no_mangle]
pub extern "C" fn get_address_c(index4: u32, index5: u32) -> *mut c_char {
    match get_address(index4, index5) {
        Ok(address) => CString::new(address).unwrap().into_raw(),
        Err(e) => error_as_cstr_prefix(e),
    }
}

#[no_mangle]
pub extern "C" fn init_from_file_c(path: *const c_char, password: *const c_char) -> *mut c_char {
    let path_str = unsafe {
        CStr::from_ptr(path)
            .to_str()
            .unwrap_or("Error in path parameter")
    };
    let password_str = unsafe {
        CStr::from_ptr(password)
            .to_str()
            .unwrap_or("Error in password parameter")
    };

    match init(path_str, password_str, false) {
        Ok(xpub) => CString::new(xpub).unwrap().into_raw(),
        Err(e) => error_as_cstr_prefix(e),
    }
}

#[no_mangle]
pub extern "C" fn free_cstring(s: *mut c_char) {
    unsafe {
        if s.is_null() {
            return;
        }
        let _ = CString::from_raw(s);
    }
}

// Return error with an "ERROR: " prefix, as a C string
fn error_as_cstr_prefix(error: String) -> *mut c_char {
    CString::new(format!("ERROR: {}", error))
        .unwrap()
        .into_raw()
}
