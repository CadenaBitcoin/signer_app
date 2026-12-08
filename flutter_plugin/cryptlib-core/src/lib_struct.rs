// Copyright (c) 2025-present Cadena Bitcoin
// Distributed under the MIT software license, see the accompanying
// file COPYING or http://www.opensource.org/licenses/mit-license.php.

use crate::adaptor_signature::{
    create_cet_adaptor_signatures, create_final_cet_signature, create_final_cet_signatures,
    derive_nonce_secret, sign_hash_ecdsa_with_key, verify_cet_adaptor_signatures, verify_schnorr,
};
use crate::hd_wallet_storage::HDWalletStorage;

use bitcoin::bip32::Xpub;
use bitcoin::key::{Keypair, Secp256k1};
use bitcoin::secp256k1::{All, PublicKey, SecretKey};
use bitcoin::Address;
use secp256k1_zkp::schnorr::Signature as SchnorrSignature;
use secp256k1_zkp::{EcdsaAdaptorSignature, Scalar};
use std::sync::{OnceLock, RwLock};

pub(crate) struct Lib {
    hd_wallet_storage: Option<HDWalletStorage>,
    secp: Secp256k1<All>,
}

impl Lib {
    pub(crate) fn new_empty() -> Self {
        Self {
            hd_wallet_storage: None,
            secp: Secp256k1::new(),
        }
    }

    pub(crate) fn init_from_secret_file(
        &mut self,
        path_for_secret_file: &str,
        encryption_password: &str,
        allow_reinit: bool,
    ) -> Result<(), String> {
        if !allow_reinit && self.hd_wallet_storage.is_some() {
            return Err("Library already initialized!".to_string());
        }
        let hd_wallet_storage =
            HDWalletStorage::new_from_secret_file(path_for_secret_file, encryption_password)?;
        self.hd_wallet_storage = Some(hd_wallet_storage);
        Ok(())
    }

    // #[cfg(test)]
    pub(crate) fn init_with_entropy(
        &mut self,
        entropy: &Vec<u8>,
        network: &str,
    ) -> Result<(), String> {
        let hd_wallet = HDWalletStorage::new_with_entropy(entropy, network)?;
        self.hd_wallet_storage = Some(hd_wallet);
        Ok(())
    }

    /// Return the XPUB
    pub(crate) fn get_xpub(&self) -> Result<Xpub, String> {
        if let Some(hd_wallet) = &self.hd_wallet_storage {
            hd_wallet.get_xpub()
        } else {
            Err("Library not initialized!".to_string())
        }
    }

    fn get_child_keypair(&self, index4: u32, index5: u32) -> Result<Keypair, String> {
        if let Some(hd_wallet) = &self.hd_wallet_storage {
            hd_wallet.get_child_keypair(index4, index5)
        } else {
            Err("Library not initialized!".to_string())
        }
    }

    /// Return a child public key
    pub(crate) fn get_child_public_key(
        &self,
        index4: u32,
        index5: u32,
    ) -> Result<PublicKey, String> {
        if let Some(hd_wallet) = &self.hd_wallet_storage {
            hd_wallet.get_child_public_key(index4, index5)
        } else {
            Err("Library not initialized!".to_string())
        }
    }

    /// Return a child address
    pub(crate) fn get_address(&self, index4: u32, index5: u32) -> Result<Address, String> {
        if let Some(hd_wallet) = &self.hd_wallet_storage {
            hd_wallet.get_address(index4, index5)
        } else {
            Err("Library not initialized!".to_string())
        }
    }

    fn verify_child_public_key_intern(
        &self,
        index4: u32,
        index5: u32,
        pubkey: &PublicKey,
        print_entity: &str,
    ) -> Result<bool, String> {
        if let Some(hd_wallet) = &self.hd_wallet_storage {
            hd_wallet.verify_child_public_key_intern(index4, index5, pubkey, print_entity)
        } else {
            Err("Library not initialized!".to_string())
        }
    }

    /// Verify a child public key
    pub(crate) fn verify_child_public_key(
        &self,
        index4: u32,
        index5: u32,
        pubkey: &PublicKey,
    ) -> Result<bool, String> {
        self.verify_child_public_key_intern(index4, index5, pubkey, "Pubkey")
    }

    pub(crate) fn sign_hash_ecdsa(
        &self,
        hash: &[u8; 32],
        index4: u32,
        index5: u32,
        signer_pubkey: &PublicKey,
    ) -> Result<Vec<u8>, String> {
        let keypair = self.get_child_keypair(index4, index5)?;
        // verify pubkey
        let _ =
            self.verify_child_public_key_intern(index4, index5, signer_pubkey, "Signer pubkey")?;

        sign_hash_ecdsa_with_key(&self.secp, hash, &keypair.secret_key())
    }

