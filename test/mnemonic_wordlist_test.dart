// Tests for the local BIP39 wordlist access and prefix matching (#154, WP-01).
//
// Expected values are derived from the authoritative dictionary through the
// public API of package:bip39 (the same library the app validates mnemonics
// with), never from the helper under test. All mnemonics here are artificial,
// generated from fixed test entropy; none belongs to a real or funded wallet.

import 'dart:convert';
import 'dart:typed_data';

import 'package:bip39/bip39.dart' as bip39;
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:signer/services/mnemonic_wordlist.dart';

/// SHA-256 of the official BIP39 English wordlist file
/// (bitcoin/bips, bip-0039/english.txt: one word per line, trailing newline).
const String _officialEnglishTxtSha256 =
    '2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda';

const String _alphabet = 'abcdefghijklmnopqrstuvwxyz';

String _hex(Uint8List bytes) =>
    bytes.map((int b) => b.toRadixString(16).padLeft(2, '0')).join();

/// 128 bits of test entropy whose first 11 bits are [index]; the remaining
/// bits come from a fixed xorshift32 stream seeded by [index] (deterministic,
/// not random, artificial).
Uint8List _testEntropy(int index, {bool fillRest = true}) {
  final Uint8List bytes = Uint8List(16);
  if (fillRest) {
    int state = (0x9E3779B9 ^ (index * 0x85EBCA6B)) & 0xFFFFFFFF;
    if (state == 0) state = 1;
    for (int i = 0; i < bytes.length; i++) {
      state ^= (state << 13) & 0xFFFFFFFF;
      state ^= state >> 17;
      state ^= (state << 5) & 0xFFFFFFFF;
      bytes[i] = state & 0xFF;
    }
  }
  bytes[0] = index >> 3;
  bytes[1] = ((index & 0x7) << 5) | (bytes[1] & 0x1F);
  return bytes;
}

/// Checksum-valid artificial 12-word test phrase whose first word is the
/// dictionary word at [index].
String _testPhrase(int index) => bip39.entropyToMnemonic(_hex(_testEntropy(index)));

/// The dictionary as the bip39 encoder sees it: entry i is the first word of
/// the mnemonic of entropy whose first 11 bits equal i.
final List<String> _authoritative = List<String>.generate(
  2048,
  (int i) => bip39
      .entropyToMnemonic(_hex(_testEntropy(i, fillRest: false)))
      .split(' ')
      .first,
);

List<String> _expectedMatches(String input) {
  if (input.length < 2) return const <String>[];
  final String prefix = input.toLowerCase();
  final List<String> matches =
      _authoritative.where((String w) => w.startsWith(prefix)).toList();
  matches.sort((String a, String b) => a.compareTo(b));
  return matches;
}

String _mixedCase(String s) => String.fromCharCodes(
      List<int>.generate(s.length, (int i) {
        final String c = s[i];
        return (i.isEven ? c.toUpperCase() : c).codeUnitAt(0);
      }),
    );

/// Every prefix of length 2..length of every dictionary word, plus every
/// two- and three-letter combination of a-z (most of which match nothing).
Set<String> _allTestPrefixes() {
  final Set<String> prefixes = <String>{};
  for (final String word in _authoritative) {
    for (int n = 2; n <= word.length; n++) {
      prefixes.add(word.substring(0, n));
    }
  }
  for (final String a in _alphabet.split('')) {
    for (final String b in _alphabet.split('')) {
      prefixes.add('$a$b');
      for (final String c in _alphabet.split('')) {
        prefixes.add('$a$b$c');
      }
    }
  }
  return prefixes;
}

