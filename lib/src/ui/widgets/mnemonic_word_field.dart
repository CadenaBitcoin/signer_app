import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../services/mnemonic_wordlist.dart';
import '../theme/colors.dart';
import 'appTextField.dart' show NoPasteFormatter;

/// One recovery-word input with local BIP39 word suggestions (#154).
///
/// Interaction model (CTO-approved, WP-01):
/// * No suggestions before two characters; then every matching BIP39 English
///   word in a scrollable dropdown, narrowing with each character.
/// * The field keeps focus while suggestions are shown; typing is never
///   interrupted, and nothing is ever selected automatically, not even a
///   single remaining match or by the keyboard's action key.
/// * Tapping a suggestion puts its canonical lowercase form in the field and
///   calls [onWordSelected]; the parent moves focus (next field, or release
///   focus after the last one).
/// * Operating-system autocorrection, suggestions, personalized learning and
///   automatic capitalization are switched off for this field only.
/// * The existing mnemonic input restrictions are kept: no whitespace and no
///   paste ([NoPasteFormatter]).
///
/// The dropdown opens below the field when there is room above the keyboard,
/// otherwise above it, and is never taller than the visible space.
///
/// The text is part of a private recovery phrase: this widget does not log,
/// store or transmit it; suggestions are computed locally.
class MnemonicWordField extends StatefulWidget {
  const MnemonicWordField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hintText,
    this.onWordSelected,
    this.textInputAction = TextInputAction.next,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;

  /// Called after the user explicitly taps a suggestion; the field already
  /// holds the word.
  final ValueChanged<String>? onWordSelected;

  /// The keyboard action key moves focus (`next`) or closes the keyboard
  /// (`done`). It never selects a suggestion.
  final TextInputAction textInputAction;

  /// Height of one suggestion row.
  static const double optionExtent = 44;

  /// Rows shown before the list scrolls; the half row signals that it does.
  static const double maxVisibleOptions = 4.5;

  @override
  State<MnemonicWordField> createState() => _MnemonicWordFieldState();
}

class _MnemonicWordFieldState extends State<MnemonicWordField> with WidgetsBindingObserver {
  static const double _gap = 4;
  static const double _screenMargin = 8;

  final GlobalKey _anchorKey = GlobalKey();
  final ScrollController _optionsScrollController = ScrollController();
  final List<ScrollPosition> _ancestorPositions = <ScrollPosition>[];

  List<String> _suggestions = const <String>[];
  double? _spaceAbove;
  double? _spaceBelow;
  bool _measureScheduled = false;

  @override
  void initState() {
    super.initState();
    _suggestions = mnemonicWordSuggestions(widget.controller.text);
    widget.controller.addListener(_handleTextChanged);
    widget.focusNode.addListener(_handleFocusChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(MnemonicWordField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleTextChanged);
      widget.controller.addListener(_handleTextChanged);
      _suggestions = mnemonicWordSuggestions(widget.controller.text);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_handleFocusChanged);
      widget.focusNode.addListener(_handleFocusChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleTextChanged);
    widget.focusNode.removeListener(_handleFocusChanged);
    WidgetsBinding.instance.removeObserver(this);
    _detachScrollListeners();
    _optionsScrollController.dispose();
    super.dispose();
  }

  // Rebuilds on every text change, not only when the suggestions change:
  // the no-match indicator depends on the text length too ('z' -> 'zz').
  void _handleTextChanged() {
    final List<String> next = mnemonicWordSuggestions(widget.controller.text);
    if (!listEquals(next, _suggestions) && _optionsScrollController.hasClients) {
      _optionsScrollController.jumpTo(0);
    }
    setState(() => _suggestions = next);
    _scheduleMeasure();
  }

  void _handleFocusChanged() {
    if (widget.focusNode.hasFocus) {
      _attachScrollListeners();
      _scheduleMeasure();
    } else {
      _detachScrollListeners();
    }
    setState(() {});
  }

  // The keyboard opening or closing changes the visible space.
  @override
  void didChangeMetrics() {
    if (widget.focusNode.hasFocus) {
      _scheduleMeasure();
    }
  }

  // Every enclosing scrollable can move the field, including a ListView
  // around a non-scrolling GridView.
  void _attachScrollListeners() {
    _detachScrollListeners();
    ScrollableState? scrollable = context.findAncestorStateOfType<ScrollableState>();
    while (scrollable != null) {
      final ScrollPosition position = scrollable.position;
      position.addListener(_scheduleMeasure);
      _ancestorPositions.add(position);
      scrollable = scrollable.context.findAncestorStateOfType<ScrollableState>();
    }
  }

