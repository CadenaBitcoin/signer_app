// Widget tests for the mnemonic word autocomplete (#154) in the production
// seed-phrase screen, MnemonicScreen, which both mnemonic entry flows use
// (sign-up -> ChooseOptionsScreen, sign-in -> LoginUsingMnemonicScreen).
// Only artificial words are typed; the full phrase used is the public BIP39
// test vector for all-zero entropy. No test reaches wallet storage.
//
// MnemonicScreen reads BuildConfig, which fails closed without an explicit
// environment, so this file needs the staging configuration:
//   flutter test --flavor staging --dart-define-from-file=config/build/staging.json

import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:signer/services/mnemonic_wordlist.dart';
import 'package:signer/src/ui/controllers/appController.dart';
import 'package:signer/src/ui/screens/mnemonic_screen.dart';
import 'package:signer/src/ui/widgets/mnemonic_word_field.dart';

const Size _phone = Size(360, 780); // logical pixels
const double _keyboard = 300; // logical pixels
const double _dpr = 3;

final Finder _suggestions = find.byKey(const Key('mnemonic-suggestions'));

Finder _field(int number) => find.byKey(ValueKey<String>('mnemonic-word-$number'));

Finder _textField(int number) =>
    find.descendant(of: _field(number), matching: find.byType(TextField));

Finder _option(String word) => find.byKey(ValueKey<String>('mnemonic-suggestion-$word'));

TextField _textFieldWidget(WidgetTester tester, int number) =>
    tester.widget<TextField>(_textField(number));

String _text(WidgetTester tester, int number) => _textFieldWidget(tester, number).controller!.text;

bool _hasFocus(WidgetTester tester, int number) =>
    _textFieldWidget(tester, number).focusNode!.hasFocus;

int? _focusedField(WidgetTester tester) {
  for (int n = 1; n <= 12; n++) {
    if (_hasFocus(tester, n)) return n;
  }
  return null;
}

/// The options currently built, in display order.
List<String> _visibleOptions(WidgetTester tester) => tester
    .widgetList<InkWell>(find.descendant(of: _suggestions, matching: find.byType(InkWell)))
    .map((InkWell w) => (w.key! as ValueKey<String>).value.replaceFirst('mnemonic-suggestion-', ''))
    .toList();

int _optionCount(WidgetTester tester) {
  final ListView list =
      tester.widget<ListView>(find.descendant(of: _suggestions, matching: find.byType(ListView)));
  return (list.childrenDelegate as SliverChildBuilderDelegate).childCount!;
}

Future<void> _pumpScreen(WidgetTester tester, {bool keyboardOpen = false}) async {
  tester.view.devicePixelRatio = _dpr;
  tester.view.physicalSize = _phone * _dpr;
  tester.view.viewInsets =
      keyboardOpen ? const FakeViewPadding(bottom: _keyboard * _dpr) : FakeViewPadding.zero;
  addTearDown(tester.view.reset);
  Get.put<AppController>(AppController());
  addTearDown(Get.reset);
  await tester.pumpWidget(const GetMaterialApp(
    home: MnemonicScreen(email: 'wp02-test@example.invalid', password: 'not-a-password'),
  ));
  await tester.pumpAndSettle();
}