void main() {
  group('dictionary integrity', () {
    test('the helper exposes the bip39 validator dictionary, entry by entry', () {
      expect(bip39EnglishWordlist.length, 2048);
      expect(bip39EnglishWordlist, orderedEquals(_authoritative));
    });

    test('matches the official BIP39 English wordlist byte for byte', () {
      final String file = '${bip39EnglishWordlist.join('\n')}\n';
      expect(sha256.convert(utf8.encode(file)).toString(), _officialEnglishTxtSha256);
    });

    test('contains exactly 2048 unique entries', () {
      expect(_authoritative.toSet().length, 2048);
      expect(bip39EnglishWordlist.toSet().length, 2048);
    });

    test('every entry is canonical lowercase a-z, 3 to 8 letters', () {
      final RegExp canonical = RegExp(r'^[a-z]{3,8}$');
      for (final String word in bip39EnglishWordlist) {
        expect(canonical.hasMatch(word), isTrue, reason: word);
        expect(word, word.toLowerCase());
      }
    });

    test('is in strict alphabetical order', () {
      for (int i = 1; i < _authoritative.length; i++) {
        expect(_authoritative[i - 1].compareTo(_authoritative[i]), lessThan(0),
            reason: '${_authoritative[i - 1]} / ${_authoritative[i]}');
      }
    });

    test('the first four letters identify every word (shorter words in full)', () {
      final Set<String> heads = _authoritative
          .map((String w) => w.length > 4 ? w.substring(0, 4) : w)
          .toSet();
      expect(heads.length, 2048);
    });

    test('is a constant that cannot be modified', () {
      expect(() => bip39EnglishWordlist.add('extra'), throwsUnsupportedError);
      expect(() => bip39EnglishWordlist[0] = 'changed', throwsUnsupportedError);
    });
  });

  group('prefix matching', () {
    test('offers nothing for fewer than two characters', () {
      expect(mnemonicWordSuggestions(''), isEmpty);
      for (final String c in '$_alphabet${_alphabet.toUpperCase()}'.split('')) {
        expect(mnemonicWordSuggestions(c), isEmpty, reason: c);
      }
    });

    test('returns exactly the expected set for every tested prefix', () {
      final Set<String> prefixes = _allTestPrefixes();
      // 676 + 17576 combinations plus the word prefixes, minus overlaps.
      expect(prefixes.length, greaterThan(18252));
      int matchingPrefixes = 0;
      for (final String prefix in prefixes) {
        final List<String> expected = _expectedMatches(prefix);
        expect(mnemonicWordSuggestions(prefix), orderedEquals(expected), reason: prefix);
        if (expected.isNotEmpty) matchingPrefixes++;
      }
      expect(matchingPrefixes, greaterThan(0));
    });

    test('is case-insensitive and always returns canonical lowercase', () {
      for (final String prefix in _allTestPrefixes()) {
        final List<String> expected = _expectedMatches(prefix);
        expect(mnemonicWordSuggestions(prefix.toUpperCase()), orderedEquals(expected),
            reason: prefix.toUpperCase());
        expect(mnemonicWordSuggestions(_mixedCase(prefix)), orderedEquals(expected),
            reason: _mixedCase(prefix));
      }
    });

    test('returns results in alphabetical order', () {
      for (final String prefix in _allTestPrefixes()) {
        final List<String> result = mnemonicWordSuggestions(prefix);
        for (int i = 1; i < result.length; i++) {
          expect(result[i - 1].compareTo(result[i]), lessThan(0), reason: prefix);
        }
      }
    });

    test('returns an empty result when no word matches', () {
      for (final String input in <String>[
        'zz', 'qq', 'xy', 'aa', 'xyz', 'abandonx', 'zooo', '12', 'a1', 'ab ', ' ab', 'a b', 'ä', 'äb',
      ]) {
        expect(mnemonicWordSuggestions(input), isEmpty, reason: input);
      }
    });

    test('returns only dictionary words, as an unmodifiable list', () {
      final Set<String> dictionary = _authoritative.toSet();
      final Set<String> returned = <String>{};
      for (final String prefix in _allTestPrefixes()) {
        returned.addAll(mnemonicWordSuggestions(prefix));
      }
      expect(dictionary.containsAll(returned), isTrue);
      expect(() => mnemonicWordSuggestions('ab').add('x'), throwsUnsupportedError);
    });

    test('every one of the 2048 words is reachable through autocomplete', () {
      final Set<String> reached = <String>{};
      for (final String word in _authoritative) {
        final List<String> byTwo = mnemonicWordSuggestions(word.substring(0, 2));
        final List<String> byWord = mnemonicWordSuggestions(word);
        expect(byTwo, contains(word));
        expect(byWord, contains(word));
        reached.addAll(byTwo.where((String w) => w == word));
      }
      expect(reached.length, 2048);
    });

    test('four letters leave a single suggestion; a three-letter word comes first', () {
      int unique = 0;
      int short = 0;
      for (final String word in _authoritative) {
        if (word.length >= 4) {
          expect(mnemonicWordSuggestions(word.substring(0, 4)), <String>[word]);
          unique++;
        } else {
          expect(mnemonicWordSuggestions(word).first, word);
          short++;
        }
      }
      expect(unique + short, 2048);
      expect(short, 103);
    });
  });

  group('compatibility with the existing mnemonic validator', () {
    // The production screen joins the 12 trimmed words with single spaces
    // and calls bip39.validateMnemonic (lib/src/ui/screens/mnemonic_screen.dart).
    final List<String> phrases = List<String>.generate(2048, _testPhrase);

    test('2048 deterministic artificial phrases cover every word as first word', () {
      final Set<String> firstWords = <String>{};
      for (int i = 0; i < phrases.length; i++) {
        final List<String> words = phrases[i].split(' ');
        expect(words.length, 12);
        expect(words.first, bip39EnglishWordlist[i]);
        firstWords.add(words.first);
      }
      expect(firstWords, equals(bip39EnglishWordlist.toSet()));
      expect(phrases.toSet().length, 2048);
    });

    test('the existing validator accepts every generated phrase', () {
      for (int i = 0; i < phrases.length; i++) {
        expect(bip39.validateMnemonic(phrases[i]), isTrue, reason: 'phrase $i');
        expect(bip39.mnemonicToEntropy(phrases[i]), _hex(_testEntropy(i)), reason: 'phrase $i');
      }
    });

    test('every word of every phrase is offered by autocomplete', () {
      final Set<String> used = <String>{};
      for (final String phrase in phrases) {
        for (final String word in phrase.split(' ')) {
          expect(mnemonicWordSuggestions(word.substring(0, 2)), contains(word));
          used.add(word);
        }
      }
      expect(bip39EnglishWordlist.toSet().containsAll(used), isTrue);
    });

    test('a phrase built only from autocomplete selections validates', () {
      // Simulates picking each word from the dropdown after typing two letters.
      for (int i = 0; i < phrases.length; i += 97) {
        final List<String> picked = phrases[i].split(' ').map((String word) {
          final List<String> options = mnemonicWordSuggestions(word.substring(0, 2).toUpperCase());
          return options.firstWhere((String o) => o == word);
        }).toList();
        expect(bip39.validateMnemonic(picked.join(' ')), isTrue, reason: 'phrase $i');
      }
    });

    test('a word outside the dictionary is rejected in every position', () {
      for (int i = 0; i < phrases.length; i++) {
        final List<String> words = phrases[i].split(' ');
        final int position = i % 12;
        final String original = words[position];
        // Upper case is not a dictionary word: the validator is case-sensitive,
        // which is why autocomplete inserts the canonical lowercase form.
        words[position] = original.toUpperCase();
        expect(bip39.validateMnemonic(words.join(' ')), isFalse, reason: 'phrase $i upper');
        words[position] = '${original}x';
        expect(bip39.validateMnemonic(words.join(' ')), isFalse, reason: 'phrase $i suffix');
      }
      expect(bip39.validateMnemonic(phrases[0].replaceFirst(RegExp(r'^\S+'), 'bitcoin')),
          isFalse);
    });

    test('a wrong checksum word is rejected for every phrase', () {
      for (int i = 0; i < phrases.length; i++) {
        final List<String> words = phrases[i].split(' ');
        // The last word carries 7 entropy bits and 4 checksum bits; flipping
        // its lowest bit keeps the entropy and breaks the checksum.
        final int last = _authoritative.indexOf(words.last);
        words[11] = _authoritative[last ^ 1];
        expect(bip39.validateMnemonic(words.join(' ')), isFalse, reason: 'phrase $i');
      }
    });

    test('wrong word counts and empty input are rejected', () {
      final List<String> words = phrases[1].split(' ');
      expect(bip39.validateMnemonic(words.take(11).join(' ')), isFalse);
      expect(bip39.validateMnemonic(<String>[...words, words.first].join(' ')), isFalse);
      expect(bip39.validateMnemonic(''), isFalse);
    });
  });
}