  void _detachScrollListeners() {
    for (final ScrollPosition position in _ancestorPositions) {
      position.removeListener(_scheduleMeasure);
    }
    _ancestorPositions.clear();
  }

  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      _measure();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // Measures, after layout, how much of the screen is free above the field
  // and between the field and the keyboard (or the bottom system inset).
  void _measure() {
    if (!mounted) return;
    final RenderObject? object = _anchorKey.currentContext?.findRenderObject();
    if (object is! RenderBox || !object.attached || !object.hasSize) return;
    final MediaQueryData view = MediaQueryData.fromView(View.of(context));
    final double top = object.localToGlobal(Offset.zero).dy;
    final double bottom = top + object.size.height;
    final double visibleBottom =
        view.size.height - math.max(view.viewInsets.bottom, view.viewPadding.bottom);
    final double above = top - view.viewPadding.top - _gap - _screenMargin;
    final double below = visibleBottom - bottom - _gap - _screenMargin;
    if (_spaceAbove == null ||
        _spaceBelow == null ||
        (above - _spaceAbove!).abs() > 0.5 ||
        (below - _spaceBelow!).abs() > 0.5) {
      setState(() {
        _spaceAbove = above;
        _spaceBelow = below;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    const double extent = MnemonicWordField.optionExtent;
    final double preferred =
        math.min(_suggestions.length.toDouble(), MnemonicWordField.maxVisibleOptions) * extent;
    final double below = _spaceBelow ?? double.infinity;
    final double above = _spaceAbove ?? 0;
    // Open downwards when the preferred list fits or there is more room below.
    final bool openDown = below >= preferred || below >= above;
    final double available = math.max(openDown ? below : above, extent);
    final double maxListHeight = math.min(MnemonicWordField.maxVisibleOptions * extent, available);

    return RawAutocomplete<String>(
      textEditingController: widget.controller,
      focusNode: widget.focusNode,
      optionsViewOpenDirection:
          openDown ? OptionsViewOpenDirection.down : OptionsViewOpenDirection.up,
      optionsBuilder: (TextEditingValue value) => mnemonicWordSuggestions(value.text),
      onSelected: (String word) => widget.onWordSelected?.call(word),
      // The field's submit callback is deliberately unused: in RawAutocomplete
      // it would select the highlighted (first) option, an implicit choice.
      fieldViewBuilder: (BuildContext context, TextEditingController controller,
              FocusNode focusNode, VoidCallback onFieldSubmitted) =>
          _buildField(controller, focusNode),
      optionsViewBuilder: (BuildContext context, AutocompleteOnSelected<String> onSelected,
              Iterable<String> options) =>
          _buildOptions(onSelected, options.toList(growable: false), maxListHeight, openDown),
    );
  }

  Widget _buildField(TextEditingController controller, FocusNode focusNode) {
    final bool noMatch =
        controller.text.length >= mnemonicSuggestionMinPrefixLength && _suggestions.isEmpty;
    return Obx(() {
      return Container(
        key: _anchorKey,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: inputFieldBackgroundColor.value,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: noMatch ? errorColor.value : inputFieldBorderColor.value),
        ),
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          style: TextStyle(color: primaryTextColor.value),
          keyboardType: TextInputType.text,
          textInputAction: widget.textInputAction,
          // Only the application's BIP39 dropdown may suggest words.
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textCapitalization: TextCapitalization.none,
          smartDashesType: SmartDashesType.disabled,
          smartQuotesType: SmartQuotesType.disabled,
          // The restrictions of the existing mnemonic screen.
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.deny(RegExp(r'\s')),
            NoPasteFormatter(),
          ],
          decoration: InputDecoration(
            border: InputBorder.none,
            hintText: widget.hintText,
            hintStyle: TextStyle(color: hintTextColor.value),
            suffixIcon: noMatch
                ? Icon(
                    Icons.error_outline,
                    key: const Key('mnemonic-no-match'),
                    size: 18,
                    color: errorColor.value,
                    semanticLabel: 'No matching recovery word',
                  )
                : null,
            suffixIconConstraints: const BoxConstraints(minWidth: 20, minHeight: 20),
          ),
        ),
      );
    });
  }

  Widget _buildOptions(
    AutocompleteOnSelected<String> onSelected,
    List<String> options,
    double maxListHeight,
    bool openDown,
  ) {
    const double extent = MnemonicWordField.optionExtent;
    final double contentHeight = options.length * extent;
    final double height = math.min(contentHeight, maxListHeight);
    return Padding(
      padding: EdgeInsets.only(top: openDown ? _gap : 0, bottom: openDown ? 0 : _gap),
      child: Material(
        key: const Key('mnemonic-suggestions'),
        color: inputFieldActiveColor.value,
        elevation: 6,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: height,
          child: Scrollbar(
            controller: _optionsScrollController,
            thumbVisibility: contentHeight > height,
            child: ListView.builder(
              controller: _optionsScrollController,
              padding: EdgeInsets.zero,
              itemExtent: extent,
              itemCount: options.length,
              itemBuilder: (BuildContext context, int index) {
                final String word = options[index];
                return InkWell(
                  key: ValueKey<String>('mnemonic-suggestion-$word'),
                  onTap: () => onSelected(word),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        word,
                        style: TextStyle(color: primaryTextColor.value, fontSize: 15),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