/// Taps Verify and returns once its snackbar is visible.
Future<void> _tapVerify(WidgetTester tester) async {
  await tester.ensureVisible(find.text('Verify'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Verify'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// Lets the snackbar time out so that no timer outlives the test.
Future<void> _dismissSnackbar(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

/// Scrolls the field into view and taps it. [alignment] 1.0 leaves it at the
/// bottom of the visible area, as the system does when a field gains focus
/// behind the keyboard; 0.0 moves it as far up as the page allows.
Future<void> _focus(WidgetTester tester, int number, {double alignment = 1.0}) async {
  await Scrollable.ensureVisible(tester.element(_field(number)), alignment: alignment);
  await tester.pumpAndSettle();
  await tester.tap(_textField(number));
  await tester.pumpAndSettle();
}

/// Types [chars] one keystroke at a time into the focused field, as the
/// keyboard does (a multi-character jump would be rejected as a paste).
Future<void> _type(WidgetTester tester, int number, String chars) async {
  String current = _text(tester, number);
  for (final String c in chars.split('')) {
    current += c;
    tester.testTextInput.enterText(current);
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _backspace(WidgetTester tester, int number, int count) async {
  String current = _text(tester, number);
  for (int i = 0; i < count; i++) {
    current = current.substring(0, current.length - 1);
    tester.testTextInput.enterText(current);
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

/// Drags the dropdown list (only the list, as a finger would; the
/// scrollUntilVisible helper would also scroll the page) until [word] is
/// fully inside it.
Future<void> _reveal(WidgetTester tester, String word) async {
  final Finder list = find.descendant(of: _suggestions, matching: find.byType(ListView));
  for (int i = 0; i < 60; i++) {
    if (_option(word).evaluate().isNotEmpty) {
      final Rect visible = tester.getRect(_suggestions);
      final Rect option = tester.getRect(_option(word));
      if (option.top >= visible.top - 0.5 && option.bottom <= visible.bottom + 0.5) return;
    }
    await tester.drag(list, const Offset(0, -MnemonicWordField.optionExtent));
    await tester.pumpAndSettle();
  }
  fail('suggestion "$word" could not be scrolled into view');
}

Future<void> _select(WidgetTester tester, String word) async {
  await _reveal(tester, word);
  await tester.tap(_option(word));
  await tester.pumpAndSettle();
}

void main() {
  // A tap that would land on something other than the intended suggestion
  // fails the test instead of only printing a warning.
  setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);

  testWidgets('no suggestions before two characters, then every match in order', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 1);

    await _type(tester, 1, 'a');
    expect(_suggestions, findsNothing);

    await _type(tester, 1, 'c');
    expect(_suggestions, findsOneWidget);
    final List<String> expected = mnemonicWordSuggestions('ac');
    expect(_optionCount(tester), expected.length);
    final List<String> visible = _visibleOptions(tester);
    expect(visible, orderedEquals(expected.take(visible.length)));
    // The last match is reachable by scrolling the dropdown.
    await _reveal(tester, expected.last);
    expect(_option(expected.last), findsOneWidget);
    expect(_hasFocus(tester, 1), isTrue);
  });

  testWidgets('suggestions narrow while typing; nothing is selected automatically', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 1);

    await _type(tester, 1, 'acc');
    expect(_visibleOptions(tester), orderedEquals(mnemonicWordSuggestions('acc')));
    expect(_visibleOptions(tester), <String>['access', 'accident', 'account', 'accuse']);

    await _type(tester, 1, 'o');
    expect(_visibleOptions(tester), <String>['account']);
    // A single remaining match is offered, not inserted, and focus stays.
    expect(_text(tester, 1), 'acco');
    expect(_focusedField(tester), 1);

    await _type(tester, 1, 'u');
    expect(_text(tester, 1), 'accou');
    expect(_visibleOptions(tester), <String>['account']);
  });

  testWidgets('tapping a suggestion inserts it and advances focus', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 1);
    await _type(tester, 1, 'acc');

    await _select(tester, 'account');

    expect(_text(tester, 1), 'account');
    expect(_focusedField(tester), 2);
    expect(_suggestions, findsNothing);
  });

  testWidgets('upper-case input matches and inserts the canonical lowercase word', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 3);
    await _type(tester, 3, 'ZO');
    expect(_visibleOptions(tester), <String>['zone', 'zoo']);

    await _select(tester, 'zoo');
    expect(_text(tester, 3), 'zoo');
    expect(_focusedField(tester), 4);
  });

  testWidgets('selecting the last word releases focus and closes the keyboard', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 12);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await _type(tester, 12, 'ab');
    await _select(tester, 'about');

    expect(_text(tester, 12), 'about');
    expect(_focusedField(tester), isNull);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(_suggestions, findsNothing);
  });

  testWidgets('manual entry and later correction remain possible', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 1);

    await _type(tester, 1, 'ability');
    expect(_text(tester, 1), 'ability');
    // The keyboard action key moves on without choosing a suggestion.
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(_focusedField(tester), 2);
    expect(_text(tester, 1), 'ability');

    // Go back and correct the word.
    await _focus(tester, 1);
    await _backspace(tester, 1, 5);
    expect(_text(tester, 1), 'ab');
    await _type(tester, 1, 'le');
    expect(_visibleOptions(tester), <String>['able']);
    await _select(tester, 'able');
    expect(_text(tester, 1), 'able');
    expect(_focusedField(tester), 2);
  });

  testWidgets('the dropdown closes when the field loses focus', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 1);
    await _type(tester, 1, 'ac');
    expect(_suggestions, findsOneWidget);

    await _focus(tester, 4);
    expect(_focusedField(tester), 4);
    expect(_suggestions, findsNothing);
    expect(_text(tester, 1), 'ac');
  });

  testWidgets('a prefix without a matching word is flagged', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 1);

    await _type(tester, 1, 'zz');
    expect(_suggestions, findsNothing);
    expect(find.byKey(const Key('mnemonic-no-match')), findsOneWidget);

    await _backspace(tester, 1, 1);
    expect(find.byKey(const Key('mnemonic-no-match')), findsNothing);
    await _type(tester, 1, 'o');
    expect(find.byKey(const Key('mnemonic-no-match')), findsNothing);
    expect(_visibleOptions(tester), <String>['zone', 'zoo']);
  });

  testWidgets('the existing whitespace and paste restrictions are kept', (tester) async {
    await _pumpScreen(tester);
    await _focus(tester, 1);

    // A multi-character jump (a paste) is rejected.
    tester.testTextInput.enterText('abandon');
    await tester.pumpAndSettle();
    expect(_text(tester, 1), '');

    await _type(tester, 1, 'ab');
    tester.testTextInput.enterText('ab ');
    await tester.pumpAndSettle();
    expect(_text(tester, 1), 'ab');
  });

  testWidgets('operating-system suggestions are switched off for the fields only', (tester) async {
    await _pumpScreen(tester);
    for (int n = 1; n <= 12; n++) {
      final TextField field = _textFieldWidget(tester, n);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
      expect(field.textCapitalization, TextCapitalization.none);
      expect(field.smartDashesType, SmartDashesType.disabled);
      expect(field.smartQuotesType, SmartQuotesType.disabled);
      expect(field.textInputAction, n < 12 ? TextInputAction.next : TextInputAction.done);
    }

    // The configuration actually sent to the platform keyboard.
    tester.testTextInput.log.clear();
    await _focus(tester, 5);
    final MethodCall setClient =
        tester.testTextInput.log.lastWhere((MethodCall c) => c.method == 'TextInput.setClient');
    final Map<dynamic, dynamic> config =
        (setClient.arguments as List<dynamic>)[1] as Map<dynamic, dynamic>;
    expect(config['autocorrect'], isFalse);
    expect(config['enableSuggestions'], isFalse);
    expect(config['enableIMEPersonalizedLearning'], isFalse);
    expect(config['textCapitalization'], 'TextCapitalization.none');
    expect(config['smartDashesType'], '0');
    expect(config['smartQuotesType'], '0');
  });

  group('dropdown placement with the keyboard open', () {
    const double keyboardTop = 780 - _keyboard;

    testWidgets('a bottom field opens upwards, fully above the keyboard', (tester) async {
      await _pumpScreen(tester, keyboardOpen: true);
      await _focus(tester, 12);
      await _type(tester, 12, 'ab');

      final Rect field = tester.getRect(_field(12));
      final Rect list = tester.getRect(_suggestions);
      expect(field.bottom, lessThanOrEqualTo(keyboardTop));
      expect(list.bottom, lessThanOrEqualTo(field.top));
      expect(list.top, greaterThanOrEqualTo(0));
      expect(list.height,
          lessThanOrEqualTo(MnemonicWordField.maxVisibleOptions * MnemonicWordField.optionExtent));

      // Every option can be scrolled to and tapped above the keyboard.
      final String last = mnemonicWordSuggestions('ab').last;
      await _reveal(tester, last);
      expect(tester.getRect(_option(last)).bottom, lessThanOrEqualTo(keyboardTop));
      await tester.tap(_option(last));
      await tester.pumpAndSettle();
      expect(_text(tester, 12), last);
    });

    testWidgets('the dropdown follows its field when the page scrolls while it is open',
        (tester) async {
      await _pumpScreen(tester, keyboardOpen: true);
      await _focus(tester, 12); // field just above the keyboard
      await _type(tester, 12, 'ab');
      expect(tester.getRect(_suggestions).bottom,
          lessThanOrEqualTo(tester.getRect(_field(12)).top));

      // Scroll the page so the field moves up while the dropdown stays open.
      // The outermost scrollable around the field is the screen's ListView.
      final ScrollPosition page = tester
          .state<ScrollableState>(
              find.ancestor(of: _field(12), matching: find.byType(Scrollable)).last)
          .position;
      page.jumpTo(page.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(_focusedField(tester), 12);

      final Rect field = tester.getRect(_field(12));
      final Rect list = tester.getRect(_suggestions);
      expect(list.top, greaterThanOrEqualTo(field.bottom)); // flipped downwards
      expect(list.bottom, lessThanOrEqualTo(keyboardTop));

      final String last = mnemonicWordSuggestions('ab').last;
      await _select(tester, last);
      expect(_text(tester, 12), last);
    });

    testWidgets('a top field opens downwards, above the keyboard', (tester) async {
      await _pumpScreen(tester, keyboardOpen: true);
      await _focus(tester, 1, alignment: 0.0);
      await _type(tester, 1, 'ab');

      final Rect field = tester.getRect(_field(1));
      final Rect list = tester.getRect(_suggestions);
      expect(list.top, greaterThanOrEqualTo(field.bottom));
      expect(list.bottom, lessThanOrEqualTo(keyboardTop));
    });

    testWidgets('every field keeps its dropdown on screen, wherever it is scrolled',
        (tester) async {
      await _pumpScreen(tester, keyboardOpen: true);
      for (final (int n, double alignment) in <(int, double)>[
        for (int n = 1; n <= 12; n++) ...<(int, double)>[(n, 0.0), (n, 1.0)],
      ]) {
        await _focus(tester, n, alignment: alignment);
        await _backspace(tester, n, _text(tester, n).length);
        await _type(tester, n, 'ab');
        final Rect field = tester.getRect(_field(n));
        final Rect list = tester.getRect(_suggestions);
        final String at = 'field $n, alignment $alignment';
        expect(field.bottom, lessThanOrEqualTo(keyboardTop), reason: at);
        expect(list.top, greaterThanOrEqualTo(0), reason: at);
        expect(list.bottom, lessThanOrEqualTo(keyboardTop), reason: at);
        expect(list.overlaps(field.deflate(1)), isFalse, reason: at);
        expect(list.height, greaterThanOrEqualTo(MnemonicWordField.optionExtent), reason: at);
      }
    });
  });

  testWidgets('Verify still refuses an incomplete phrase', (tester) async {
    await _pumpScreen(tester);
    await _tapVerify(tester);
    expect(find.text('Please enter all 12 words'), findsOneWidget);
    await _dismissSnackbar(tester);
  });

  testWidgets('a phrase entered through suggestions is the one Verify validates',
      (tester) async {
    await _pumpScreen(tester);
    // Public BIP39 test vector (all-zero entropy): artificial, never a wallet.
    const List<String> phrase = <String>[
      'abandon', 'abandon', 'abandon', 'abandon', 'abandon', 'abandon',
      'abandon', 'abandon', 'abandon', 'abandon', 'abandon', 'about',
    ];
    await _focus(tester, 1);
    for (int n = 1; n <= 12; n++) {
      expect(_focusedField(tester), n);
      await _type(tester, n, phrase[n - 1].substring(0, 3));
      await _select(tester, phrase[n - 1]);
    }
    expect(_focusedField(tester), isNull);

    // MnemonicScreen._verify trims the 12 fields, joins them with single
    // spaces and calls bip39.validateMnemonic; a valid phrase would go on to
    // wallet storage, which a test must not reach, so check the input here.
    final String entered = List<String>.generate(12, (int i) => _text(tester, i + 1).trim()).join(' ');
    expect(entered, phrase.join(' '));
    expect(bip39.validateMnemonic(entered), isTrue);

    // 'able' (index 2) differs from 'about' (index 3) only in a checksum
    // bit: corrected to it, the phrase is refused by the unchanged Verify.
    await _focus(tester, 12);
    await _backspace(tester, 12, 3);
    await _type(tester, 12, 'l');
    await _select(tester, 'able');
    await _tapVerify(tester);
    expect(find.text('Invalid mnemonic. Please check again.'), findsOneWidget);
    await _dismissSnackbar(tester);
  });
}
