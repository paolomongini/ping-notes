import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Stands between the text field and the controller of the block being
/// written ([inner]), for the keyboards on screen.
///
/// Those send no keys, only what the text becomes; and with the caret at the
/// start, a Backspace changes nothing and is never heard of: the line could
/// not join the one above. So the field begins with an invisible character,
/// which [inner] does not have: when that one is deleted,
/// [onDeleteBefore] is called.
class TouchKeyboardController extends TextEditingController {
  new(this.inner, {required this.onDeleteBefore}) {
    super.value = _wrap(inner.value);
    inner.addListener(_onInnerChanged);
  }

  final TextEditingController inner;

  /// A Backspace at the start of the block.
  final VoidCallback onDeleteBefore;

  /// Whether this platform writes with a keyboard on screen.
  static bool get isNeeded =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  /// A zero-width space: the keyboard's corrections see a new word after it.
  static const lead = '\u200b';

  /// What is drawn for it: as invisible, but a long word never goes to a new
  /// line because of it.
  static const shownLead = '\u2060';

  static TextEditingValue _wrap(TextEditingValue value) => TextEditingValue(
    text: '$lead${value.text}',
    selection: value.selection.isValid
        ? value.selection.copyWith(
            baseOffset: value.selection.baseOffset + 1,
            extentOffset: value.selection.extentOffset + 1,
          )
        : value.selection,
    composing: value.composing.isValid
        ? TextRange(
            start: value.composing.start + 1,
            end: value.composing.end + 1,
          )
        : value.composing,
  );

  void _onInnerChanged() => super.value = _wrap(inner.value);

  @override
  set value(TextEditingValue value) {
    final at = value.text.indexOf(lead);
    if (at >= 0) {
      int back(int offset) => offset > at ? offset - 1 : offset;
      final selection = value.selection, composing = value.composing;
      inner.value = TextEditingValue(
        text: value.text.replaceRange(at, at + 1, ''),
        selection: selection.isValid
            ? selection.copyWith(
                baseOffset: back(selection.baseOffset),
                extentOffset: back(selection.extentOffset),
              )
            : selection,
        composing: composing.isValid
            ? TextRange(start: back(composing.start), end: back(composing.end))
            : composing,
      );
    } else if (value.text == inner.text &&
        inner.selection.isCollapsed &&
        inner.selection.extentOffset == 0) {
      onDeleteBefore();
    } else {
      // Deleted with more, e.g. everything selected and replaced.
      inner.value = value;
    }
    super.value = _wrap(inner.value);
    // The keyboard must hear what the field holds now, even if for the field
    // nothing changed.
    if (super.value != value) notifyListeners();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final span = inner.buildTextSpan(
      context: context,
      style: style,
      withComposing: withComposing,
    );
    return TextSpan(
      style: span.style ?? style,
      children: [
        const TextSpan(text: shownLead),
        span,
      ],
    );
  }

  @override
  void dispose() {
    inner.removeListener(_onInnerChanged);
    super.dispose();
  }
}