    /// Derive the secret nonce (keypair) for an event and digit index, from the Oracle signing key.
    /// See `derive_nonce_secret` for the derivation.
    /// The secret must never leave the library: only the attestation signing uses it.
    fn create_derived_nonce_sec(
        &self,
        oracle_keypair: &Keypair,
        event_id: &str,
        digit_index: u8,
    ) -> Result<Keypair, String> {
        let nonce_sec = derive_nonce_secret(oracle_keypair, event_id, digit_index)?;
        Ok(Keypair::from_secret_key(&self.secp, &nonce_sec))
    }

    /// Derive the public nonce for an event and digit index.
    fn create_derived_nonce(
        &self,
        oracle_keypair: &Keypair,
        event_id: &str,
        digit_index: u8,
    ) -> Result<PublicKey, String> {
        Ok(self
            .create_derived_nonce_sec(oracle_keypair, event_id, digit_index)?
            .public_key())
    }

    /// Check that the Oracle pubkey belongs to the child key at the given indices.
    /// A mismatch is an error.
    fn verify_oracle_pubkey(
        &self,
        index4: u32,
        index5: u32,
        oracle_pubkey: &PublicKey,
    ) -> Result<(), String> {
        let _ =
            self.verify_child_public_key_intern(index4, index5, oracle_pubkey, "Oracle pubkey")?;
        Ok(())
    }

    /// Create the derived public nonces for an event, one for each digit.
    /// The nonces are deterministic: the same inputs give the same nonces.
    /// `oracle_pubkey` is checked against the child key at `(index4, index5)`.
    pub(crate) fn create_derived_nonces(
        &self,
        index4: u32,
        index5: u32,
        oracle_pubkey: &PublicKey,
        event_id: &str,
        num_digits: u8,
    ) -> Result<Vec<PublicKey>, String> {
        self.verify_oracle_pubkey(index4, index5, oracle_pubkey)?;
        let oracle_keypair = self.get_child_keypair(index4, index5)?;
        check_num_digits(num_digits)?;
        (0..num_digits)
            .map(|d| self.create_derived_nonce(&oracle_keypair, event_id, d))
            .collect()
    }

    /// Check that a public nonce is the derived nonce for the event and digit index.
    /// Compares x-only, so the nonce may be given with either parity.
    fn verify_derived_nonce(
        &self,
        oracle_keypair: &Keypair,
        event_id: &str,
        digit_index: u8,
        nonce_pub: &PublicKey,
    ) -> Result<bool, String> {
        let derived = self.create_derived_nonce(oracle_keypair, event_id, digit_index)?;
        Ok(derived.x_only_public_key().0 == nonce_pub.x_only_public_key().0)
    }

    /// Check that the given public nonces are the derived nonces for the event, one for each digit.
    /// `oracle_pubkey` is checked against the child key at `(index4, index5)`; a mismatch is an error,
    /// as is a wrong number of nonces.
    /// Return `false` if any of the nonces is not the derived nonce for its digit.
    pub(crate) fn verify_derived_nonces(
        &self,
        index4: u32,
        index5: u32,
        oracle_pubkey: &PublicKey,
        event_id: &str,
        num_digits: u8,
        nonces: &Vec<PublicKey>,
    ) -> Result<bool, String> {
        self.verify_oracle_pubkey(index4, index5, oracle_pubkey)?;
        let oracle_keypair = self.get_child_keypair(index4, index5)?;
        check_num_digits(num_digits)?;
        check_num_nonces(nonces, num_digits)?;
        for d in 0..num_digits {
            if !self.verify_derived_nonce(&oracle_keypair, event_id, d, &nonces[d as usize])? {
                return Ok(false);
            }
        }
        Ok(true)
    }

    /// Verify a Schnorr signature on a message, using a child key
    pub(crate) fn verify_schnorr(
        &self,
        msg: &str,
        signature: &SchnorrSignature,
        index4: u32,
        index5: u32,
    ) -> Result<bool, String> {
        let pubkey = self
            .get_child_public_key(index4, index5)?
            .x_only_public_key()
            .0;
        verify_schnorr(&self.secp, signature, &pubkey, msg)
    }

    pub(crate) fn combine_seckeys(secrets: &Vec<SecretKey>) -> Result<SecretKey, String> {
        if secrets.len() == 0 {
            return Err("At least one key is required".to_string());
        }
        let secret = secrets[0];
        let result = secrets.iter().skip(1).fold(secret, |accum, s| {
            accum.add_tweak(&Scalar::from(*s)).unwrap()
        });
        Ok(result)
    }

