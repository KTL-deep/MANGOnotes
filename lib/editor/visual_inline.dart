import 'package:flutter/services.dart';

/// Converts a completed visual Markdown shortcut, not a document import.
/// Incomplete, escaped, inline-code and IME composing text remains literal.
/// Existing native mark ranges are translated rather than re-importing the
/// paragraph, preserving the editor's storage and sync format.
class VisualInline {
  static const _styles = <String, List<String>>{
    '***': ['bold', 'italic'],
    '___': ['bold', 'italic'],
    '**': ['bold'],
    '__': ['bold'],
    '~~': ['strike'],
    '==': ['hl:orange'],
    '*': ['italic'],
    '_': ['italic'],
    '\x60': ['mono'],
  };

  static bool _escaped(String text, int offset) {
    var count = 0;
    for (var i = offset - 1; i >= 0 && text[i] == '\\'; i--) {
      count++;
    }
    return count.isOdd;
  }

  static int _runStart(String text, int end, String char) {
    var i = end;
    while (i > 0 && text[i - 1] == char) {
      i--;
    }
    return i;
  }

  static int _runEnd(String text, int start, String char) {
    var i = start;
    while (i < text.length && text[i] == char) {
      i++;
    }
    return i;
  }

  static bool _insideUnclosedCode(String text, int lineStart, int end) {
    var open = false;
    for (var i = lineStart; i < end; i++) {
      if (text[i] == '\x60' && !_escaped(text, i)) open = !open;
    }
    return open;
  }

  static bool _space(String char) => char.trim().isEmpty;
  static bool _boundary(String char) =>
      _space(char) || '([{<>"\x27.,;:!?-–—/)]}'.contains(char);

