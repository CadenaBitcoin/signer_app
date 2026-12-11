// Copyright (c) 2025-present Cadena Bitcoin
// Distributed under the MIT software license, see the accompanying
// file COPYING or http://www.opensource.org/licenses/mit-license.php.

//! The C interface of the DLC crypto library for the signer app (Android .so, iOS .a).
//!
//! The library, `dlccryptlib` (cryptlib, in `cryptlib-core`), has a C interface of its own:
//! `init_with_entropy_c`, `get_xpub_c`, `get_public_key_c`, `get_address_c`, `sign_hash_ecdsa_c`,
//! `create_cet_adaptor_sigs_c` and `free_cstring`. They are exported from the binaries of this crate
//! as they are (this crate links the library in).
//! This crate adds the two functions the app needs and the library does not have:
//! `init_from_file_c` (calls the library's `init`) and `lib_version_c` (this crate's version).
//! A returned string is freed with `free_cstring`, except the static one of `lib_version_c`.

#[cfg(test)]
mod test_lib;

use dlccryptlib::init;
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

// Return error with an "ERROR: " prefix, as a C string
fn error_as_cstr_prefix(error: String) -> *mut c_char {
    CString::new(format!("ERROR: {}", error))
        .unwrap()
        .into_raw()
}