    pub(crate) fn create_cet_adaptor_sigs(
        &self,
        num_digits: u8,
        num_cets: u64,
        digit_string_template: &str,
        oracle_pubkey: &PublicKey,
        signing_key_index4: u32,
        signing_key_index5: u32,
        signing_pubkey: &PublicKey,
        nonces: &Vec<PublicKey>,
        interval_wildcards: &Vec<String>,
        sighashes: &Vec<[u8; 32]>,
    ) -> Result<Vec<EcdsaAdaptorSignature>, String> {
        // Prepare signing key
        let sign_keypair = self.get_child_keypair(signing_key_index4, signing_key_index5)?;
        // Verify signing pubkey
        let _ = self.verify_child_public_key_intern(
            signing_key_index4,
            signing_key_index5,
            signing_pubkey,
            "Signer pubkey",
        )?;

        create_cet_adaptor_signatures(
            &self.secp,
            num_digits,
            num_cets,
            digit_string_template,
            oracle_pubkey,
            &sign_keypair,
            nonces,
            interval_wildcards,
            sighashes,
        )
    }

    pub(crate) fn verify_cet_adaptor_sigs(
        &self,
        num_digits: u8,
        num_cets: u64,
        digit_string_template: &str,
        oracle_pubkey: &PublicKey,
        signing_pubkey: &PublicKey,
        nonces: &Vec<PublicKey>,
        interval_wildcards: &Vec<String>,
        sighashes: &Vec<[u8; 32]>,
        signatures: &Vec<EcdsaAdaptorSignature>,
    ) -> Result<(), String> {
        verify_cet_adaptor_signatures(
            &self.secp,
            num_digits,
            num_cets,
            digit_string_template,
            oracle_pubkey,
            signing_pubkey,
            nonces,
            interval_wildcards,
            sighashes,
            signatures,
        )
    }

    /// Create signatures on a CET when outcome signatures are available
    pub fn create_final_cet_sigs(
        &self,
        signing_key_index4: u32,
        signing_key_index5: u32,
        signing_pubkey: &PublicKey,
        other_pubkey: &PublicKey,
        num_digits: u8,
        oracle_signatures: &Vec<SchnorrSignature>,
        cet_value_wildcard: &str,
        cet_sighash: &[u8; 32],
        other_adaptor_signature: &EcdsaAdaptorSignature,
    ) -> Result<(Vec<u8>, Vec<u8>), String> {
        // Prepare signing key
        let sign_keypair = self.get_child_keypair(signing_key_index4, signing_key_index5)?;
        // verify signer pubkey
        let _ = self.verify_child_public_key_intern(
            signing_key_index4,
            signing_key_index5,
            signing_pubkey,
            "Signer pubkey",
        )?;

        create_final_cet_signatures(
            &self.secp,
            &sign_keypair,
            other_pubkey,
            num_digits,
            oracle_signatures,
            cet_value_wildcard,
            cet_sighash,
            other_adaptor_signature,
        )
    }

    /// Decrypt a signature on a CET when outcome signatures are available.
    /// Return the decrypted signature.
    pub fn create_final_cet_sig(
        &self,
        pubkey: &PublicKey,
        num_digits: u8,
        oracle_signatures: &Vec<SchnorrSignature>,
        cet_value_wildcard: &str,
        cet_sighash: &[u8; 32],
        adaptor_signature: &EcdsaAdaptorSignature,
    ) -> Result<Vec<u8>, String> {
        create_final_cet_signature(
            pubkey,
            num_digits,
            oracle_signatures,
            cet_value_wildcard,
            cet_sighash,
            adaptor_signature,
        )
    }
}

fn check_num_digits(num_digits: u8) -> Result<(), String> {
    if num_digits == 0 {
        return Err("Number of digits must be at least 1".to_string());
    }
    Ok(())
}

fn check_num_nonces(nonces: &Vec<PublicKey>, num_digits: u8) -> Result<(), String> {
    if nonces.len() != num_digits as usize {
        return Err(format!(
            "Wrong number of nonces {} {}",
            nonces.len(),
            num_digits
        ));
    }
    Ok(())
}

pub(crate) fn global_lib() -> &'static RwLock<Lib> {
    static GLOBAL_LIB: OnceLock<RwLock<Lib>> = OnceLock::new();
    GLOBAL_LIB.get_or_init(|| RwLock::new(Lib::new_empty()))
}
