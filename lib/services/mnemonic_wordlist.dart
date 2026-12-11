/// Local access to the BIP39 English wordlist and prefix matching for
/// mnemonic word entry (#154).
///
/// Single source of truth: [bip39EnglishWordlist] is the very `WORDLIST`
/// constant that `package:bip39` uses in `validateMnemonic`,
/// `mnemonicToEntropy` and `entropyToMnemonic`. It is referenced, not copied;
/// this repository holds no second dictionary.
///
/// Everything here is pure: no UI, network, persistence, logging or
/// cryptography. The input of [mnemonicWordSuggestions] is a fragment of the
/// user's private recovery phrase: never log, store or transmit it.
library;

// package:bip39 does not export its wordlist. #154 authorizes this one
// localized implementation import so that autocomplete reuses the validator's
// own dictionary instead of a copy. Re-check it on any bip39 upgrade.
// ignore: implementation_imports
import 'package:bip39/src/wordlists/english.dart' as bip39_english;

/// Fewest characters a user must type before suggestions are offered.
const int mnemonicSuggestionMinPrefixLength = 2;

/// The BIP39 English wordlist the mnemonic validator uses: 2048 unique,
/// lowercase words. A compile-time constant: any attempt to modify it throws.
const List<String> bip39EnglishWordlist = bip39_english.WORDLIST;

/// Every BIP39 English word that starts with [input], case-insensitively,
/// in alphabetical order and in canonical lowercase form.
///
/// Returns an empty list when [input] is shorter than
/// [mnemonicSuggestionMinPrefixLength] or when no word matches. [input] is
/// not trimmed: a prefix containing whitespace matches nothing.
List<String> mnemonicWordSuggestions(String input) {
  if (input.length < mnemonicSuggestionMinPrefixLength) {
    return const <String>[];
  }
  final String prefix = input.toLowerCase();
  final List<String> matches = bip39EnglishWordlist
      .where((String word) => word.startsWith(prefix))
      .toList()
    ..sort();
  return List<String>.unmodifiable(matches);
}