  static ({
    TextEditingValue value,
    List<Map<String, dynamic>> marks,
    Set<String> continuationStyles,
  })?
  tryComplete(TextEditingValue value, List<Map<String, dynamic>> marks, {
    String? Function(String target, bool alias)? noteStyle,
  }) {
    final text = value.text;
    final selection = value.selection;
    if ((value.composing.isValid && !value.composing.isCollapsed) ||
        !selection.isValid ||
        !selection.isCollapsed ||
        selection.end < 3 ||
        selection.end > text.length) {
      return null;
    }
    final caret = selection.end;
    final char = text[caret - 1];
    if (char == ')' || char == ']') {
      final line = text.lastIndexOf('\n', caret - 1) + 1;
      final prefix = text.substring(line, caret);
      final wiki = char == ']';
      final hit = (wiki
          ? RegExp(r'\[\[([^\[\]|#^]+)(?:\|([^\[\]|]+))?\]\]$')
          : RegExp(r'\[([^\[\]]+)\]\((https?://(?:[^\s()<>]|\([^\s()<>]*\))+)\)$',
              caseSensitive: false)).firstMatch(prefix);
      if (hit == null) return null;
      final start = line + hit.start;
      if (_escaped(text, start) ||
          (start > line && (text[start - 1] == '!' || text[start - 1] == '[')) ||
          _insideUnclosedCode(text, line, start) ||
          marks.any((m) => (m['a'] as int) < caret && (m['b'] as int) > start &&
              (m['s'] == 'mono' || (m['s'] as String).startsWith('url:') ||
               (m['s'] as String).startsWith('note:')))) return null;
      final alias = wiki && hit.group(2) != null;
      final label = hit.group(alias ? 2 : 1)!;
      if (label.trim().isEmpty) return null;
      final target = hit.group(wiki ? 1 : 2)!;
      final uri = wiki ? null : Uri.tryParse(target);
      final style = wiki ? noteStyle?.call(target.trim(), alias)
          : (uri != null && uri.host.isNotEmpty ? 'url:$target' : null);
      if (style == null) return null;
      final body = start + (wiki ? 2 : 1) + (alias ? target.length + 1 : 0);
      final end = start + label.length;
      int translate(int i) => i <= start ? i : i <= body ? start
          : i <= body + label.length ? start + i - body
          : i <= caret ? end : end + i - caret;
      final adjusted = <Map<String,dynamic>>[];
      final continuation = <String>{};
      for (final m in marks) {
        final a = m['a'] as int, b = m['b'] as int;
        if (a < caret && b >= caret) continuation.add(m['s'] as String);
        if (translate(a) < translate(b)) {
          adjusted.add({...m, 'a': translate(a), 'b': translate(b)});
        }
      }
      adjusted.add({'a':start, 'b':end, 's':style});
      return (value: TextEditingValue(text:text.replaceRange(start,caret,label),
          selection:TextSelection.collapsed(offset:end)),
          marks:adjusted, continuationStyles:continuation);
    }
    if (!'*_~=\x60'.contains(char)) return null;
    if (caret < text.length && text[caret] == char) return null;
    final close = _runStart(text, caret, char);
    final token = text.substring(close, caret);
    final styles = _styles[token];
    if (styles == null || close <= 0 || _escaped(text, close)) return null;
    if (_space(text[close - 1])) return null;
    if (char == '_' && caret < text.length && !_boundary(text[caret])) {
      return null;
    }

    final lineStart = text.lastIndexOf('\n', close - 1) + 1;
    if (char != '\x60' && _insideUnclosedCode(text, lineStart, close)) {
      return null;
    }

    // Work backwards from the newly completed closing run. Match the entire
    // opening run, so a partially typed ** or *** is never eaten as italic.
    int? open;
    for (var end = close - 1; end > lineStart;) {
      final match = text.lastIndexOf(char, end - 1);
      if (match < lineStart) break;
      final start = _runStart(text, match + 1, char);
      final next = _runEnd(text, start, char);
      end = start;
      if (next - start != token.length ||
          next >= close ||
          _escaped(text, start) ||
          _space(text[next])) {
        continue;
      }
      if (char == '_' && start > lineStart && !_boundary(text[start - 1])) {
        continue;
      }
      open = start;
      break;
    }
    if (open == null) return null;
    final start = open;
    final body = start + token.length;
    final length = token.length;
    if (body >= close) return null;

    // Do not transform inside existing links or previously formatted inline
    // code. Link targets and content are maintained by the native link editor.
    for (final m in marks) {
      final a = m['a'] as int;
      final b = m['b'] as int;
      final s = m['s'] as String;
      if (a < caret &&
          b > start &&
          (s.startsWith('url:') || s.startsWith('note:') || s == 'mono')) {
        return null;
      }
    }

    int translate(int i) {
      if (i <= start) return i;
      if (i <= body) return start;
      if (i <= close) return i - length;
      if (i <= caret) return close - length;
      return i - length * 2;
    }

    final convertedEnd = close - length;
    final adjusted = <Map<String, dynamic>>[];
    final continuation = <String>{};
    for (final m in marks) {
      final ma = m['a'] as int;
      final mb = m['b'] as int;
      final style = m['s'] as String;
      if (ma < caret && mb >= caret) continuation.add(style);
      final a = translate(ma);
      final b = translate(mb);
      if (a >= b) continue;
      // The native editor allows one highlight color per span.
      if (styles.contains('hl:orange') &&
          (style == 'highlight' || style.startsWith('hl:')) &&
          a < convertedEnd &&
          b > start) {
        if (a < start) adjusted.add({...m, 'a': a, 'b': start});
        if (b > convertedEnd) {
          adjusted.add({...m, 'a': convertedEnd, 'b': b});
        }
      } else {
        adjusted.add({...m, 'a': a, 'b': b});
      }
    }
    for (final style in styles) {
      adjusted.add({'a': start, 'b': convertedEnd, 's': style});
    }
    return (
      value: TextEditingValue(
        text:
            text.substring(0, start) +
            text.substring(body, close) +
            text.substring(caret),
        selection: TextSelection.collapsed(offset: convertedEnd),
      ),
      marks: adjusted,
      continuationStyles: continuation,
    );
  }
}
