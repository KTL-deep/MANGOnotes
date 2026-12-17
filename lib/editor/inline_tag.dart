import 'package:flutter/services.dart';

import '../data/smart_folder_rules.dart';

/// Recognize a completed, standalone token at the caret, never a document scan.
/// Rich paste and loaded notes bypass this path; the IME must commit first.
class InlineTag {
  static final _prefix = RegExp(r'(?:^|\s)#([\p{L}\p{N}_-]*)$', unicode: true);
  static final _word = RegExp(r'^[\p{L}\p{N}_-]', unicode: true);

  static String? prefix(String beforeCaret) =>
      _prefix.firstMatch(beforeCaret)?.group(1);

  static bool _validCaret(TextEditingValue v) =>
      v.selection.isValid &&
      v.selection.isCollapsed &&
      v.selection.start <= v.text.length;

  static String? delimiter(TextEditingValue old, TextEditingValue next) {
    if (!_validCaret(old) ||
        !_validCaret(next) ||
        next.text.length != old.text.length + 1 ||
        next.selection.start != old.selection.start + 1 ||
        (next.isComposingRangeValid && !next.composing.isCollapsed)) {
      return null;
    }
    final pos = old.selection.start;
    final delim = next.text[pos];
    if (delim != ' ' && delim != '\n') return null;
    if (old.text.replaceRange(pos, pos, delim) != next.text) return null;
    return delim;
  }

  static ({String tag, TextEditingValue value})? consume(
    TextEditingValue old, {
    String? suggestion,
    bool newline = false,
  }) {
    if (!_validCaret(old)) return null;
    final pos = old.selection.start;
    final before = old.text.substring(0, pos);
    final token = prefix(before);
    if (token == null || (token.isEmpty && suggestion == null)) return null;
    final after = old.text.substring(pos);
    if (_word.hasMatch(after)) return null;
    final tag = TagUtils.normalize(suggestion ?? token);
    if (tag.isEmpty) return null;
    var left = before.substring(0, before.length - token.length - 1);
    var right = after;
    // Keep an existing separator for continued typing; never add a second one.
    if (newline) {
      if (left.endsWith(' ')) left = left.substring(0, left.length - 1);
      left += '\n';
    } else if (right.startsWith(' ')) {
      right = right.substring(1);
    }
    return (
      tag: tag,
      value: TextEditingValue(
        text: left + right,
        selection: TextSelection.collapsed(offset: left.length),
      ),
    );
  }
}
