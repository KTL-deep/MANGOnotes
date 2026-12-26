import 'package:flutter/services.dart';

/// Capitalize only the first cased character in an explicitly edited title.
/// Preserve punctuation, whitespace, the remaining text and IME composition.
class TitleCapitalizationFormatter extends TextInputFormatter {
  const TitleCapitalizationFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.composing.isValid && !newValue.composing.isCollapsed) {
      return newValue;
    }
    if (oldValue.text == newValue.text &&
        (!oldValue.composing.isValid || oldValue.composing.isCollapsed)) {
      return newValue;
    }
    var start = 0;
    for (final rune in newValue.text.runes) {
      final symbol = String.fromCharCode(rune);
      final upper = symbol.toUpperCase();
      if (upper != symbol.toLowerCase()) {
        if (upper == symbol) return newValue;
        final end = start + symbol.length;
        final delta = upper.length - symbol.length;
        int shifted(int offset) => offset <= start
            ? offset
            : offset >= end
            ? offset + delta
            : start + upper.length;
        final selection = newValue.selection;
        return newValue.copyWith(
          text: newValue.text.replaceRange(start, end, upper),
          selection: selection.isValid
              ? TextSelection(
                  baseOffset: shifted(selection.baseOffset),
                  extentOffset: shifted(selection.extentOffset),
                  affinity: selection.affinity,
                  isDirectional: selection.isDirectional,
                )
              : selection,
          composing: TextRange.empty,
        );
      }
      start += symbol.length;
    }
    return newValue;
  }
}
