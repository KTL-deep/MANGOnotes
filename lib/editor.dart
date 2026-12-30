import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout, kPrimaryButton, kSecondaryButton, kTouchSlop;
import 'package:flutter/rendering.dart' show RenderEditable, ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter/cupertino.dart' show CupertinoTextSelectionControls;
import 'editor/note_find.dart';
import 'data/search_query.dart';
import 'ui/search_highlight.dart';
import 'editor/note_find_bar.dart';
import 'editor/focus_toolbar.dart';
import 'editor/selection_menu.dart';
import 'editor/file_drop_target.dart';
import 'editor/inline_tag.dart';
import 'data/image_cache.dart';
import 'ui/pdf_preview.dart';
import 'ui/expanded_image_viewer.dart';
import 'ui/voice_note.dart';
import 'ui/optional_transcription.dart';
import 'data/shortcut_config.dart';
import 'data/smart_folder_rules.dart';
import 'drawing.dart';
import 'io/markdown_importer.dart';
import 'editor/emoji_picker.dart';
import 'editor/link_utils.dart';
import 'editor/link_title_lookup.dart';
import 'editor/list_table_utils.dart';
import 'editor/visual_inline.dart';
import 'editor/rich_text_utils.dart';
import 'editor/spell_dialog.dart';
import 'editor/table_block.dart';
import 'editor/table_clipboard.dart';
import 'editor/title_capitalization.dart';
import 'library.dart';
import 'models.dart';
import 'platform.dart';
import 'ui/icons.dart';
import 'ui/link_dialog.dart';
import 'ui/motion.dart';
import 'ui/tag_color_picker.dart';
import 'ui/tag_pill.dart';
import 'ui/theme.dart';

const double _compactHeadingHeight = 1.14;

/// A native editable text field with persisted formatting ranges,
/// multi-color highlights, fonts/sizes/colors, rich paste, and spellcheck underlines.
class MarkController extends SearchHighlightController {
  List<Map<String, dynamic>> marks;
  String previous;
  final pendingStyles = <String>{};
  bool typingOverride = false;
  TextSelection _previousSelection = const TextSelection.collapsed(offset: -1);
  TextSelection lastValidSelection = const TextSelection.collapsed(offset: 0);
  bool _preservingPending = false;
  List<({int start, int end})> misspelled = const [];
  String? _spellingSnapshot;
  Map<(int, int), List<String>> _spellingSuggestions = const {};

  /// Keep exact spans and suggestions from the same native spelling result.
  void setSpellingIssues(String snapshot, List<Map<String, dynamic>> issues) {
    if (text != snapshot) return;
    final cursor = selection.isValid && selection.isCollapsed
        ? selection.baseOffset : -1;
    final spans = <({int start, int end})>[];
    final suggestions = <(int, int), List<String>>{};
    for (final issue in issues) {
      final start = issue['start'];
      final length = issue['length'];
      if (start is! int || length is! int || start < 0 ||
          length <= 0 || start + length > snapshot.length) continue;
      final end = start + length;
      if (cursor >= start && cursor <= end) continue;
      spans.add((start: start, end: end));
      final raw = issue['suggestions'];
      suggestions[(start, end)] = raw is List
          ? raw.whereType<String>().where((s) => s.trim().isNotEmpty &&
              s != snapshot.substring(start, end) && !s.contains(RegExp(r'[\r\n]')))
              .toSet().take(6).toList()
          : const [];
    }
    _spellingSnapshot = snapshot;
    misspelled = spans;
    _spellingSuggestions = suggestions;
  }

  /// Replace exactly the checked occurrence, never an equal word elsewhere.
  /// Prepare the full mark map before notifying listeners so undo sees one edit.
  bool replaceSpelling(int start, int end, String snapshot, String replacement) {
    if (text != snapshot || _spellingSnapshot != snapshot ||
        !_spellingSuggestions.containsKey((start, end)) ||
        !_spellingSuggestions[(start, end)]!.contains(replacement)) return false;
    final delta = replacement.length - (end - start);
    int mapOffset(int offset) {
      if (offset <= start) return offset;
      if (offset >= end) return offset + delta;
      return start + ((offset - start) * replacement.length / (end - start)).round();
    }
    marks = [
      for (final mark in marks)
        {...mark, 'a': mapOffset(mark['a'] as int), 'b': mapOffset(mark['b'] as int)},
    ]..removeWhere((m) => (m['a'] as int) >= (m['b'] as int));
    _mergeAdjacentMarks();
    final next = text.replaceRange(start, end, replacement);
    previous = next;
    misspelled = const [];
    _spellingSnapshot = null;
    _spellingSuggestions = const {};
    pendingStyles.clear();
    typingOverride = false;
    value = TextEditingValue(text: next,
        selection: TextSelection.collapsed(offset: start + replacement.length));
    return true;
  }

  bool _suppressTransform = false;
  List<({int start, int end})> findHighlights = const [];
  // Render-only status: never saved in a mark or synced to another device.
  bool Function(String id)? isUnavailableLinkTarget;
  // A document selection is independent of the platform selection owned by a
  // single focused EditableText. It must paint in unfocused paragraphs, too.
  ({TextRange range, Color color})? _documentHighlight;

  MarkController(String text, List<dynamic> ranges)
    : marks = ranges.map((m) => Map<String, dynamic>.from(m)).toList(),
      previous = text,
      super(text: text) {
    lastValidSelection = TextSelection.collapsed(offset: text.length);
    addListener(_adjust);
  }

  static bool _isParagraphStyle(String s) =>
      const ['title', 'heading', 'subheading', 'body'].contains(s);

  static bool _isHighlight(String s) => s == 'highlight' || s.startsWith('hl:');
  static bool _isTextColor(String s) => s.startsWith('color:');
  static bool _isFont(String s) => s.startsWith('font:');
  static bool _isSize(String s) => s.startsWith('size:');

  /// Restores selection without clearing active pending typing styles.
  void restoreSelectionPreservingPending(TextSelection sel) {
    final maxLen = text.length;
    final clamped = TextSelection(
      baseOffset: sel.baseOffset.clamp(0, maxLen),
      extentOffset: sel.extentOffset.clamp(0, maxLen),
    );
    _preservingPending = true;
    try {
      selection = clamped;
      _previousSelection = clamped;
      lastValidSelection = clamped;
    } finally {
      _preservingPending = false;
    }
  }

  /// Active styles at current selection/caret (used by the formatting panel).
  Set<String> activeStyles() {
    if (typingOverride) return Set<String>.from(pendingStyles);
    final s = selection.isValid ? selection : lastValidSelection;
    if (!s.isValid) return const {};
    if (!s.isCollapsed) {
      return marks
          .where(
            (m) =>
                (m['a'] as int) <= s.start &&
                (m['b'] as int) >= s.end &&
                (m['a'] as int) < (m['b'] as int),
          )
          .map((m) => m['s'] as String)
          .toSet();
    }
    final pos = s.start;
    if (text.isEmpty) return Set<String>.from(pendingStyles);
    return marks
        .where((m) {
          final ma = m['a'] as int, mb = m['b'] as int;
          if (ma >= mb) return false;
          // At caret > 0, inherit styles of the character immediately before caret.
          if (pos > 0) return ma < pos && mb >= pos;
          return ma == 0 && mb > 0;
        })
        .map((m) => m['s'] as String)
        .toSet();
  }

  void _adjust() {
    if (selection.isValid) {
      lastValidSelection = selection;
    }
    if (text == previous) {
      if (!_preservingPending &&
          text.isNotEmpty &&
          _previousSelection.isValid &&
          selection.isValid &&
          selection != _previousSelection) {
        typingOverride = false;
        pendingStyles.clear();
      }
      if (selection.isValid) _previousSelection = selection;
      return;
    }
    misspelled = const [];
    _spellingSnapshot = null;
    _spellingSuggestions = const {};
    int start = 0;
    while (start < text.length &&
        start < previous.length &&
        text[start] == previous[start]) {
      start++;
    }
    int end = previous.length, tail = text.length;
    while (end > start && tail > start && previous[end - 1] == text[tail - 1]) {
      end--;
      tail--;
    }
    final delta = text.length - previous.length;
    for (final m in marks) {
      int a = m['a'], b = m['b'];
      final isLink = LinkUtils.isLinkStyle(m['s'] as String? ?? '');
      if (start == end && a <= start && (isLink ? b > start : b >= start) && a < b) {
        b += delta;
      } else if (a >= end) {
        a += delta;
        b += delta;
      } else if (b > start) {
        b = (b + delta).clamp(start, text.length);
        if (a > start) a = start;
      }
      m['a'] = a.clamp(0, text.length);
      m['b'] = b.clamp(0, text.length);
    }
    marks.removeWhere((m) => m['a'] >= m['b']);
    if (tail > start) {
      if (typingOverride) {
        final split = <Map<String, dynamic>>[];
        for (final m
            in marks
                .where((m) => (m['a'] as int) < tail && (m['b'] as int) > start)
                .toList()) {
          marks.remove(m);
          if ((m['a'] as int) < start) split.add({...m, 'b': start});
          if ((m['b'] as int) > tail) split.add({...m, 'a': tail});
        }
        marks.addAll(split);
      }
      for (final style in pendingStyles) {
        marks.add({'a': start, 'b': tail, 's': style});
      }
      _mergeAdjacentMarks();
    }
    previous = text;
    if (selection.isValid) _previousSelection = selection;
  }

  void _mergeAdjacentMarks() {
    if (marks.length < 2) return;
    final byStyle = <String, List<Map<String, dynamic>>>{};
    for (final m in marks) {
      byStyle.putIfAbsent(m['s'] as String, () => []).add(m);
    }
    final merged = <Map<String, dynamic>>[];
    for (final entry in byStyle.entries) {
      final list = entry.value
        ..sort((x, y) => (x['a'] as int).compareTo(y['a'] as int));
      Map<String, dynamic>? cur;
      for (final m in list) {
        if (cur == null) {
          cur = Map<String, dynamic>.from(m);
        } else if ((m['a'] as int) <= (cur['b'] as int)) {
          if ((m['b'] as int) > (cur['b'] as int)) cur['b'] = m['b'];
        } else {
          merged.add(cur);
          cur = Map<String, dynamic>.from(m);
        }
      }
      if (cur != null) merged.add(cur);
    }
    marks = merged;
  }

  /// Applies typographic replacements & auto-correct at caret after normal typing.
  bool maybeTransform({
    required bool typography,
    required bool autoCorrect,
    required bool ru,
  }) {
    if (_suppressTransform || (!typography && !autoCorrect)) return false;
    if (!selection.isValid || !selection.isCollapsed) return false;
    final res = TextTransforms.apply(
      text,
      selection.baseOffset,
      typography: typography,
      autoCorrect: autoCorrect,
      ru: ru,
    );
    if (res == null || res.text == text) return false;
    _suppressTransform = true;
    try {
      value = TextEditingValue(
        text: res.text,
        selection: TextSelection.collapsed(offset: res.caret),
      );
    } finally {
      _suppressTransform = false;
    }
    return true;
  }

  void _togglePending(String style) {
    typingOverride = true;
    if (_isParagraphStyle(style)) {
      final hadSame = pendingStyles.contains(style);
      pendingStyles.removeWhere(_isParagraphStyle);
      if (style != 'body' && !hadSame) pendingStyles.add(style);
    } else if (_isHighlight(style)) {
      final hadSame = pendingStyles.contains(style);
      pendingStyles.removeWhere(_isHighlight);
      if (!hadSame) pendingStyles.add(style);
    } else if (_isTextColor(style)) {
      final hadSame = pendingStyles.contains(style);
      pendingStyles.removeWhere(_isTextColor);
      if (style != 'color:default' && !hadSame) pendingStyles.add(style);
    } else if (_isFont(style)) {
      final hadSame = pendingStyles.contains(style);
      pendingStyles.removeWhere(_isFont);
      if (style != 'font:default' && !hadSame) pendingStyles.add(style);
    } else if (_isSize(style)) {
      final hadSame = pendingStyles.contains(style);
      pendingStyles.removeWhere(_isSize);
      if (style != 'size:default' && !hadSame) pendingStyles.add(style);
    } else {
      if (!pendingStyles.add(style)) pendingStyles.remove(style);
    }
  }

  void format(String style) {
    final effSel = selection.isValid ? selection : lastValidSelection;
    int a = effSel.start, b = effSel.end;
    if (a < 0) return;

    // Caret-only inline formatting: toggles active style ON/OFF for upcoming typing.
    if (a == b && !_isParagraphStyle(style)) {
      if (!typingOverride) {
        pendingStyles
          ..clear()
          ..addAll(activeStyles());
      }
      _togglePending(style);
      notifyListeners();
      return;
    }

    // Paragraph style with collapsed caret: applies to current line (or toggles pending if line is empty).
    if (a == b) {
      a = text.lastIndexOf('\n', a > 0 ? a - 1 : 0) + 1;
      final end = text.indexOf('\n', b);
      b = end < 0 ? text.length : end;
    }
    if (a == b) {
      if (!typingOverride) {
        pendingStyles
          ..clear()
          ..addAll(activeStyles());
      }
      _togglePending(style);
      notifyListeners();
      return;
    }

    // Selected range (or non-empty paragraph for paragraph styles): toggle ON / OFF cleanly.
    if (_isParagraphStyle(style)) {
      final hadSame =
          style != 'body' &&
          marks.any(
            (m) =>
                m['s'] == style &&
                (m['a'] as int) <= a &&
                (m['b'] as int) >= b,
          );
      _removeGroupInRange(a, b, _isParagraphStyle);
      if (style != 'body' && !hadSame) {
        marks.add({'a': a, 'b': b, 's': style});
      }
      _mergeAdjacentMarks();
      notifyListeners();
      return;
    } else if (_isHighlight(style)) {
      final hadSame = marks.any(
        (m) => m['s'] == style && (m['a'] as int) <= a && (m['b'] as int) >= b,
      );
      _removeGroupInRange(a, b, _isHighlight);
      if (!hadSame) marks.add({'a': a, 'b': b, 's': style});
      _mergeAdjacentMarks();
      notifyListeners();
      return;
    } else if (_isTextColor(style)) {
      final hadSame = marks.any(
        (m) => m['s'] == style && (m['a'] as int) <= a && (m['b'] as int) >= b,
      );
      _removeGroupInRange(a, b, _isTextColor);
      if (style != 'color:default' && !hadSame) {
        marks.add({'a': a, 'b': b, 's': style});
      }
      _mergeAdjacentMarks();
      notifyListeners();
      return;
    } else if (_isFont(style)) {
      final hadSame = marks.any(
        (m) => m['s'] == style && (m['a'] as int) <= a && (m['b'] as int) >= b,
      );
      _removeGroupInRange(a, b, _isFont);
      if (style != 'font:default' && !hadSame) {
        marks.add({'a': a, 'b': b, 's': style});
      }
      _mergeAdjacentMarks();
      notifyListeners();
      return;
    } else if (_isSize(style)) {
      final hadSame = marks.any(
        (m) => m['s'] == style && (m['a'] as int) <= a && (m['b'] as int) >= b,
      );
      _removeGroupInRange(a, b, _isSize);
      if (style != 'size:default' && !hadSame) {
        marks.add({'a': a, 'b': b, 's': style});
      }
      _mergeAdjacentMarks();
      notifyListeners();
      return;
    }

    final same = marks
        .where(
          (m) =>
              m['s'] == style && (m['a'] as int) <= a && (m['b'] as int) >= b,
        )
        .toList();
    if (same.isNotEmpty) {
      for (final m in same) {
        final x = m['a'] as int, y = m['b'] as int;
        marks.remove(m);
        if (x < a) marks.add({'a': x, 'b': a, 's': style});
        if (y > b) marks.add({'a': b, 'b': y, 's': style});
      }
    } else {
      marks.add({'a': a, 'b': b, 's': style});
    }
    _mergeAdjacentMarks();
    notifyListeners();
  }

  void _removeGroupInRange(int a, int b, bool Function(String) predicate) {
    final overlapping = marks
        .where((m) => predicate(m['s'] as String) && m['a'] < b && m['b'] > a)
        .toList();
    for (final m in overlapping) {
      final x = m['a'] as int, y = m['b'] as int;
      final s = m['s'] as String;
      marks.remove(m);
      if (x < a) marks.add({'a': x, 'b': a, 's': s});
      if (y > b) marks.add({'a': b, 'b': y, 's': s});
    }
  }

  /// Remove only marker ranges intersecting the explicit selection, never
  /// text, links, fonts or other styles.
  void removeHighlight({TextSelection? range}) {
    final selected=range??selection;
    if(!selected.isValid || selected.isCollapsed)return;
    final a=selected.start.clamp(0,text.length);
    final b=selected.end.clamp(a,text.length);
    _removeGroupInRange(a,b,_isHighlight);
    _mergeAdjacentMarks();
    pendingStyles.removeWhere(_isHighlight);
    notifyListeners();
  }

  /// Clears all inline & paragraph formatting in selection (or current line).
  void clearFormatting() {
    int a = selection.start, b = selection.end;
    if (a < 0) {
      a = 0;
      b = text.length;
    } else if (a == b) {
      a = text.lastIndexOf('\n', a > 0 ? a - 1 : 0) + 1;
      final end = text.indexOf('\n', b);
      b = end < 0 ? text.length : end;
    }
    _removeGroupInRange(a, b, (_) => true);
    pendingStyles.clear();
    typingOverride = false;
    notifyListeners();
  }

  /// Extracts text + relative marks for the current selection (for rich copy / drag).
  ({String text, List<Map<String, dynamic>> marks}) extractSelection() {
    if (!selection.isValid || selection.isCollapsed) {
      return (text: '', marks: const []);
    }
    final a = selection.start, b = selection.end;
    final sub = text.substring(a, b);
    final relMarks = <Map<String, dynamic>>[];
    for (final m in marks) {
      final ma = m['a'] as int, mb = m['b'] as int;
      if (mb <= a || ma >= b) continue;
      final na = (ma - a).clamp(0, sub.length);
      final nb = (mb - a).clamp(0, sub.length);
      if (nb > na) {
        relMarks.add({'a': na, 'b': nb, 's': m['s']});
      }
    }
    return (text: sub, marks: relMarks);
  }

  /// Inserts text with explicit paste mode:
  /// - plain (`insertedMarks.isEmpty && !matchCurrentStyle`): strips overlapping inline styles
  /// - rich (`insertedMarks.isNotEmpty`): preserves incoming marks
  /// - matchCurrentStyle: adopts inline styles active at caret
  void insertTextWithMode(
    String inserted, {
    List<Map<String, dynamic>> insertedMarks = const [],
    bool matchCurrentStyle = false,
  }) {
    final a = selection.isValid ? selection.start : text.length;
    final b = selection.isValid ? selection.end : text.length;
    final activeAtCaret = matchCurrentStyle
        ? marks
            .where(
              (m) =>
                  (m['a'] as int) <= a &&
                  (m['b'] as int) >= a &&
                  !_isParagraphStyle(m['s'] as String),
            )
            .map((m) => m['s'] as String)
            .toSet()
        : <String>{};

    final nextText = text.replaceRange(a, b, inserted);
    final insertEnd = a + inserted.length;
    _suppressTransform = true;
    try {
      value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: insertEnd),
      );
      if (insertedMarks.isNotEmpty) {
        _removeGroupInRange(a, insertEnd, (s) => !_isParagraphStyle(s));
        for (final m in insertedMarks) {
          final ma = (a + (m['a'] as int)).clamp(a, insertEnd);
          final mb = (a + (m['b'] as int)).clamp(a, insertEnd);
          if (mb > ma) marks.add({'a': ma, 'b': mb, 's': m['s']});
        }
      } else if (matchCurrentStyle) {
        for (final s in activeAtCaret) {
          marks.add({'a': a, 'b': insertEnd, 's': s});
        }
      } else {
        // Plain paste: ensure inserted range has no inherited inline marks.
        _removeGroupInRange(a, insertEnd, (s) => !_isParagraphStyle(s));
      }
    } finally {
      _suppressTransform = false;
    }
    notifyListeners();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final searchHits = searchQuery?.ranges(text) ?? const <SearchRange>[];
    final cuts = <int>{0, text.length,
      for (final hit in searchHits) ...[hit.start, hit.end],
    };
    final highlight = _documentHighlight;
    if (highlight != null) {
      cuts
        ..add(highlight.range.start.clamp(0, text.length))
        ..add(highlight.range.end.clamp(0, text.length));
    }
    for (final match in findHighlights) {
      cuts
        ..add(match.start.clamp(0, text.length))
        ..add(match.end.clamp(0, text.length));
    }
    for (final m in marks) {
      cuts.add((m['a'] as int).clamp(0, text.length));
      cuts.add((m['b'] as int).clamp(0, text.length));
    }
    for (final sp in misspelled) {
      cuts.add(sp.start.clamp(0, text.length));
      cuts.add(sp.end.clamp(0, text.length));
    }
    if (withComposing &&
        value.isComposingRangeValid &&
        !value.composing.isCollapsed) {
      cuts.add(value.composing.start);
      cuts.add(value.composing.end);
    }
    final detectedUrls = LinkUtils.findUrls(text);
    for (final u in detectedUrls) {
      cuts.add(u.start.clamp(0, text.length));
      cuts.add(u.end.clamp(0, text.length));
    }
    final colors = Theme.of(context).colorScheme;
    final linkColor = colors.primary;
    final brokenRanges = [
      for (final m in marks)
        if (LinkUtils.parseMark(m, text) case final ParsedLink link)
          if (link.noteId != null &&
              isUnavailableLinkTarget?.call(link.noteId!) == true)
            link,
    ];
    TextStyle decorateBroken(TextStyle original, int offset) {
      if (style?.decoration?.contains(TextDecoration.lineThrough) == true &&
          original.decoration?.contains(TextDecoration.lineThrough) != true) {
        original = original.copyWith(decoration: TextDecoration.combine([
          if (original.decoration != null) original.decoration!,
          TextDecoration.lineThrough,
        ]));
      }
      if (!brokenRanges.any((l) => l.start <= offset && offset < l.end)) {
        return original;
      }
      return original.copyWith(
        color: SearchQuery.containsOffset(searchHits, offset)
            ? original.color : colors.error,
        decoration: TextDecoration.combine([
          if (original.decoration != null) original.decoration!,
          TextDecoration.underline,
          TextDecoration.lineThrough,
        ]),
        decorationColor: colors.error,
      );
    }
    final sorted = cuts.toList()..sort();
    return TextSpan(
      style: style,
      children: [
        for (int i = 0; i < sorted.length - 1; i++)
          TextSpan(
            text: text.substring(sorted[i], sorted[i + 1]),
            style: decorateBroken(_style(sorted[i], style, linkColor, detectedUrls)
                .merge(_overlayStyle(sorted[i], withComposing))
                .merge(
                  highlight != null &&
                          highlight.range.start <= sorted[i] &&
                          sorted[i] < highlight.range.end
                      ? TextStyle(backgroundColor: highlight.color)
                      : SearchQuery.containsOffset(searchHits, sorted[i])
                      ? searchHighlightStyle(context)
                      : findHighlights.any(
                          (m) => m.start <= sorted[i] && sorted[i] < m.end,
                        )
                      ? TextStyle(
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.tertiaryContainer,
                        )
                      : null,
                ), sorted[i]),
          ),
      ],
    );
  }

  TextStyle? _overlayStyle(int pos, bool withComposing) {
    if (withComposing &&
        value.isComposingRangeValid &&
        value.composing.start <= pos &&
        pos < value.composing.end) {
      return const TextStyle(decoration: TextDecoration.underline);
    }
    for (final sp in misspelled) {
      if (sp.start <= pos && pos < sp.end) {
        return const TextStyle(
          decoration: TextDecoration.underline,
          decorationStyle: TextDecorationStyle.wavy,
          decorationColor: Color(0xffef4444),
        );
      }
    }
    return null;
  }

  TextStyle _style(
    int pos,
    TextStyle? base,
    Color linkColor,
    List<({int start, int end, String url})> detectedUrls,
  ) {
    TextStyle s = base ?? const TextStyle();
    final decorations = <TextDecoration>[
      if (base?.decoration != null) base!.decoration!,
    ];
    bool isLink = detectedUrls.any((u) => u.start <= pos && pos < u.end);
    bool bold = false;
    for (final m in marks.where((m) => m['a'] <= pos && pos < m['b'])) {
      final key = m['s'] as String;
      if (LinkUtils.isLinkStyle(key)) {
        isLink = true;
        continue;
      }
      if (key == 'bold') {
        bold = true;
        continue;
      }
      if (key == 'underline') decorations.add(TextDecoration.underline);
      if (key == 'strike') decorations.add(TextDecoration.lineThrough);
      final hlColor = RichTextCatalog.resolveHighlight(key);
      if (hlColor != null) {
        s = s.copyWith(backgroundColor: hlColor);
        continue;
      }
      final txtColor = RichTextCatalog.resolveTextColor(key);
      if (txtColor != null) {
        s = s.copyWith(color: txtColor);
        continue;
      }
      if (key.startsWith('font:')) {
        final fam = key.substring(5);
        if (fam != 'default') s = s.copyWith(fontFamily: fam);
        continue;
      }
      if (key.startsWith('size:')) {
        final sz = double.tryParse(key.substring(5));
        if (sz != null) s = s.copyWith(fontSize: sz);
        continue;
      }
      s = s.merge(switch (key) {
        'italic' => const TextStyle(fontStyle: FontStyle.italic),
        'underline' => const TextStyle(decoration: TextDecoration.underline),
        'strike' => const TextStyle(decoration: TextDecoration.lineThrough),
        'title' => const TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
        'heading' => const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
        'subheading' => const TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
        'mono' => const TextStyle(fontFamily: 'Consolas'),
        _ => const TextStyle(),
      });
    }
    if (bold) s = s.copyWith(fontWeight: FontWeight.w700);
    // Large rich text needs its own compact leading rather than inheriting
    // the paragraph's 1.32/1.38 line-height (with a non-forced strut).
    if ((s.fontSize ?? 17) > 17) {
      s = s.copyWith(height: _compactHeadingHeight);
    }
    if (isLink) {
      s = s.copyWith(color: linkColor);
      if (!decorations.contains(TextDecoration.underline)) {
        decorations.add(TextDecoration.underline);
      }
    }
    return decorations.isEmpty
        ? s
        : s.copyWith(decoration: TextDecoration.combine(decorations));
  }
}

class _TextSnippetDrag {
  final String sourceBlockId;
  final int start;
  final int end;
  final String text;
  final List<Map<String, dynamic>> marks;
  const _TextSnippetDrag({
    required this.sourceBlockId,
    required this.start,
    required this.end,
    required this.text,
    required this.marks,
  });
}

class NoteEditor extends StatefulWidget {
  final Note note;
  final Library lib;
  final VoidCallback changed;
  final void Function(String noteId, {String? sectionBlockId})? onNavigateToNote;

  /// The currently visible section in document order, or null before it.
  /// Only called after layout, and never with a protected note's headings.
  final ValueChanged<String?>? onActiveSectionChanged;
  final bool Function()? canReceiveFileDrop;
  final String? highlightSectionBlockId;

  /// The desktop inspector may host tag controls outside the document.
  final bool showInlineTags;
  final String globalSearchQuery;
  final Future<String?> Function(String)? linkTitleLookup;
  final VoiceAudioBackend? voiceAudioBackend;
  /// Smaller pointer-oriented formatter for the floating Quick Note window.
  final bool compactToolbar;
  const NoteEditor({
    super.key,
    required this.note,
    required this.lib,
    required this.changed,
    this.onNavigateToNote,
    this.onActiveSectionChanged,
    this.canReceiveFileDrop,
    this.highlightSectionBlockId,
    this.showInlineTags = true,
    this.globalSearchQuery = '',
    this.linkTitleLookup,
    this.voiceAudioBackend,
    this.compactToolbar = false,
  });
  @override
  State<NoteEditor> createState() => NoteEditorState();
}

typedef _ListPoint = ({String id, int offset});

class NoteEditorState extends State<NoteEditor> {
  late final VoiceAudioBackend _voiceAudio = widget.voiceAudioBackend ?? NativeVoiceAudio();
  bool _voiceDialogOpen = false;
  SearchQuery? get _globalSearch => !note.locked && !note.purged && note.deleted == null &&
      widget.globalSearchQuery.trim().isNotEmpty ? SearchQuery(widget.globalSearchQuery) : null;
  bool _findOpen = false;
  String _findQuery = '';
  int _findIndex = 0;

  bool get _canFind => note.deleted == null && !note.purged &&
      (!note.locked || lib.unlocked.contains(note.id));
  List<NoteFindHit> get _findHits => _findOpen && _canFind
      ? findInNote(note.title, note.blocks, _findQuery)
      : const [];
  Map<int, List<NoteFindHit>> _renderFindHits = {};
  final _findTableKeys = <String, GlobalKey<TableBlockWidgetState>>{};

  void _toggleFind() {
    if (!_canFind) return;
    setState(() {
      _findOpen = !_findOpen;
      _findQuery = '';
      _findIndex = 0;
    });
  }

  /// Escape from concentration first dismisses editor-local ephemeral state.
  /// Physical selection focus handlers usually do this themselves; this also
  /// works after native focus leaves that child, without changing the note.
  bool dismissFocusModeOverlay() {
    if (_pickedListItems != null) {
      _cancelItemSelection();
      return true;
    }
    if (_rangeAnchor != null || _rangePick != null) {
      _clearBlockRange();
      return true;
    }
    if (_findOpen && _canFind) {
      _toggleFind();
      return true;
    }
    if (_tagSuggestions.isNotEmpty || _linkSuggestions.isNotEmpty ||
        _tagInputSuggestions.isNotEmpty) {
      setState(() {
        _tagSuggestions = const [];
        _linkSuggestions = const [];
        _tagInputSuggestions = const [];
      });
      return true;
    }
    return false;
  }
  void _showFindHit() {
    final hits = _findHits;
    if (hits.isEmpty) return;
    final hit = hits[_findIndex.clamp(0, hits.length - 1)];
    final query = _findQuery;
    final id = note.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_findOpen || !_canFind ||
          query != _findQuery || id != note.id) return;
      final latest = _findHits;
      if (latest.isEmpty || latest[_findIndex.clamp(0, latest.length - 1)] != hit) return;
      final blockId = hit.block < 0 || hit.block >= note.blocks.length
          ? null : note.blocks[hit.block]['id'] as String?;
      final context = hit.block < 0 ? _titleKey.currentContext
          : hit.row == null ? _blockKeys[blockId]?.currentContext
          : _findTableKeys[blockId]?.currentContext;
      if (context == null) return;
      Scrollable.ensureVisible(context, alignment: .25,
          duration: const Duration(milliseconds: 150));
      if (hit.row == null) {
        final ctrl = hit.block < 0 ? title : controllers[blockId];
        if (ctrl != null && hit.end <= ctrl.text.length) {
          ctrl.selection = TextSelection(baseOffset: hit.start, extentOffset: hit.end);
        }
      } else {
        _findTableKeys[blockId]?.currentState?.revealFindCell(hit.row!, hit.col!);
      }
    });
  }

  void _replaceFindHit(String value, bool all) {
    final hits = _findHits;
    if (hits.isEmpty || value.contains(RegExp(r'[\r\n]'))) return;
    final selection = all ? hits : [hits[_findIndex.clamp(0, hits.length - 1)]];
    final before = document();
    final data = jsonDecode(before) as Map<String, dynamic>;
    final blocks = (data['blocks'] as List).cast<Map<String, dynamic>>();
    data['title'] = replaceNoteHits(data['title'] as String, blocks, selection, value);
    final after = jsonEncode(data);
    if (after == before) return;
    if (_history.isEmpty || _history.last != before) _history.add(before);
    restoreSnapshot(after);
    recordChange();
    final remaining = _findHits;
    if (all || remaining.isEmpty) {
      _findIndex = 0;
    } else {
      final replaced = selection.single;
      final next = remaining.indexWhere((m) =>
          m.block > replaced.block ||
          (m.block == replaced.block &&
              ((m.row ?? -1) > (replaced.row ?? -1) ||
                  (m.row == replaced.row &&
                      ((m.col ?? -1) > (replaced.col ?? -1) ||
                          (m.col == replaced.col &&
                              m.start >= replaced.start + value.length))))));
      _findIndex = next < 0 ? 0 : next;
    }
    _showFindHit();
  }

  bool showCreatedDate = false;
  int _restoreVersion = 0;
  final List<String> _history = [];
  final List<String> _future = [];
  Timer? _spellTimer;
  ({String id, Offset position})? _spellMenuPointer;
  ({int pointer, String id, ParsedLink link, String text, Offset position,
      Duration time, bool alreadyInside, bool openModifier})? _namedLinkPress;
  bool _namedLinkOpening=false;
  Timer? _namedLinkHoldTimer;
  bool _namedLinkHeld=false;
  String? _armedLegacyLink;
  ({String id, String text, ParsedLink link})? _lastInlineCaret;

  bool _sameLink(ParsedLink a,ParsedLink b) =>
      a.start==b.start && a.end==b.end && a.displayText==b.displayText &&
      a.url==b.url && a.noteId==b.noteId && a.sectionBlockId==b.sectionBlockId &&
      a.rawMarkStyle==b.rawMarkStyle;

  ParsedLink? _namedLinkAt(Map<String,dynamic> block,Offset global) {
    final render=_renderEditableFor(block['id'] as String);
    if(render==null) return null;
    final local=render.globalToLocal(global);
    for(final link in LinkUtils.extractBlockLinks(block)) {
      if(render.getBoxesForSelection(TextSelection(baseOffset:link.start,extentOffset:link.end))
        .any((box)=>box.toRect().contains(local))) return link;
    }
    return null;
  }

  void _cancelNamedLinkTap() {
    _namedLinkHoldTimer?.cancel();
    _namedLinkHoldTimer=null;
    _namedLinkHeld=false;
    _namedLinkPress=null;
  }

  void _namedLinkDown(Map<String,dynamic> block,MarkController c,PointerDownEvent event) {
    final platform=Theme.of(context).platform;
    _cancelNamedLinkTap();
    if(!_canFind || note.locked || _rangeAnchor!=null || _rangePick!=null ||
        _pickedListItems!=null || event.buttons!=kPrimaryButton ||
        !(platform==TargetPlatform.windows || platform==TargetPlatform.android)) return;
    final hit=_namedLinkAt(block,event.position);
    final id=block['id'] as String;
    if(hit==null) {
      _lastInlineCaret=null;
      return;
    }
    // Inspect the caret before EditableText handles this tap. A caret in a
    // different field, selected text, or a different link cannot open this one.
    final offset=c.selection.extentOffset;
    final last=_lastInlineCaret;
    final sameTrailingCaret=offset==hit.end && last!=null &&
        last.id==id && last.text==c.text && _sameLink(last.link,hit);
    final alreadyInside=focuses[id]?.hasFocus==true && c.selection.isValid &&
        c.selection.isCollapsed && offset>=hit.start &&
        (offset<hit.end || sameTrailingCaret);
    _namedLinkPress=(pointer:event.pointer,id:id,link:hit,text:c.text,
        position:event.position,time:event.timeStamp,alreadyInside:alreadyInside,
        openModifier:HardwareKeyboard.instance.isControlPressed);
    if(platform==TargetPlatform.android) {
      _namedLinkHoldTimer=Timer(kLongPressTimeout,()=>_namedLinkHeld=true);
    }
  }

  void _namedLinkMove(PointerMoveEvent event) {
    final press=_namedLinkPress;
    if(press?.pointer==event.pointer && (press!.position-event.position).distance>kTouchSlop) {
      _cancelNamedLinkTap();
    }
  }

  void _namedLinkUp(Map<String,dynamic> block,MarkController c,PointerUpEvent event) {
    final press=_namedLinkPress;
    if(press==null || press.pointer!=event.pointer) return;
    final held=_namedLinkHeld;
    _cancelNamedLinkTap();
    final hit=_namedLinkAt(block,event.position);
    if(hit==null || !_sameLink(hit,press.link) || press.text!=c.text ||
        (press.position-event.position).distance>kTouchSlop ||
        _rangeAnchor!=null || _rangePick!=null || _pickedListItems!=null) return;
    final platform=Theme.of(context).platform;
    final longPress=held || event.timeStamp-press.time>=kLongPressTimeout;
    final edit=platform==TargetPlatform.android && longPress;
    final open=!longPress && (platform==TargetPlatform.windows
        ? press.openModifier : press.alreadyInside);
    if(!edit && !open) {
      if(platform==TargetPlatform.android) {
        _lastInlineCaret=(id:press.id,text:c.text,link:hit);
      }
      return; // Normal click: caret/selection handled by TextField.
    }
    _lastInlineCaret=null;
    _namedLinkOpening=true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if(!mounted || !_canFind || note.locked || !note.blocks.contains(block) ||
          c.text!=press.text || !LinkUtils.extractBlockLinks(block).any((l)=>_sameLink(l,hit))) {
        _namedLinkOpening=false;
        return;
      }
      final field=_renderEditableFor(press.id);
      if(field==null) {
        _namedLinkOpening=false;
        return;
      }
      // Hide the platform long-press toolbar without modifying the document.
      _hideEditorSelectionToolbar();
      final action=open ? _activateLink(block,hit)
          : insertOrEditLink(targetBlock:block,existingLink:hit);
      unawaited(action.whenComplete(()=>_namedLinkOpening=false));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  String? _softBreakBlockId;
  ({String id, String text, int offset})? _typedListEnter;
  ({String blockId, TextEditingValue value, int count})? _pendingQuoteEnter;

  String document() => jsonEncode({
    'title': note.title,
    'tags': note.tags,
    'blocks': note.blocks,
  });

  int _atomicEditDepth=0;

  void recordChange() {
    if(_atomicEditDepth>0)return;
    if (_backlinkHighlight != null) {
      _backlinkHighlight = null;
      _sectionJumpVersion++;
      _jumpingToSection = false;
    }
    final snapshot = document();
    if (_history.isEmpty || _history.last != snapshot) {
      _cancelNamedLinkTap();
      _armedLegacyLink=null;
      _lastInlineCaret=null;
      _cancelItemSelection();
      _history.add(snapshot);
      if (_history.length > 150) _history.removeAt(0);
      _future.clear();
    }
    widget.changed();
    if (mounted) setState(() {});
  }

  void restoreSnapshot(String snapshot) {
    _backlinkHighlight = null;
    _sectionJumpVersion++;
    _jumpingToSection = false;
    _pendingQuoteEnter = null;
    _cancelNamedLinkTap();
    _armedLegacyLink=null;
    _lastInlineCaret=null;
    _cancelItemSelection();
    _clearBlockRange();
    FocusManager.instance.primaryFocus?.unfocus();
    final saved = jsonDecode(snapshot);
    note.title = saved['title'];
    note.tags = saved['tags'];
    note.blocks = (saved['blocks'] as List)
        .map((b) => Map<String, dynamic>.from(b))
        .toList();
    _restoreVersion++;
    for (final c in controllers.values) {
      c.dispose();
    }
    for (final f in focuses.values) {
      f.dispose();
    }
    controllers.clear();
    focuses.clear();
    active = null;
    activeId = null;
    title.text = note.title;
    tags.text = note.tags;
    widget.changed();
    setState(() {});
  }

  // Retain a focus target owned by this editor when restoring a snapshot
  // replaces the per-paragraph controllers and focus nodes. A second keyboard
  // Undo/Redo must still target this note, just like pressing its toolbar.
  final _historyFocus = FocusNode(
    debugLabel: 'note-history',
    skipTraversal: true,
  );

  bool get _historyAllowed {
    if (!_canFind ||
        _hasComposition(title.value) ||
        _hasComposition(tags.value) ||
        _hasComposition(_tagInput.value) ||
        controllers.values.any((c) => _hasComposition(c.value))) {
      return false;
    }
    final focused = FocusManager.instance.primaryFocus?.context;
    final editable = focused?.mounted == true
        ? focused!.findAncestorWidgetOfExactType<EditableText>()
        : null;
    return editable == null || !_hasComposition(editable.controller.value);
  }

  void undo() {
    if (_history.length < 2 || !_historyAllowed) return;
    _future.add(_history.removeLast());
    restoreSnapshot(_history.last);
    _historyFocus.requestFocus();
  }

  void redo() {
    if (_future.isEmpty || !_historyAllowed) return;
    _history.add(_future.removeLast());
    restoreSnapshot(_history.last);
    _historyFocus.requestFocus();
  }

  KeyEventResult _handleHistoryKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (!keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.logicalKeysPressed.contains(LogicalKeyboardKey.altGraph)) {
      return KeyEventResult.ignored;
    }
    final z = event.physicalKey == PhysicalKeyboardKey.keyZ;
    final y = event.physicalKey == PhysicalKeyboardKey.keyY;
    final undoKey = z && !keys.isAltPressed && !keys.isShiftPressed;
    final redoKey = (z && (keys.isAltPressed != keys.isShiftPressed)) ||
        (y && !keys.isAltPressed && !keys.isShiftPressed);
    if (!undoKey && !redoKey) return KeyEventResult.ignored;
    // One transaction per actual key press, never the field's own history too.
    // In particular a held key or an active IME must not erase a composition.
    if (event is KeyDownEvent) {
      if (undoKey) {
        undo();
      } else {
        redo();
      }
    }
    return KeyEventResult.handled;
  }

  late SearchHighlightController title;
  late TextEditingController tags;
  final TextEditingController _tagInput = TextEditingController();
  late final FocusNode titleFocus;
  final GlobalKey _titleKey = GlobalKey();
  double _preferredCaretX = -1;
  List<String> _tagSuggestions = const [];
  List<String> _tagInputSuggestions = const [];
  List<LinkTarget> _linkSuggestions = const [];
  String? _hoveredHeadingId;
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _documentViewportKey = GlobalKey();
  List<String> _outlineHeadings = const [];
  String? _reportedOutlineNote;
  String? _reportedOutlineSection;
  String? _outlineJumpId;
  int _sectionJumpVersion = 0;
  bool _jumpingToSection = false;
  BacklinkLocation? _backlinkHighlight;
  bool _outlineUpdateQueued = false;

  bool get _outlineAvailable =>
      !note.locked && !note.purged && note.deleted == null;
  double _lastBottomInset = 0;
  final Map<String, GlobalKey> _blockKeys = {};
  // Explicit whole-item mode supports non-contiguous rows without using
  // EditableText's per-paragraph selection (or toggling task completion).
  Set<String>? _pickedListItems;
  String? _pickedRangeStart;
  final _itemSelectionFocus = FocusNode(debugLabel: 'list-item-selection');
  bool get _canPickListItems => _canFind && !note.locked;

  bool _isListItem(Map<String, dynamic> block) =>
      block['type'] == 'check' || (block['type'] == 'text' && block['list'] != null);

  void _startItemSelection(Map<String, dynamic> block) {
    if (!_canPickListItems || !_isListItem(block) ||
        !_editableVisibleBlocks().contains(block)) return;
    if (controllers.values.any((c) => (c.value.isComposingRangeValid && !c.value.composing.isCollapsed))) return;
    _clearBlockRange();
    _pickedRangeStart = block['id'] as String;
    setState(() => _pickedListItems = {_pickedRangeStart!});
    _itemSelectionFocus.requestFocus();
  }

  void _togglePickedItem(Map<String, dynamic> block) {
    if (!_canPickListItems || _pickedListItems == null || !_isListItem(block) ||
        !_editableVisibleBlocks().contains(block)) return;
    setState(() {
      final id = block['id'] as String;
      if (!_pickedListItems!.add(id)) _pickedListItems!.remove(id);
      _pickedRangeStart = id;
    });
    _itemSelectionFocus.requestFocus();
  }

  void _extendPickedRange(Map<String, dynamic> end) {
    if (!_canPickListItems || _pickedListItems == null) return;
    final rows = note.blocks;
    final start = rows.indexWhere((b) => b['id'] == _pickedRangeStart);
    final stop = rows.indexOf(end);
    if (start < 0 || stop < 0) return;
    final span = rows.sublist(start < stop ? start : stop, (start > stop ? start : stop) + 1);
    final visible = _editableVisibleBlocks().toSet();
    if (span.any((b) => !_isListItem(b) || !visible.contains(b))) return;
    setState(() => _pickedListItems!.addAll(span.map((b) => b['id'] as String)));
    _itemSelectionFocus.requestFocus();
  }

  void _cancelItemSelection() {
    if (_pickedListItems == null) return;
    setState(() => _pickedListItems = null);
    _itemSelectionFocus.unfocus();
  }

  void _deletePickedItems() {
    if (!_canPickListItems || _pickedListItems == null) return;
    final blocks = _editableVisibleBlocks();
    final selected = _pickedListItems!;
    final slices = {
      for (final b in blocks)
        if (_isListItem(b) && selected.contains(b['id']))
          b['id'] as String: (start: 0, end: controller(b).text.length, wholeItem: true),
    };
    if (slices.isEmpty || slices.length != selected.length) {
      _cancelItemSelection();
      return;
    }
    _deleteSlices(blocks, slices);
  }

  ({String id, int offset})? _rangeAnchor;
  ({String id, int offset})? _rangeExtent;
  bool _includeEmptyRangeEnd = false;
  double? _verticalSelectionX;
  TextAffinity _verticalSelectionAffinity = TextAffinity.downstream;
  Map<String, ({int start, int end, bool wholeItem})> _rangeSlices = const {};
  ({String id, TextSelection selection})? _rangePick;
  ({String id, int offset})? _dragAnchor;
  Duration? _touchDownAt;
  int? _dragPointer;
  final controllers = <String, MarkController>{};
  final focuses = <String, FocusNode>{};
  MarkController? active;
  String? activeId;
  Note get note => widget.note;
  Library get lib => widget.lib;

  void focusTitle() => titleFocus.requestFocus();

  void focusFirstBlock({
    bool atStart = false,
    bool insertBeforeSpecial = false,
  }) {
    final top = note.blocks.firstOrNull;
    final topIsSpecial =
        top != null &&
        (top['type'] != 'text' ||
            top['list'] != null ||
            top['quote'] == true);
    Map<String, dynamic>? first;
    if (insertBeforeSpecial && topIsSpecial) {
      first = <String, dynamic>{
        'id': uid(),
        'type': 'text',
        'text': '',
        'marks': <dynamic>[],
      };
      setState(() => note.blocks.insert(0, first!));
      recordChange();
    } else {
      first = note.blocks
          .where((b) => b['type'] == 'text' || b['type'] == 'check')
          .firstOrNull;
      if (first == null) {
        first = <String, dynamic>{
          'id': uid(),
          'type': 'text',
          'text': '',
          'marks': <dynamic>[],
        };
        setState(() => note.blocks.insert(0, first!));
        recordChange();
      }
    }
    final target = first;
    final id = target['id'] as String;
    final c = controller(target);
    if (atStart) {
      c.selection = const TextSelection.collapsed(offset: 0);
    }
    active = c;
    activeId = id;
    focus(id).requestFocus();
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_documentScrolled);
    titleFocus = FocusNode(
      debugLabel: 'note-title',
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final shift = HardwareKeyboard.instance.isShiftPressed;
        final ctrl = HardwareKeyboard.instance.isControlPressed;
        final alt = HardwareKeyboard.instance.isAltPressed;
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
            !shift &&
            !ctrl &&
            !alt) {
          _preferredCaretX = -1;
          focusFirstBlock(atStart: true, insertBeforeSpecial: true);
          return KeyEventResult.handled;
        }
        if (!ctrl && !alt && !shift) {
          if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
              event.logicalKey == LogicalKeyboardKey.arrowRight) {
            if (_handleArrowNavigation(null, event.logicalKey)) {
              return KeyEventResult.handled;
            }
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
              event.logicalKey == LogicalKeyboardKey.arrowRight) {
            _preferredCaretX = -1;
          }
        }
        if (ctrl && !alt && !shift && event.logicalKey == LogicalKeyboardKey.end) {
          final editable = _editableVisibleBlocks();
          if (editable.isNotEmpty) {
            _preferredCaretX = -1;
            _focusEditableBlock(editable.last, fromAbove: true, atEnd: true);
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
    );
    LinkUtils.syncNoteLinkTitles(note, lib.notes);
    title = SearchHighlightController(text: note.title);
    tags = TextEditingController(text: note.tags);
    _history.add(document());
    if (widget.highlightSectionBlockId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final section = widget.highlightSectionBlockId;
        if (mounted && section != null) focusSection(section);
      });
    }
  }

  @override
  void didUpdateWidget(covariant NoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.note, note) ||
        (oldWidget.onActiveSectionChanged == null &&
            widget.onActiveSectionChanged != null)) {
      _cancelNamedLinkTap();
      _pickedListItems = null;
      _reportedOutlineNote = null;
      _outlineJumpId = null;
      _jumpingToSection = false;
      _backlinkHighlight = null;
      _sectionJumpVersion++;
    }
  }

  void _documentScrolled() {
    if (!_jumpingToSection) _outlineJumpId = null;
    _scheduleOutlineUpdate();
  }

  bool _onDocumentScrollNotification(Notification notification) {
    if (notification is ScrollMetricsNotification && notification.depth == 0) {
      _scheduleOutlineUpdate();
    } else if (notification is UserScrollNotification &&
        notification.depth == 0 &&
        notification.direction != ScrollDirection.idle) {
      // Manual navigation takes priority over an outline-driven scroll.
      _outlineJumpId = null;
      _scheduleOutlineUpdate();
    }
    return false;
  }

  void _scheduleOutlineUpdate() {
    if (widget.onActiveSectionChanged == null || _outlineUpdateQueued) return;
    _outlineUpdateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _outlineUpdateQueued = false;
      if (!mounted) return;
      final notify = widget.onActiveSectionChanged;
      if (notify == null) return;
      final section = _outlineAvailable ? _sectionInDocumentViewport() : null;
      if (_reportedOutlineNote == note.id &&
          _reportedOutlineSection == section) {
        return;
      }
      _reportedOutlineNote = note.id;
      _reportedOutlineSection = section;
      notify(section);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  String? _sectionInDocumentViewport() {
    if (_outlineHeadings.isEmpty || !_scrollController.hasClients) return null;
    final viewport = _documentViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox ||
        !viewport.attached ||
        !viewport.hasSize ||
        viewport.size.height <= 0) {
      return null;
    }
    final height = viewport.size.height;
    double topOf(String id) {
      final anchor = _blockKeys[id]?.currentContext?.findRenderObject();
      if (anchor is! RenderBox || !anchor.attached || !anchor.hasSize) {
        return double.infinity;
      }
      return anchor.localToGlobal(Offset.zero, ancestor: viewport).dy;
    }

    // A clicked heading remains selected while visible in a short document,
    // where it may be impossible to place it at the reading line.
    final jump = _outlineJumpId;
    if (jump != null && _outlineHeadings.contains(jump)) {
      final top = topOf(jump);
      if (top >= 0 && top < height) return jump;
    }
    final position = _scrollController.position;
    final endReached =
        position.hasContentDimensions &&
        position.maxScrollExtent > 0 &&
        position.extentAfter <= 1;
    final line = endReached ? height - 1 : height * .25;
    // The full document is already laid out; only inspect O(log n) heading
    // positions per frame, never lay out or rebuild the editor on scroll.
    var lo = 0;
    var hi = _outlineHeadings.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (topOf(_outlineHeadings[mid]) <= line) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo > 0 ? _outlineHeadings[lo - 1] : null;
  }

  /// Gently scrolls the active block into view ONLY if it is clipped below the
  /// viewport (e.g., when the formatting panel or software keyboard opens).
  /// Never moves the viewport if the active block is already visible.
  void _ensureActiveBlockVisible({bool immediate = false}) {
    final targetId = activeId;
    if (targetId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _blockKeys[targetId]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.9,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          duration: immediate
              ? Duration.zero
              : const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  /// Handles Enter from both hardware keyboards and Android software IME
  /// inside the note title field, moving focus smoothly into the note body.
  void handleTitleEnterFromInput(String rawValue) {
    final nl = rawValue.indexOf('\n');
    if (nl < 0) {
      note.title = rawValue;
      lib.syncInternalLinks();
      recordChange();
      return;
    }
    final before = rawValue.substring(0, nl);
    final after = rawValue.substring(nl + 1);
    note.title = before;
    title.value = TextEditingValue(
      text: before,
      selection: TextSelection.collapsed(offset: before.length),
    );
    final top = note.blocks.firstOrNull;
    final topIsSpecial =
        top != null &&
        (top['type'] != 'text' ||
            top['list'] != null ||
            top['quote'] == true);
    if (topIsSpecial) {
      final inserted = <String, dynamic>{
        'id': uid(),
        'type': 'text',
        'text': after,
        'marks': <dynamic>[],
      };
      setState(() => note.blocks.insert(0, inserted));
      lib.syncInternalLinks();
      recordChange();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ic = controller(inserted);
        ic.selection = TextSelection.collapsed(offset: after.length);
        active = ic;
        activeId = inserted['id'] as String;
        focus(inserted['id'] as String).requestFocus();
      });
      return;
    }
    if (after.isNotEmpty) {
      var first = note.blocks
          .where((b) => b['type'] == 'text' || b['type'] == 'check')
          .firstOrNull;
      if (first == null) {
        first = {
          'id': uid(),
          'type': 'text',
          'text': after,
          'marks': <dynamic>[],
        };
        note.blocks.insert(0, first);
      } else {
        final fc = controller(first);
        final prevText = fc.text;
        final combined = prevText.isEmpty ? after : '$after\n$prevText';
        final shiftedMarks = [
          for (final m in fc.marks)
            {
              'a': ((m['a'] as num).toInt()) + after.length + (prevText.isEmpty ? 0 : 1),
              'b': ((m['b'] as num).toInt()) + after.length + (prevText.isEmpty ? 0 : 1),
              's': m['s'],
            },
        ];
        first['text'] = combined;
        first['marks'] = shiftedMarks;
        fc.marks = shiftedMarks;
        fc.value = TextEditingValue(
          text: combined,
          selection: TextSelection.collapsed(offset: after.length),
        );
      }
    }
    lib.syncInternalLinks();
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) focusFirstBlock(atStart: after.isEmpty);
    });
  }

  /// Reveal the actual reference without opening the keyboard or following
  /// the link again. Re-resolve on arrival (auto-title sync may have occurred).
  bool focusBacklink(BacklinkLocation location) {
    if (!_outlineAvailable || note.id != location.sourceNoteId) return false;
    final targetNote = lib.notes.where((n) => n.id == location.targetNoteId).firstOrNull;
    final resolved = targetNote == null ? null : LinkUtils.resolveBacklink(note, targetNote, location);
    final blockId = resolved?.blockId;
    if (blockId == null) return false;
    final source = note;
    final idx = note.blocks.indexWhere((b) => b['id'] == blockId);
    if (idx < 0) return false;
    final jumpVersion = ++_sectionJumpVersion;
    for (var i = idx - 1; i >= 0; i--) {
      if (note.blocks[i]['collapsed'] == true && SectionTree.sectionEnd(note.blocks, i) > idx) {
        note.blocks[i]['collapsed'] = false;
      }
    }
    setState(() => _backlinkHighlight = resolved);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool valid() => mounted && identical(note, source) && _outlineAvailable &&
          jumpVersion == _sectionJumpVersion && _backlinkHighlight == resolved;
      if (!valid()) return;
      final anchor = _blockKeys[blockId]?.currentContext;
      if (anchor == null) return;
      _jumpingToSection = true;
      await Scrollable.ensureVisible(anchor, duration: const Duration(milliseconds: 220), alignment: .2);
      if (!valid()) return;
      final render = _renderEditableFor(blockId);
      if (render != null && resolved?.start != null) {
        // A reference can be many lines into a long paragraph. Reveal the
        // actual caret rectangle, not merely the beginning of the block.
        final text = controllers[blockId]?.text;
        if (text != null && resolved!.start! <= text.length) {
          final caret = render.getLocalRectForCaret(TextPosition(offset: resolved.start!));
          final viewport = _documentViewportKey.currentContext?.findRenderObject();
          if (viewport is RenderBox && viewport.hasSize && _scrollController.hasClients) {
            final dy = render.localToGlobal(caret.center).dy - viewport.localToGlobal(Offset.zero).dy;
            final position = _scrollController.position;
            final destination = (position.pixels + dy - viewport.size.height * .45)
                .clamp(position.minScrollExtent, position.maxScrollExtent);
            await _scrollController.animateTo(destination, duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
          } else {
            render.showOnScreen(rect: caret.inflate(10), duration: const Duration(milliseconds: 180));
          }
        }
      }
      if (!valid()) return;
      _jumpingToSection = false;
      _scheduleOutlineUpdate();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
    return true;
  }

  /// Expands any collapsed ancestor section and focuses/scrolls to [blockId].
  void focusSection(String blockId) {
    if (!_canFind) return;
    if (_backlinkHighlight != null) setState(() => _backlinkHighlight = null);
    final targetNote = note;
    final targetIdx = note.blocks.indexWhere((b) => b['id'] == blockId);
    if (targetIdx < 0) return;
    final jumpVersion = ++_sectionJumpVersion;
    bool expanded = false;
    // Only expand ancestors of the requested heading, not unrelated sections.
    for (int i = targetIdx - 1; i >= 0; i--) {
      if (note.blocks[i]['collapsed'] == true &&
          SectionTree.sectionEnd(note.blocks, i) > targetIdx) {
        note.blocks[i]['collapsed'] = false;
        expanded = true;
      }
    }
    if (expanded && mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted ||
          !identical(note, targetNote) ||
          jumpVersion != _sectionJumpVersion ||
          !_canFind) {
        return;
      }
      final anchor = _blockKeys[blockId]?.currentContext;
      _outlineJumpId = _outlineHeadings.contains(blockId) ? blockId : null;
      _jumpingToSection = anchor != null;
      final scroll = anchor == null
          ? null
          : Scrollable.ensureVisible(
              anchor,
              duration: const Duration(milliseconds: 220),
              alignment: .2,
            );
      // An offscreen EditableText revealing its caret can cancel the
      // alignment animation. Request focus once the target is on screen.
      if (scroll != null) await scroll;
      if (!mounted || jumpVersion != _sectionJumpVersion) return;
      _jumpingToSection = false;
      if (_canFind) focus(blockId).requestFocus();
      _scheduleOutlineUpdate();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // Native keyboard clipboard suggestions can commit an entire paste
  // through TextInputClient rather than invoking Flutter's Paste action.
  // Never guess rich formatting from text without actual Markdown markers.
  ({
    String id,
    TextEditingValue before,
    TextEditingValue after,
    List<Map<String, dynamic>> marks,
    List<Map<String, dynamic>> fragment,
    String documentBefore,
    int restoreVersion,
  })? _imeMarkdownInsertion;
  ({String id, String text})? _imeLiteralInsertion;

  bool _recognizeImeMarkdown(
    Map<String, dynamic> block,
    MarkController c,
    TextEditingValue old,
    TextEditingValue next,
  ) {
    _imeMarkdownInsertion = null;
    _imeLiteralInsertion = null;
    final platform = Theme.of(context).platform;
    if ((platform != TargetPlatform.android && platform != TargetPlatform.windows) ||
        !_canFind ||
        _hasComposition(old) ||
        _hasComposition(next) ||
        !old.selection.isValid ||
        !next.selection.isValid ||
        !next.selection.isCollapsed ||
        old.text == next.text) return false;
    final start = old.selection.start;
    final end = old.selection.end;
    final insertedLength = next.text.length - old.text.length + end - start;
    if (start < 0 || end > old.text.length || insertedLength < 4 ||
        start + insertedLength > next.text.length ||
        next.selection.extentOffset != start + insertedLength) return false;
    final inserted = next.text.substring(start, start + insertedLength);
    // Mango has an existing single-line >>note completion gesture. It is
    // typing, not a pasted nested blockquote; keep that native workflow.
    if (!inserted.contains('\n') &&
        RegExp(r'^>>[^>\s]').hasMatch(inserted)) return false;
    if (old.text.replaceRange(start, end, inserted) != next.text) return false;
    // A bulk keyboard commit in literal code (including the end caret),
    // a link or an existing quote stays literal; do not let the ordinary
    // visual-typing formatter consume markers from that pasted text.
    if (c.pendingStyles.contains('mono') || block['quote'] == true ||
        c.marks.any((m) =>
            (m['s'] == 'mono' || LinkUtils.isLinkStyle(m['s'] as String)) &&
            (start == end
                ? (m['a'] as int) <= start && (m['b'] as int) >= start
                : (m['a'] as int) < end && (m['b'] as int) > start))) {
      _imeLinkInsertion = null;
      _imeLiteralInsertion = (id: block['id'] as String, text: next.text);
      return true;
    }
    final fragment = MarkdownImporter.parseClipboard(inserted);
    if (fragment == null ||
        !fragment.any((b) => b['type'] != 'text' ||
            ((b['text'] as String?)?.isNotEmpty ?? false))) return false;
    _imeLinkInsertion = null;
    _imeMarkdownInsertion = (
      id: block['id'] as String,
      before: old,
      after: next,
      marks: c.marks.map((m) => Map<String, dynamic>.from(m)).toList(),
      fragment: fragment,
      documentBefore: document(),
      restoreVersion: _restoreVersion,
    );
    return true;
  }

  void _completeImeMarkdown(
    Map<String, dynamic> block,
    MarkController current,
  ) {
    final pending = _imeMarkdownInsertion;
    if (pending == null || pending.id != block['id'] ||
        pending.after != current.value) return;
    final committedDocument = document();
    final targetNote = note;
    scheduleMicrotask(() {
      if (!mounted || !identical(note, targetNote) ||
          _imeMarkdownInsertion != pending ||
          !_canFind || pending.restoreVersion != _restoreVersion ||
          !note.blocks.contains(block) || current.value != pending.after ||
          document() != committedDocument) {
        // The raw commit is already saved. If another input superseded the
        // paste, leave the original text untouched rather than dropping it.
        if (_imeMarkdownInsertion == pending) _imeMarkdownInsertion = null;
        return;
      }
      _imeMarkdownInsertion = null;
      // The controller listener recorded the exact raw commit. Replace that
      // history entry with the formatted result, so one undo restores the
      // original selection's contents rather than displaying Markdown source.
      if (_history.length < 2 || _history.last != committedDocument ||
          _history[_history.length - 2] != pending.documentBefore) return;
      _history.removeLast();
      final fragment = pending.fragment;
      final single = fragment.length == 1 ? fragment.single : null;
      final inline = single != null && single['type'] == 'text' &&
          single['list'] == null && single['quote'] != true &&
          !(single['marks'] as List).any((m) =>
              m['s'] == 'title' || m['s'] == 'heading' ||
              m['s'] == 'subheading') &&
          !(single['text'] as String).contains('\n');
      if (inline) {
        final staged = MarkController(pending.before.text, pending.marks)
          ..selection = pending.before.selection
          ..insertTextWithMode(single['text'] as String,
              insertedMarks: single['marks'] as List<Map<String, dynamic>>);
        _atomicEditDepth++;
        try {
          block['text'] = staged.text;
          block['marks'] = staged.marks;
          current.marks = staged.marks;
          current.previous = staged.text;
          current.value = staged.value;
        } finally {
          _atomicEditDepth--;
          staged.dispose();
        }
        recordChange();
      } else if (!_pasteMarkdownBlocks(block, current, fragment,
          originalValue: pending.before, originalMarks: pending.marks)) {
        // The original commit stays available if conversion is no longer safe.
        _history.add(committedDocument);
      }
    });
  }

  // Android IMEs can paste by committing a complete URL in a single text
  // update rather than invoking Flutter's Paste action. Only a whole explicit
  // committed URL insertion qualifies; incremental typing/composition does not.
  ({String id, String text, String url, int start})? _imeLinkInsertion;

  void _recognizeImeUrl(Map<String,dynamic> block,
      TextEditingValue old, TextEditingValue next) {
    _imeLinkInsertion=null;
    if(Theme.of(context).platform!=TargetPlatform.android ||
        !_canFind || _hasComposition(old) || _hasComposition(next) ||
        !old.selection.isValid || !next.selection.isValid ||
        !next.selection.isCollapsed || old.text==next.text) return;
    final start=old.selection.start;
    final end=old.selection.end;
    final insertedLength=next.text.length-old.text.length+end-start;
    if(insertedLength<8 || start+insertedLength>next.text.length ||
        next.selection.extentOffset!=start+insertedLength) return;
    final url=next.text.substring(start,start+insertedLength);
    if(!RegExp(r'^https?://[^\s]+$',caseSensitive:false).hasMatch(url) ||
        old.text.replaceRange(start,end,url)!=next.text) return;
    _imeLinkInsertion=(id:block['id'] as String,text:next.text,url:url,start:start);
  }

  MarkController controller(Map<String, dynamic> block) {
    final id = block['id'] as String;
    return controllers.putIfAbsent(id, () {
      final c = MarkController(block['text'] ?? '', block['marks'] ?? [])
        ..isUnavailableLinkTarget = _isUnavailableLinkTarget;
      c.addListener(() {
        final pending = _pendingQuoteEnter;
        if (pending?.blockId == id && pending?.value != c.value) {
          _pendingQuoteEnter = null;
        }
        if (block['text'] != c.text ||
            jsonEncode(block['marks'] ?? []) != jsonEncode(c.marks)) {
          final ime=_imeLinkInsertion;
          _imeLinkInsertion=null;
          final imeUrl=ime!=null && ime.id==id && ime.text==c.text &&
              !_hasComposition(c.value) && _canFind;
          if(imeUrl) {
            c._removeGroupInRange(ime.start,ime.start+ime.url.length,
                LinkUtils.isLinkStyle);
            c.marks.add({'a':ime.start,'b':ime.start+ime.url.length,
              's':LinkUtils.encodeExternal(ime.url)});
          }
          final documentBefore=imeUrl?document():null;
          block['text'] = c.text;
          block['marks'] = c.marks;
          _updateInlineCompletions(c);
          _scheduleSpellCheck(block, c);
          recordChange();
          if (_imeMarkdownInsertion?.id == id) {
            _completeImeMarkdown(block, c);
          }
          if(imeUrl) {
            // Complete the same committed insertion, not a second undo step.
            unawaited(_completePastedLinkTitle(block,c,ime.url,ime.start,
                documentBefore!));
          }
        } else if (activeId == id) {
          _updateInlineCompletions(c);
          if (mounted && LinkUtils.extractBlockLinks(block).isNotEmpty) {
            setState(() {});
          }
        }
      });
      return c;
    });
  }

  void _scheduleSpellCheck(Map<String, dynamic> block, MarkController c) {
    if (!Platform.isWindows) return;
    _spellTimer?.cancel();
    _spellTimer = Timer(const Duration(milliseconds: 650), () async {
      if (!mounted) return;
      final text = c.text;
      if (text.trim().isEmpty) {
        if (c.misspelled.isNotEmpty) {
          c.misspelled = const [];
          if (mounted) setState(() {});
        }
        return;
      }
      final issues = await Native.spellCheck(
        text,
        lang: lib.ru ? 'ru-RU' : 'en-US',
        dictionary: lib.customDictionary,
      );
      if (!mounted || !identical(controllers[block['id']], c) || c.text != text) return;
      c.setSpellingIssues(text, issues);
      setState(() {});
    });
  }

  RegExpMatch? _noteTrigger(MarkController c, String prefix) {
    final hit=RegExp(r'(?:>>([^>\n]{0,40})|\[\[([^\[\]\n|]{0,80}))$').firstMatch(prefix);
    if(hit==null || hit.group(2)==null)return hit;
    if(_hasComposition(c.value) || c.pendingStyles.contains('mono') ||
        (hit.start>0 && (prefix[hit.start-1]=='!' || prefix[hit.start-1]=='\\')) ||
        c.marks.any((m)=>(m['a'] as int)<prefix.length && (m['b'] as int)>hit.start &&
            (m['s']=='mono'||LinkUtils.isLinkStyle(m['s'] as String))))return null;
    final lineStart=hit.start==0?0:prefix.lastIndexOf('\n',hit.start-1)+1;
    if('`'.allMatches(prefix.substring(lineStart,hit.start)).length.isOdd)return null;
    return hit;
  }

  void _updateInlineCompletions(MarkController c) {
    final selection = c.selection;
    final offset = selection.baseOffset;
    if (!selection.isValid ||
        !selection.isCollapsed ||
        offset < 1 ||
        offset > c.text.length) {
      if (_tagSuggestions.isNotEmpty || _linkSuggestions.isNotEmpty) {
        setState(() {
          _tagSuggestions = const [];
          _linkSuggestions = const [];
        });
      }
      return;
    }
    final prefix = c.text.substring(0, offset);

    // Explicit >> note/section links and # tags remain available.
    final linkMatch = _noteTrigger(c,prefix);
    if (linkMatch != null) {
      final targets = LinkUtils.searchTargets(
        lib.notes,
        linkMatch.group(1) ?? linkMatch.group(2)!,
        excludeNoteId: note.id,
        limit: 8,
      );
      setState(() {
        _linkSuggestions = targets;
        _tagSuggestions = const [];
      });
      return;
    }

    final typedTag = InlineTag.prefix(prefix);
    final tagHits = typedTag == null
        ? const <String>[]
        : TagUtils.suggestions(lib.tags(), typedTag, limit: 6);
    if (_linkSuggestions.isNotEmpty ||
        tagHits.join('|') != _tagSuggestions.join('|')) {
      setState(() {
        _linkSuggestions = const [];
        _tagSuggestions = tagHits;
      });
    }
  }

  // The controller listener records both changes together, so Undo restores
  // the typed token and removes only tags introduced by that operation.
  void _storeInlineTag(String tag) {
    final existing = note.tags.split(RegExp(r'[\s,;]+')).map(TagUtils.normalize);
    if (existing.contains(tag)) return;
    note.tags = [note.tags.trim(), tag].where((s) => s.isNotEmpty).join(' ');
    tags.text = note.tags;
  }

  void _acceptInlineTag(String tag) {
    final c = active;
    if (c == null || !_canFind || _rangeAnchor != null) return;
    final edit = InlineTag.consume(c.value, suggestion: tag);
    if (edit == null) return;
    _storeInlineTag(edit.tag);
    c.value = edit.value;
    if (activeId != null) focuses[activeId]?.requestFocus();
  }

  TextEditingValue? _finishInlineTag(
    Map<String, dynamic> block,
    TextEditingValue old, {
    required bool newline,
  }) {
    if (!_canFind || _rangeAnchor != null) return null;
    final edit = InlineTag.consume(old, newline: newline);
    if (edit == null) return null;
    _storeInlineTag(edit.tag);
    if (block['quote'] == true) {
      _rememberQuoteEnter(block['id'] as String, old, edit.value, soft: !newline);
    }
    return edit.value;
  }

  /// Completes a `>>` trigger into a real internal note or section link with auto-title sync.
  void acceptLinkTarget(LinkTarget target) {
    _ensureActiveTextBlock();
    final c = active;
    final b = activeBlock;
    if (c == null || b == null || !c.selection.isValid) return;
    final offset = c.selection.baseOffset.clamp(0, c.text.length);
    final prefix = c.text.substring(0, offset);
    final trigger = _noteTrigger(c,prefix);
    if (trigger == null) return;
    final triggerIdx = trigger.start;
    final label = target.displayLabel;
    final markStyle = LinkUtils.encodeNoteLink(
      target.noteId,
      sectionBlockId: target.sectionBlockId,
      autoTitle: true,
    );
    c.selection = TextSelection(baseOffset: triggerIdx, extentOffset: offset);
    c.insertTextWithMode(
      '$label ',
      insertedMarks: [
        {'a': 0, 'b': label.length, 's': markStyle},
      ],
    );
    b['text'] = c.text;
    b['marks'] = c.marks;
    setState(() => _linkSuggestions = const []);
    recordChange();
    if (activeId != null) focuses[activeId]?.requestFocus();
  }

  /// Inserts, edits, or removes an external URL / app URI or internal note/section link (`Ctrl+K`).
  Future<void> insertOrEditLink({
    Map<String, dynamic>? targetBlock,
    ParsedLink? existingLink,
  }) async {
    if (targetBlock != null) {
      active = controller(targetBlock);
      activeId = targetBlock['id'] as String;
    } else {
      _ensureActiveTextBlock();
    }
    final b = activeBlock;
    final c = active;
    if (b == null || c == null) return;
    final savedSelection = c.selection;

    ParsedLink? editLink = existingLink;
    if (editLink == null && savedSelection.isValid) {
      final links = LinkUtils.extractBlockLinks(b);
      editLink = links
          .where(
            (l) => savedSelection.start >= l.start && savedSelection.end <= l.end,
          )
          .firstOrNull;
    }

    final hasSelection = savedSelection.isValid && !savedSelection.isCollapsed;
    final initialText = editLink != null
        ? editLink.displayText
        : hasSelection
        ? c.text.substring(savedSelection.start, savedSelection.end)
        : '';
    final savedText = c.text;

    final result = await showLinkDialog(
      context: context,
      lib: lib,
      currentNoteId: note.id,
      initialText: initialText,
      initialNoteSearch: editLink == null && hasSelection ? initialText : '',
      initialUrl: editLink?.url,
      initialNoteId: editLink?.noteId,
      initialSectionId: editLink?.sectionBlockId,
      editing: editLink != null,
      allowRemove: editLink?.isAutoDetected != true,
    );
    if (result == null ||
        !mounted ||
        !note.blocks.contains(b) ||
        c.text != savedText) {
      return;
    }

    if (result.removed && editLink != null) {
      removeLinkMark(b, editLink);
      return;
    }

    final targetNoteId = _resolveLinkNoteId(result);
    if (result.isInternal && targetNoteId == null) return;

    final markStyle = result.isInternal
        ? LinkUtils.encodeNoteLink(
            targetNoteId!,
            sectionBlockId: result.sectionBlockId,
            autoTitle: true,
          )
        : LinkUtils.encodeExternal(result.url!);

    final start = editLink != null
        ? editLink.start
        : (savedSelection.isValid ? savedSelection.start : c.text.length);
    final end = editLink != null
        ? editLink.end
        : (savedSelection.isValid ? savedSelection.end : c.text.length);

    final keepMarks=editLink==null && result.displayText!=initialText
        ? const <Map<String,dynamic>>[] : _sliceMarks(c.marks,start,end)
            .where((m)=>!LinkUtils.isLinkStyle(m['s'] as String) &&
                !MarkController._isParagraphStyle(m['s'] as String)).toList();
    int remap(int offset) {
      final oldLength=end-start;
      if(oldLength<=0)return 0;
      var at=offset*result.displayText.length~/oldLength;
      if(at>0 && at<result.displayText.length) {
        final u=result.displayText.codeUnitAt(at);
        if(u>=0xdc00 && u<=0xdfff) at++;
      }
      return at;
    }
    _atomicEditDepth++;
    try {
    c.selection = TextSelection(
      baseOffset: start.clamp(0, c.text.length),
      extentOffset: end.clamp(0, c.text.length),
    );
    c.insertTextWithMode(
      result.displayText,
      insertedMarks: [
        for(final m in keepMarks)
          if(remap(m['a'] as int)<remap(m['b'] as int))
            {...m,'a':remap(m['a'] as int),'b':remap(m['b'] as int)},
        {'a': 0, 'b': result.displayText.length, 's': markStyle},
      ],
    );
    b['text'] = c.text;
    b['marks'] = c.marks;
    } finally { _atomicEditDepth--; }
    recordChange();
    focus(b['id'] as String).requestFocus();
  }

  String? _resolveLinkNoteId(LinkDialogResult result) {
    final title = result.newNoteTitle;
    return title == null
        ? result.noteId
        : lib.resolveNewNoteLink(note, title)?.id;
  }

  /// Removes an explicit link mark while keeping the text intact.
  void removeLinkMark(Map<String, dynamic> b, ParsedLink link) {
    final c = controller(b);
    c.marks.removeWhere(
      (m) =>
          LinkUtils.isLinkStyle(m['s'] as String? ?? '') &&
          (m['a'] as num).toInt() == link.start &&
          (m['b'] as num).toInt() == link.end,
    );
    b['marks'] = c.marks;
    recordChange();
    setState(() {});
  }

  /// Inserts a link block (`compact` or `card`) at the exact caret/selection
  /// position inside the active text block (splitting text + marks if needed),
  /// and moves focus & caret to the text block immediately below the link so
  /// the user can continue writing right under the inserted link.
  void _insertLinkBlockAtCursor(
    Map<String, dynamic> card, {
    String? atBlockId,
    TextSelection? atSelection,
  }) {
    final targetId = atBlockId ?? activeId;
    final idx = targetId == null
        ? -1
        : note.blocks.indexWhere((b) => b['id'] == targetId);

    Map<String, dynamic> makeEmptyTextBlock() => <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': '',
      'marks': <dynamic>[],
    };

    late Map<String, dynamic> focusTarget;

    if (idx < 0) {
      focusTarget = makeEmptyTextBlock();
      setState(() {
        note.blocks.add(card);
        note.blocks.add(focusTarget);
      });
    } else {
      final b = note.blocks[idx];
      final isPlainText =
          b['type'] == 'text' && b['list'] == null && b['quote'] != true;

      if (!isPlainText) {
        final linkIdx = idx + 1;
        setState(() {
          note.blocks.insert(linkIdx, card);
          final nextIdx = linkIdx + 1;
          if (nextIdx < note.blocks.length &&
              note.blocks[nextIdx]['type'] == 'text' &&
              note.blocks[nextIdx]['list'] == null &&
              note.blocks[nextIdx]['quote'] != true &&
              ((note.blocks[nextIdx]['text'] as String?) ?? '').isEmpty) {
            focusTarget = note.blocks[nextIdx];
          } else {
            focusTarget = makeEmptyTextBlock();
            note.blocks.insert(nextIdx, focusTarget);
          }
        });
      } else {
        final c = controller(b);
        final fullText = c.text;
        final sel = (atSelection != null && atSelection.isValid)
            ? atSelection
            : c.selection;
        final rawStart = sel.isValid
            ? sel.start.clamp(0, fullText.length)
            : fullText.length;
        final rawEnd = sel.isValid
            ? sel.end.clamp(rawStart, fullText.length)
            : rawStart;

        var beforeText = fullText.substring(0, rawStart);
        var afterText = fullText.substring(rawEnd);
        int afterSliceStart = rawEnd;

        // Avoid redundant blank newlines immediately adjacent to the link block.
        if (beforeText.endsWith('\n')) {
          beforeText = beforeText.substring(0, beforeText.length - 1);
        }
        if (afterText.startsWith('\n')) {
          afterText = afterText.substring(1);
          afterSliceStart += 1;
        }

        if (beforeText.isEmpty && afterText.isEmpty) {
          // Empty line at cursor: put the link right here and move the empty
          // cursor line immediately below the link.
          b['text'] = '';
          b['marks'] = <dynamic>[];
          c.marks = <Map<String, dynamic>>[];
          c.value = const TextEditingValue(
            text: '',
            selection: TextSelection.collapsed(offset: 0),
          );
          focusTarget = b;
          setState(() {
            note.blocks.insert(idx, card);
          });
        } else if (beforeText.isEmpty) {
          // Caret at start of non-empty text: insert link above it and keep
          // cursor at offset 0 of the text right below the link.
          final afterMarks = <Map<String, dynamic>>[];
          for (final m in c.marks) {
            final ma = (m['a'] as num).toInt();
            final mb = (m['b'] as num).toInt();
            if (mb > afterSliceStart) {
              final na = (ma - afterSliceStart).clamp(0, afterText.length);
              final nb = (mb - afterSliceStart).clamp(0, afterText.length);
              if (nb > na) {
                afterMarks.add({'a': na, 'b': nb, 's': m['s'] as String});
              }
            }
          }
          b['text'] = afterText;
          b['marks'] = afterMarks;
          c.marks = afterMarks;
          c.value = TextEditingValue(
            text: afterText,
            selection: const TextSelection.collapsed(offset: 0),
          );
          focusTarget = b;
          setState(() {
            note.blocks.insert(idx, card);
          });
        } else if (afterText.isEmpty) {
          // Caret at end of non-empty text: keep text above, insert link below
          // it, and drop focus to an empty text line right beneath the link.
          final beforeMarks = <Map<String, dynamic>>[];
          for (final m in c.marks) {
            final ma = (m['a'] as num).toInt();
            final mb = (m['b'] as num).toInt();
            if (ma < beforeText.length) {
              final nb = mb.clamp(0, beforeText.length);
              if (nb > ma) {
                beforeMarks.add({'a': ma, 'b': nb, 's': m['s'] as String});
              }
            }
          }
          b['text'] = beforeText;
          b['marks'] = beforeMarks;
          c.marks = beforeMarks;
          c.value = TextEditingValue(
            text: beforeText,
            selection: TextSelection.collapsed(offset: beforeText.length),
          );
          final linkIdx = idx + 1;
          setState(() {
            note.blocks.insert(linkIdx, card);
            final nextIdx = linkIdx + 1;
            if (nextIdx < note.blocks.length &&
                note.blocks[nextIdx]['type'] == 'text' &&
                note.blocks[nextIdx]['list'] == null &&
                note.blocks[nextIdx]['quote'] != true &&
                ((note.blocks[nextIdx]['text'] as String?) ?? '').isEmpty) {
              focusTarget = note.blocks[nextIdx];
            } else {
              focusTarget = makeEmptyTextBlock();
              note.blocks.insert(nextIdx, focusTarget);
            }
          });
        } else {
          // Caret in the middle of text: split into [before, link, after] and
          // drop focus to offset 0 of `after` right below the link.
          final beforeMarks = <Map<String, dynamic>>[];
          final afterMarks = <Map<String, dynamic>>[];
          for (final m in c.marks) {
            final ma = (m['a'] as num).toInt();
            final mb = (m['b'] as num).toInt();
            final s = m['s'] as String;
            if (ma < beforeText.length) {
              final nb = mb.clamp(0, beforeText.length);
              if (nb > ma) beforeMarks.add({'a': ma, 'b': nb, 's': s});
            }
            if (mb > afterSliceStart) {
              final na = (ma - afterSliceStart).clamp(0, afterText.length);
              final nb = (mb - afterSliceStart).clamp(0, afterText.length);
              if (nb > na) afterMarks.add({'a': na, 'b': nb, 's': s});
            }
          }
          b['text'] = beforeText;
          b['marks'] = beforeMarks;
          c.marks = beforeMarks;
          c.value = TextEditingValue(
            text: beforeText,
            selection: TextSelection.collapsed(offset: beforeText.length),
          );
          focusTarget = <String, dynamic>{
            'id': uid(),
            'type': 'text',
            'text': afterText,
            'marks': afterMarks,
          };
          setState(() {
            note.blocks.insert(idx + 1, card);
            note.blocks.insert(idx + 2, focusTarget);
          });
        }
      }
    }

    final nextId = focusTarget['id'] as String;
    final nextCtrl = controller(focusTarget);
    nextCtrl.selection = const TextSelection.collapsed(offset: 0);
    active = nextCtrl;
    activeId = nextId;
    recordChange();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final nc = controller(focusTarget);
      nc.selection = const TextSelection.collapsed(offset: 0);
      active = nc;
      activeId = nextId;
      focus(nextId).requestFocus();
      _ensureActiveBlockVisible();
    });
  }

  /// Inserts an internal note/section link block in `'compact'` or `'card'` display mode.
  void addInternalLinkBlock(
    String noteId, {
    String? sectionBlockId,
    String displayMode = 'compact',
    String? atBlockId,
    TextSelection? atSelection,
  }) {
    final target = lib.notes.where((n) => n.id == noteId).firstOrNull;
    final label =
        LinkUtils.resolveTargetLabel(lib.notes, noteId, sectionBlockId: sectionBlockId) ??
        target?.effectiveTitle ??
        lib.t('Note', 'Заметка');
    final card = <String, dynamic>{
      'id': uid(),
      'type': 'link',
      'display': displayMode == 'compact' ? 'compact' : 'card',
      'noteId': noteId,
      if (sectionBlockId != null) 'sectionBlockId': sectionBlockId,
      'autoTitle': true,
      'title': label,
      'description': target != null && !target.locked ? target.previewText : '',
      'host': lib.t('Note link', 'Ссылка на заметку'),
    };
    _insertLinkBlockAtCursor(
      card,
      atBlockId: atBlockId,
      atSelection: atSelection,
    );
  }

  Future<bool> pasteClipboardAttachment() async {
    if (!Platform.isWindows || !_canFind) return false;
    final targetNote = note;
    final targetId = activeId;
    final file = await Native.readClipboardAttachment();
    if (file == null || !mounted || !identical(note, targetNote) ||
        !_canFind || activeId != targetId) return false;
    final activeIndex = note.blocks.indexWhere((b) => b['id'] == activeId);
    _insertAttachment(
      file,
      index: activeIndex < 0 ? note.blocks.length : activeIndex + 1,
    );
    return true;
  }

  void _insertAttachment(Map<String, dynamic> file, {required int index}) =>
      _insertAttachments(
        [(name: file['name'] as String, data: file['data'] as String)],
        index: index,
      );

  bool get _canReceiveFileDrop =>
      mounted && _canFind && !note.locked &&
      (widget.canReceiveFileDrop?.call() ?? true);

  void _insertDroppedAttachments(List<DroppedAttachment> files) {
    if (!_canReceiveFileDrop || files.isEmpty) return;
    final activeIndex = note.blocks.indexWhere((b) => b['id'] == activeId);
    _insertAttachments(
      files,
      index: activeIndex < 0 ? note.blocks.length : activeIndex + 1,
    );
  }

  void _insertAttachments(List<DroppedAttachment> files, {required int index,
      Map<String, dynamic> voiceMetadata = const {}}) {
    final targetNote = note;
    final after = index < note.blocks.length ? note.blocks[index] : null;
    final reuseParagraph =
        after != null &&
        after['type'] == 'text' &&
        (after['text'] as String? ?? '').isEmpty &&
        after['list'] == null &&
        after['quote'] != true &&
        SectionTree.levelOf(after) == 99;
    final paragraph = reuseParagraph
        ? after
        : <String, dynamic>{
            'id': uid(),
            'type': 'text',
            'text': '',
            'marks': <dynamic>[],
          };
    setState(() {
      note.blocks.insertAll(index, [
        for (final file in files)
          {
            'id': uid(),
            'type': 'file',
            'name': file.name,
            'data': file.data,
            ...voiceMetadata,
          },
      ]);
      if (!reuseParagraph) note.blocks.insert(index + files.length, paragraph);
      for (var i = 0; i < index; i++) {
        final block = note.blocks[i];
        if (block['collapsed'] == true &&
            SectionTree.sectionEnd(note.blocks, i) > index + files.length) {
          block['collapsed'] = false;
        }
      }
    });
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(note, targetNote) ||
          !note.blocks.contains(paragraph)) return;
      final id = paragraph['id'] as String;
      active = controller(paragraph);
      activeId = id;
      active!.selection = const TextSelection.collapsed(offset: 0);
      focus(id).requestFocus();
      _ensureActiveBlockVisible();
    });
  }

  Future<void> _smartPasteInBlock(Map<String, dynamic> b, MarkController c) async {
    final targetNote = note;
    final initialValue = c.value;
    final restoreVersion = _restoreVersion;
    bool stillTarget() => mounted && identical(note, targetNote) &&
        _canFind && restoreVersion == _restoreVersion &&
        note.blocks.contains(b) && c.value == initialValue;
    if (!stillTarget()) return;
    active = c;
    activeId = b['id'] as String;
    if (Platform.isWindows) {
      // Excel and other spreadsheet apps can publish both an HTML/TSV table
      // and a bitmap. Prefer the actual table before the attachment fallback.
      // A malformed HTML table also stays textual rather than silently becoming
      // a picture. Preserve the existing attachment priority for ordinary paste.
      final clip = await Native.readClipboardRich();
      if (!stillTarget()) return;
      final normalized = clip.text.replaceAll(RegExp(r'\r\n?'), '\n');
      final tableCandidate = _hasTableMarkup(clip.html) ||
          parseTsvTable(clip.text) != null ||
          (normalized.length <= 2 * 1024 * 1024 &&
              parseMarkdownTableAt(normalized.split('\n'), 0) != null);
      if (tableCandidate) {
        await pasteWithMode('original', targetBlock: b, clipboard: clip);
        return;
      }
      final pastedFile = await pasteClipboardAttachment();
      if (pastedFile || !stillTarget()) return;
    }
    await pasteWithMode('original', targetBlock: b);
  }

  bool _isUnavailableLinkTarget(String id) =>
      !lib.notes.any((n) => n.id == id && !n.purged && n.deleted == null);

  Future<void> _activateLink(Map<String, dynamic> b, ParsedLink link) async {
    if (!link.isInternal) {
      if (link.url == null || link.url!.isEmpty) return;
      try {
        await Native.openUrl(link.url!);
      } catch (e) {
        error(e);
      }
      return;
    }
    final targetId = link.noteId;
    if (targetId == null) return;
    final target = lib.notes.where((n) => n.id == targetId).firstOrNull;
    if (target != null && !target.purged && target.deleted == null) {
      if (target.id == note.id && link.sectionBlockId != null) {
        focusSection(link.sectionBlockId!);
      } else {
        widget.onNavigateToNote?.call(
          target.id,
          sectionBlockId: link.sectionBlockId,
        );
      }
      return;
    }
    final inTrash = target != null && !target.purged && target.deleted != null;
    if (!mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          inTrash
              ? lib.t(
                  'Linked note is in Recently Deleted',
                  'Заметка в «Недавно удалённых»',
                )
              : lib.t('Linked note was deleted', 'Связанная заметка удалена'),
        ),
        content: Text(
          inTrash
              ? lib.t(
                  'Restore this note to open it, or remove the broken link.',
                  'Восстановите заметку, чтобы открыть её, или удалите битую ссылку.',
                )
              : lib.t(
                  'This target note no longer exists. Would you like to remove the broken link?',
                  'Целевая заметка больше не существует. Удалить битую ссылку?',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(lib.t('Cancel', 'Отмена')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'remove'),
            child: Text(
              lib.t('Remove link', 'Удалить ссылку'),
              style: TextStyle(color: Theme.of(ctx).colorScheme.error),
            ),
          ),
          if (inTrash)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'restore'),
              child: Text(lib.t('Restore & Open', 'Восстановить и открыть')),
            ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'restore' && inTrash) {
      lib.restore(target);
      widget.onNavigateToNote?.call(
        target.id,
        sectionBlockId: link.sectionBlockId,
      );
    } else if (choice == 'remove') {
      removeLinkMark(b, link);
    }
  }

  FocusNode focus(String id) => focuses.putIfAbsent(
    id,
    () => FocusNode(
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final historyKey = _handleHistoryKey(event);
        if (historyKey != KeyEventResult.ignored) return historyKey;
        _spellMenuPointer = null;
        final b = note.blocks.where((x) => x['id'] == id).firstOrNull;
        if (b == null) return KeyEventResult.ignored;
        final shift = HardwareKeyboard.instance.isShiftPressed;
        final ctrl = HardwareKeyboard.instance.isControlPressed;
        final alt = HardwareKeyboard.instance.isAltPressed;

        final key = event.logicalKey;
        if (shift && !ctrl && !alt) {
          if ((key == LogicalKeyboardKey.arrowUp ||
                  key == LogicalKeyboardKey.arrowDown) &&
              _extendRangeVertically(b, down: key == LogicalKeyboardKey.arrowDown)) {
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.arrowRight) {
            _verticalSelectionX = null;
            if (_extendRangeWithArrow(b, forward: key == LogicalKeyboardKey.arrowRight)) {
              return KeyEventResult.handled;
            }
          }
          if ((key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) &&
              _extendRangeToLineEdge(end: key == LogicalKeyboardKey.end)) {
            return KeyEventResult.handled;
          }
        } else {
          _verticalSelectionX = null;
        }
        if (_rangeAnchor != null && !alt && !shift) {
          if (!ctrl && (key == LogicalKeyboardKey.backspace || key == LogicalKeyboardKey.delete)) {
            _deleteBlockRange();
            return KeyEventResult.handled;
          }
          if (ctrl && (event.physicalKey == PhysicalKeyboardKey.keyX ||
              (event.physicalKey != PhysicalKeyboardKey.keyC &&
                  key == LogicalKeyboardKey.keyX))) {
            unawaited(_cutBlockRange());
            return KeyEventResult.handled;
          }
        }

        if ((event.logicalKey == LogicalKeyboardKey.keyA ||
                event.physicalKey == PhysicalKeyboardKey.keyA) &&
            ctrl && !shift && !alt) {
          if (_rangeAnchor != null) {
            final blocks = _editableVisibleBlocks();
            if (blocks.length > 1) {
              _extendRange(
                (id: blocks.first['id'] as String, offset: 0),
                (id: blocks.last['id'] as String,
                    offset: controller(blocks.last).text.length),
                selectWholeItems: true,
              );
            }
            return KeyEventResult.handled;
          }
          if (_selectContiguousList(b)) return KeyEventResult.handled;
        }
        // Ctrl+C / Ctrl+X copy & cut rich selection regardless of keyboard layout (e.g. Russian).
        if ((event.logicalKey == LogicalKeyboardKey.keyC ||
                event.physicalKey == PhysicalKeyboardKey.keyC) &&
            ctrl &&
            !shift &&
            !alt) {
          if (_selectedBlocks().isNotEmpty) {
            _copyBlockRange();
            return KeyEventResult.handled;
          }
          final c = controller(b);
           if (c.selection.isValid && !c.selection.isCollapsed) {
             copyRichSelection(silent: true, controllerOverride: c);
             return KeyEventResult.handled;
           }
         }
         if (_rangeAnchor != null) {
           if (event.logicalKey == LogicalKeyboardKey.escape) {
             _clearBlockRange();
           }
           if (event.logicalKey == LogicalKeyboardKey.tab) {
             _clearBlockRange();
             return KeyEventResult.ignored;
           }
           return KeyEventResult.handled;
         }
        if ((event.logicalKey == LogicalKeyboardKey.keyX ||
                event.physicalKey == PhysicalKeyboardKey.keyX) &&
            ctrl &&
            !shift &&
            !alt) {
          final c = controller(b);
          if (c.selection.isValid && !c.selection.isCollapsed) {
            cutRichSelection(controllerOverride: c, blockOverride: b);
            return KeyEventResult.handled;
          }
        }

        // Route hardware-keyboard paste through the rich clipboard on both platforms.
        if ((Theme.of(context).platform == TargetPlatform.windows ||
                Theme.of(context).platform == TargetPlatform.android) &&
            (event.logicalKey == LogicalKeyboardKey.keyV ||
                event.physicalKey == PhysicalKeyboardKey.keyV) &&
            ctrl &&
            !shift &&
            !alt) {
          _smartPasteInBlock(b, controller(b));
          return KeyEventResult.handled;
        }

        // Explicitly consume Shift+Enter within a quote. Ctrl+Enter remains
        // a soft-break alias. Only three ordinary presses can end the quote.
        final enter = key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter;
        if ((enter || key == LogicalKeyboardKey.space) &&
            !shift && !ctrl && !alt && !HardwareKeyboard.instance.isMetaPressed &&
            event is KeyDownEvent && (b['type'] == 'text' || b['type'] == 'check')) {
          final c = controller(b);
          if (!_hasComposition(c.value)) {
            final finished = _finishInlineTag(b, c.value, newline: enter);
            if (finished != null) {
              c.value = finished;
              if (enter && b['quote'] != true && !_handleHeadingEnter(b, c)) {
                continueList(b, c.text);
              }
              _ensureActiveBlockVisible();
              return KeyEventResult.handled;
            }
          }
        }
        if (enter && b['type'] == 'text' && b['quote'] == true && !alt &&
            !HardwareKeyboard.instance.isMetaPressed && !(ctrl && shift)) {
          final c = controller(b);
          if (!_canFind || _hasComposition(c.value)) return KeyEventResult.ignored;
          final soft = shift || ctrl;
          if (!soft && event is KeyRepeatEvent) return KeyEventResult.handled;
          return _handleQuoteKey(b, c, soft: soft)
              ? KeyEventResult.handled
              : KeyEventResult.ignored;
        }

        // Seamless document-wide arrow navigation across title, paragraphs,
        // lists, checklists, quotes, and over non-text blocks.
        if (!ctrl && !alt && !shift) {
          if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
              event.logicalKey == LogicalKeyboardKey.arrowDown ||
              event.logicalKey == LogicalKeyboardKey.arrowLeft ||
              event.logicalKey == LogicalKeyboardKey.arrowRight) {
            if (_handleArrowNavigation(b, event.logicalKey)) {
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
                event.logicalKey == LogicalKeyboardKey.arrowRight) {
              _preferredCaretX = -1;
            }
          }
        }
        if (ctrl && !alt && !shift) {
          if (event.logicalKey == LogicalKeyboardKey.home) {
            _preferredCaretX = -1;
            _focusTitleAt(toLastLine: false, toEnd: false);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.end) {
            final editable = _editableVisibleBlocks();
            if (editable.isNotEmpty) {
              _preferredCaretX = -1;
              _focusEditableBlock(editable.last, fromAbove: true, atEnd: true);
              return KeyEventResult.handled;
            }
          }
        }

        // Backspace / Delete on empty blocks removes the empty line cleanly and
        // focuses the adjacent editable block. Backspace at offset 0 of a plain
        // text block merges it into the preceding plain text block.
        if (event.logicalKey == LogicalKeyboardKey.backspace &&
            !ctrl &&
            !alt &&
            !shift) {
          if (handleEmptyOrBoundaryDelete(b, backward: true)) {
            return KeyEventResult.handled;
          }
        }
        if (event.logicalKey == LogicalKeyboardKey.delete &&
            !ctrl &&
            !alt &&
            !shift) {
          if (handleEmptyOrBoundaryDelete(b, backward: false)) {
            return KeyEventResult.handled;
          }
        }

        final isListOrCheck = b['type'] == 'check' || b['list'] != null;
        if (!isListOrCheck) return KeyEventResult.ignored;

        // Tab / Shift+Tab changes list or checklist nesting depth.
        if (event.logicalKey == LogicalKeyboardKey.tab && !ctrl && !alt) {
          indent(shift ? -1 : 1);
          return KeyEventResult.handled;
        }
        // Shift+Enter inserts a soft line break inside the current list/checklist item.
        if (event.logicalKey == LogicalKeyboardKey.enter &&
            shift &&
            !ctrl &&
            !alt) {
          insertSoftBreak(b);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    )
      ..addListener(() {
        if (mounted && focuses[id]?.hasFocus == true) {
          setState(() {
            active = controllers[id];
            activeId = id;
          });
        } else if (_pendingQuoteEnter?.blockId == id) {
          _pendingQuoteEnter = null;
        }
      }),
  );

  /// Handles Backspace (`backward: true`) and Delete (`backward: false`) on
  /// divider lines, empty blocks (removing the ghost empty line), and merging
  /// plain paragraphs when pressing Backspace at offset 0.
  bool handleEmptyOrBoundaryDelete(
    Map<String, dynamic> b, {
    required bool backward,
  }) {
    if (b['type'] != 'text' && b['type'] != 'check') return false;
    final idx = note.blocks.indexOf(b);
    if (idx < 0) return false;
    final c = controller(b);
    final sel = c.selection;
    final atStart =
        c.text.isEmpty ||
        (sel.isValid && sel.isCollapsed && sel.baseOffset == 0);
    final atEnd =
        c.text.isEmpty ||
        (sel.isValid && sel.isCollapsed && sel.baseOffset == c.text.length);

    // 0. Backspace right after a non-text block (divider, image/file, drawing,
    // link card, table) or Delete right before one removes it from keyboard.
    const removableBlocks = {'divider', 'file', 'drawing', 'link', 'table'};
    if (backward &&
        atStart &&
        idx > 0 &&
        removableBlocks.contains(note.blocks[idx - 1]['type'])) {
      setState(() {
        note.blocks.removeAt(idx - 1);
      });
      recordChange();
      return true;
    }
    if (!backward &&
        atEnd &&
        idx + 1 < note.blocks.length &&
        removableBlocks.contains(note.blocks[idx + 1]['type'])) {
      setState(() {
        note.blocks.removeAt(idx + 1);
      });
      recordChange();
      return true;
    }

    // 1. Empty block deletion when there are other blocks in the note.
    if (c.text.isEmpty) {
      if (note.blocks.length <= 1) {
        if (b['type'] == 'check' || b['list'] != null || b['quote'] == true) {
          setState(() {
            b['type'] = 'text';
            b.remove('done');
            b.remove('list');
            b.remove('indent');
            b.remove('quote');
          });
          recordChange();
          return true;
        }
        return false;
      }
      final removedId = b['id'] as String;
      setState(() {
        note.blocks.removeAt(idx);
      });
      controllers.remove(removedId)?.dispose();
      focuses.remove(removedId)?.dispose();
      recordChange();

      // Choose target block to focus next.
      Map<String, dynamic>? target;
      bool placeAtEnd = backward;
      if (backward) {
        for (int i = idx - 1; i >= 0; i--) {
          final cand = note.blocks[i];
          if (cand['type'] == 'text' || cand['type'] == 'check') {
            target = cand;
            break;
          }
        }
        if (target == null) {
          for (int i = idx; i < note.blocks.length; i++) {
            final cand = note.blocks[i];
            if (cand['type'] == 'text' || cand['type'] == 'check') {
              target = cand;
              placeAtEnd = false;
              break;
            }
          }
        }
      } else {
        for (int i = idx; i < note.blocks.length; i++) {
          final cand = note.blocks[i];
          if (cand['type'] == 'text' || cand['type'] == 'check') {
            target = cand;
            break;
          }
        }
        if (target == null) {
          for (int i = idx - 1; i >= 0; i--) {
            final cand = note.blocks[i];
            if (cand['type'] == 'text' || cand['type'] == 'check') {
              target = cand;
              placeAtEnd = true;
              break;
            }
          }
        }
      }
      if (target != null) {
        final tgt = target;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final tc = controller(tgt);
          tc.selection = TextSelection.collapsed(
            offset: placeAtEnd ? tc.text.length : 0,
          );
          active = tc;
          activeId = tgt['id'] as String;
          focus(tgt['id'] as String).requestFocus();
        });
      }
      return true;
    }

    // 1.5. Backspace at offset 0 of a non-empty list, checklist, or quote block
    // unwraps it into a plain text paragraph (keeping text & marks intact).
    if (backward &&
        atStart &&
        (b['type'] == 'check' || b['list'] != null || b['quote'] == true)) {
      setState(() {
        b['type'] = 'text';
        b.remove('done');
        b.remove('list');
        b.remove('indent');
        b.remove('quote');
      });
      recordChange();
      return true;
    }

    // 2. Backspace at offset 0 of a plain text block -> merge with previous plain text block.
    if (backward &&
        b['type'] == 'text' &&
        b['list'] == null &&
        b['quote'] != true &&
        sel.isValid &&
        sel.isCollapsed &&
        sel.baseOffset == 0 &&
        idx > 0) {
      final prev = note.blocks[idx - 1];
      if (prev['type'] == 'text' &&
          prev['list'] == null &&
          prev['quote'] != true &&
          SectionTree.levelOf(prev) == 99 &&
          SectionTree.levelOf(b) == 99) {
        final pc = controller(prev);
        final joinOffset = pc.text.length;
        final mergedText = pc.text + c.text;
        final mergedMarks = <Map<String, dynamic>>[
          ...pc.marks,
          for (final m in c.marks)
            {
              'a': ((m['a'] as num).toInt()) + joinOffset,
              'b': ((m['b'] as num).toInt()) + joinOffset,
              's': m['s'],
            },
        ];
        final removedId = b['id'] as String;
        prev['text'] = mergedText;
        prev['marks'] = mergedMarks;
        pc.marks = mergedMarks;
        pc.value = TextEditingValue(
          text: mergedText,
          selection: TextSelection.collapsed(offset: joinOffset),
        );
        setState(() {
          note.blocks.removeAt(idx);
        });
        final removedCtrl = controllers.remove(removedId);
        final removedFocus = focuses.remove(removedId);
        recordChange();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          removedCtrl?.dispose();
          removedFocus?.dispose();
          if (!mounted) return;
          active = pc;
          activeId = prev['id'] as String;
          focus(prev['id'] as String).requestFocus();
        });
        return true;
      }
    }

    // 3. Delete at the end of a plain text block -> merge the next plain text
    // block upward into this block.
    if (!backward &&
        b['type'] == 'text' &&
        b['list'] == null &&
        b['quote'] != true &&
        sel.isValid &&
        sel.isCollapsed &&
        sel.baseOffset == c.text.length &&
        idx + 1 < note.blocks.length) {
      final next = note.blocks[idx + 1];
      if (next['type'] == 'text' &&
          next['list'] == null &&
          next['quote'] != true &&
          SectionTree.levelOf(b) == 99 &&
          SectionTree.levelOf(next) == 99) {
        final nc = controller(next);
        final joinOffset = c.text.length;
        final mergedText = c.text + nc.text;
        final mergedMarks = <Map<String, dynamic>>[
          ...c.marks,
          for (final m in nc.marks)
            {
              'a': ((m['a'] as num).toInt()) + joinOffset,
              'b': ((m['b'] as num).toInt()) + joinOffset,
              's': m['s'],
            },
        ];
        final removedId = next['id'] as String;
        b['text'] = mergedText;
        b['marks'] = mergedMarks;
        c.marks = mergedMarks;
        c.value = TextEditingValue(
          text: mergedText,
          selection: TextSelection.collapsed(offset: joinOffset),
        );
        setState(() {
          note.blocks.removeAt(idx + 1);
        });
        final removedCtrl = controllers.remove(removedId);
        final removedFocus = focuses.remove(removedId);
        recordChange();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          removedCtrl?.dispose();
          removedFocus?.dispose();
        });
        return true;
      }
    }
    return false;
  }

  List<Map<String, dynamic>> _editableVisibleBlocks() {
    final hidden = _globalSearch == null ? SectionTree.compute(note.blocks).hiddenIds : const <String>{};
    return [
      for (final b in note.blocks)
        if ((b['type'] == 'text' || b['type'] == 'check') &&
            !hidden.contains(b['id']))
          b,
    ];
  }

  bool _selectContiguousList(Map<String, dynamic> block) {
    final blocks = note.blocks;
    final index = blocks.indexOf(block);
    if (index < 0) return false;
    final isCheck = block['type'] == 'check';
    final style = block['list'];
    if (!isCheck && style == null) return false;
    final hidden = SectionTree.compute(blocks).hiddenIds;
    bool sameList(Map<String, dynamic> other) =>
        !hidden.contains(other['id']) &&
        (isCheck
            ? other['type'] == 'check'
            : other['type'] == 'text' && other['list'] == style);
    if (!sameList(block)) return false;
    var first = index;
    var last = index;
    while (first > 0 && sameList(blocks[first - 1])) {
      first--;
    }
    while (last + 1 < blocks.length && sameList(blocks[last + 1])) {
      last++;
    }
    _extendRange(
      (id: blocks[first]['id'] as String, offset: 0),
      (
        id: blocks[last]['id'] as String,
        offset: controller(blocks[last]).text.length,
      ),
      selectWholeItems: true,
    );
    return true;
  }

  // Keep the document range separate from EditableText's per-paragraph selection.
  // Neither Flutter's selection nor the note model can represent a multi-block range.
  List<Map<String, dynamic>> _selectedBlocks() {
    final a = _rangeAnchor;
    final z = _rangeExtent;
    if (a == null || z == null) return const [];
    final blocks = _editableVisibleBlocks();
    if (!blocks.any((b) => b['id'] == a.id) ||
        !blocks.any((b) => b['id'] == z.id)) {
      return const [];
    }
    return blocks;
  }

  RenderEditable? _findEditableIn(RenderObject object) {
    if (object is RenderEditable) return object.hasSize ? object : null;
    RenderEditable? editable;
    object.visitChildren((child) {
      editable ??= _findEditableIn(child);
    });
    return editable;
  }

  RenderEditable? _renderEditableFor(String id) {
    final object = _blockKeys[id]?.currentContext?.findRenderObject();
    return object == null ? null : _findEditableIn(object);
  }

  ({String id, int offset})? _positionAt(Offset global) {
    for (final b in _editableVisibleBlocks()) {
      final id = b['id'] as String;
      final surface = _blockKeys[id]?.currentContext?.findRenderObject();
      if (surface is! RenderBox || !surface.hasSize) continue;
      final local = surface.globalToLocal(global);
      if (local.dy < 0 || local.dy > surface.size.height) continue;
      final render = _findEditableIn(surface);
      if (render == null) continue;
      final offset = render.getPositionForPoint(global).offset;
      return (id: id, offset: offset.clamp(0, controller(b).text.length));
    }
    return null;
  }

  void _extendRange(
    ({String id, int offset}) anchor,
    ({String id, int offset}) extent, {
    bool selectWholeItems = false,
  }) {
    final blocks = _editableVisibleBlocks();
    final ai = blocks.indexWhere((b) => b['id'] == anchor.id);
    final zi = blocks.indexWhere((b) => b['id'] == extent.id);
    if (ai < 0 || zi < 0) return;
    if (ai == zi && !selectWholeItems) {
      _clearBlockRange();
      final c = controller(blocks[ai]);
      c.selection = TextSelection(
        baseOffset: anchor.offset.clamp(0, c.text.length),
        extentOffset: extent.offset.clamp(0, c.text.length),
      );
      return;
    }
    if (_rangeAnchor == anchor &&
        _rangeExtent == extent &&
        _includeEmptyRangeEnd == selectWholeItems)
      return;
    _rangeAnchor = anchor;
    _rangeExtent = extent;
    _includeEmptyRangeEnd = selectWholeItems;
    final forward = ai <= zi;
    final first = forward ? ai : zi;
    final last = forward ? zi : ai;
    final start = forward ? anchor : extent;
    final end = forward ? extent : anchor;
    final slices = <String, ({int start, int end, bool wholeItem})>{};
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final id = block['id'] as String;
      if (i < first || i > last) {
        final c = controllers[id];
        if (c != null && c.selection.isValid && !c.selection.isCollapsed) {
          c.selection = TextSelection.collapsed(
            offset: c.selection.extentOffset,
          );
        }
        continue;
      }
      final c = controller(block);
      final length = c.text.length;
      final from = i == first ? start.offset.clamp(0, length) : 0;
      final to = i == last ? end.offset.clamp(from, length) : length;
      final wholeItem =
          (block['list'] != null || block['type'] == 'check') &&
          from == 0 &&
          to == length &&
          (length > 0 || i < last || selectWholeItems);
      slices[id] = (start: from, end: to, wholeItem: wholeItem);
      c.selection = TextSelection(
        baseOffset: forward ? from : to,
        extentOffset: forward ? to : from,
      );
    }
    setState(() => _rangeSlices = slices);
  }

  void _clearBlockRange() {
    if (_rangeAnchor == null && _rangePick == null) return;
    final hadRange = _rangeAnchor != null;
    setState(() {
      _rangeAnchor = null;
      _rangeExtent = null;
      _includeEmptyRangeEnd = false;
      _rangeSlices = const {};
      _verticalSelectionX = null;
      _verticalSelectionAffinity = TextAffinity.downstream;
      _rangePick = null;
    });
    if (!hadRange) return;
    for (final c in controllers.values) {
      if (c.selection.isValid && !c.selection.isCollapsed) {
        c.selection = TextSelection.collapsed(offset: c.selection.extentOffset);
      }
    }
  }

  void _pickBlockRangeEnd(String id, int offset) {
    final pick = _rangePick;
    if (pick == null) return;
    setState(() => _rangePick = null);
    final startIndex = note.blocks.indexWhere((b) => b['id'] == pick.id);
    final endIndex = note.blocks.indexWhere((b) => b['id'] == id);
    final backwards =
        endIndex < startIndex ||
        (id == pick.id && offset < pick.selection.start);
    _extendRange(
      (
        id: pick.id,
        offset: backwards ? pick.selection.end : pick.selection.start,
      ),
      (id: id, offset: offset),
    );
  }

  void _selectionPointerDown(PointerDownEvent event) {
    if(_namedLinkPress?.pointer!=event.pointer) _lastInlineCaret=null;
    final armed=_armedLegacyLink;
    if(armed!=null) {
      final box=_blockKeys[armed]?.currentContext?.findRenderObject();
      if(box is! RenderBox || !box.hasSize ||
          !(Offset.zero & box.size).contains(box.globalToLocal(event.position))) {
        _armedLegacyLink=null;
      }
    }
    if (_pickedListItems != null || _rangePick != null ||
        _dragPointer != null ||
        (event.kind != PointerDeviceKind.touch &&
            (event.kind != PointerDeviceKind.mouse ||
                event.buttons != kPrimaryButton))) {
      return;
    }
    _clearBlockRange();
    _verticalSelectionX = null;
    _dragPointer = event.pointer;
    _dragAnchor = _positionAt(event.position);
    _touchDownAt = event.kind == PointerDeviceKind.touch
        ? event.timeStamp
        : null;
  }

  void _selectionPointerMove(PointerMoveEvent event) {
    if (_dragPointer != event.pointer) return;
    final origin = _dragAnchor;
    final touchDown = _touchDownAt;
    if (origin == null) return;
    if (touchDown != null && event.timeStamp - touchDown < kLongPressTimeout) {
      return;
    }
    final hit = _positionAt(event.position);
    if (hit == null || (_rangeAnchor == null && origin.id == hit.id)) return;
    if (touchDown != null && _rangeAnchor == null) {
      final selection = controllers[origin.id]?.selection;
      if (selection == null || !selection.isValid || selection.isCollapsed) {
        return;
      }
      final backwards =
          note.blocks.indexWhere((b) => b['id'] == hit.id) <
          note.blocks.indexWhere((b) => b['id'] == origin.id);
      _dragAnchor = (
        id: origin.id,
        offset: backwards ? selection.end : selection.start,
      );
    }
    if (touchDown == null &&
        _rangeAnchor == null &&
        focuses[origin.id]?.hasFocus != true) {
      focus(origin.id).requestFocus();
    }
    _extendRange(_dragAnchor!, hit);
  }

  void _endSelectionPointer(PointerEvent event) {
    if (_dragPointer != event.pointer) return;
    _dragPointer = null;
    _dragAnchor = null;
    _touchDownAt = null;
  }

  bool _extendRangeWithArrow(
    Map<String, dynamic> block, {
    required bool forward,
  }) {
    final visible = _editableVisibleBlocks();
    final c = controller(block);
    final selection = c.selection;
    if (!selection.isValid ||
        (c.value.isComposingRangeValid && !c.value.composing.isCollapsed)) {
      return false;
    }
    final id = block['id'] as String;
    final anchor = _rangeAnchor ?? (id: id, offset: selection.baseOffset);
    final oldEnd = _rangeExtent ?? (id: id, offset: selection.extentOffset);
    final index = visible.indexWhere((b) => b['id'] == oldEnd.id);
    if (index < 0) return false;
    final current = controller(visible[index]).text;
    final at = oldEnd.offset.clamp(0, current.length);
    final nextIndex = index + (forward ? 1 : -1);
    if (forward ? at == current.length : at == 0) {
      if (nextIndex < 0 || nextIndex >= visible.length)
        return _rangeAnchor != null;
      final next = visible[nextIndex];
      _extendRange(anchor, (
        id: next['id'] as String,
        offset: forward ? 0 : controller(next).text.length,
      ));
      return true;
    }
    if (_rangeAnchor == null) return false;
    var cursor = 0;
    var nextOffset = 0;
    for (final grapheme in current.characters) {
      final end = cursor + grapheme.length;
      if (forward ? end > at : end >= at) {
        nextOffset = forward ? end : cursor;
        break;
      }
      cursor = end;
    }
    _extendRange(anchor, (id: oldEnd.id, offset: nextOffset));
    return true;
  }

  bool _extendRangeVertically(
    Map<String, dynamic> block, {
    required bool down,
  }) {
    final c = controller(block);
    final selection = c.selection;
    if (!selection.isValid ||
        (c.value.isComposingRangeValid && !c.value.composing.isCollapsed)) {
      return false;
    }
    final id = block['id'] as String;
    final anchor = _rangeAnchor ?? (id: id, offset: selection.baseOffset);
    final tip = _rangeExtent ?? (id: id, offset: selection.extentOffset);
    final render = _renderEditableFor(tip.id);
    if (render == null) return false;
    final position = TextPosition(
      offset: tip.offset,
      affinity: _rangeAnchor == null
          ? selection.affinity
          : _verticalSelectionAffinity,
    );
    final line = render.startVerticalCaretMovement(position);
    if (down ? line.moveNext() : line.movePrevious()) {
      // Flutter already selects wrapped lines within the original field.
      if (_rangeAnchor == null) return false;
      _verticalSelectionAffinity = line.current.affinity;
      _extendRange(anchor, (id: tip.id, offset: line.current.offset));
      _revealKeyboardSelectionEnd();
      return true;
    }

    final visible = _editableVisibleBlocks();
    final index = visible.indexWhere((b) => b['id'] == tip.id);
    final nextIndex = index + (down ? 1 : -1);
    if (index < 0 || nextIndex < 0 || nextIndex >= visible.length) {
      return _rangeAnchor != null;
    }
    final next = visible[nextIndex];
    final nextId = next['id'] as String;
    final target = _renderEditableFor(nextId);
    if (target == null) return false;
    final x = _verticalSelectionX ??= render
        .localToGlobal(render.getLocalRectForCaret(position).center)
        .dx;
    final targetPosition = TextPosition(
      offset: down ? 0 : controller(next).text.length,
    );
    final y = target
        .localToGlobal(target.getLocalRectForCaret(targetPosition).center)
        .dy;
    final hit = target.getPositionForPoint(Offset(x, y));
    _verticalSelectionAffinity = hit.affinity;
    _extendRange(anchor, (id: nextId, offset: hit.offset));
    _revealKeyboardSelectionEnd();
    return true;
  }

  bool _extendRangeToLineEdge({required bool end}) {
    final anchor = _rangeAnchor;
    final tip = _rangeExtent;
    if (anchor == null || tip == null) return false;
    final render = _renderEditableFor(tip.id);
    if (render == null) return false;
    final line = render.getLineAtOffset(TextPosition(offset: tip.offset));
    _verticalSelectionX = null;
    _verticalSelectionAffinity = TextAffinity.downstream;
    _extendRange(anchor, (id: tip.id, offset: end ? line.end : line.start));
    _revealKeyboardSelectionEnd();
    return true;
  }

  void _revealKeyboardSelectionEnd() {
    final tip = _rangeExtent;
    if (tip == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _rangeExtent != tip) return;
      final render = _renderEditableFor(tip.id);
      if (render == null) return;
      render.showOnScreen(
        rect: render.getLocalRectForCaret(
          TextPosition(
            offset: tip.offset,
            affinity: _verticalSelectionAffinity,
          ),
        ),
        duration: const Duration(milliseconds: 100),
      );
    });
  }

  Future<void> _cutBlockRange() async {
    // Capture and write the clipboard before mutating, but never race an async
    // platform call against subsequent typing or a newly selected range.
    final copy = _copyBlockRange();
    _deleteBlockRange();
    await copy;
  }

  void _deleteBlockRange() {
    if (!_canFind) return;
    final blocks = _selectedBlocks();
    if (blocks.isEmpty || _rangeSlices.isEmpty) return;
    _deleteSlices(blocks, _rangeSlices);
  }

  void _deleteSlices(List<Map<String, dynamic>> blocks,
      Map<String, ({int start, int end, bool wholeItem})> slices) {
    if (!_canFind || slices.isEmpty) return;
    final firstId = slices.keys.first;
    final originalIndex = note.blocks.indexWhere((b) => b['id'] == firstId);
    if (originalIndex < 0) return;

    final removed = <String>{};
    final replacements = <String, (String, List<Map<String, dynamic>>)>{};
    for (final block in blocks) {
      final id = block['id'] as String;
      final slice = slices[id];
      if (slice == null) continue;
      final c = controller(block);
      if (c.value.isComposingRangeValid && !c.value.composing.isCollapsed)
        return;
      final length = c.text.length;
      final from = slice.start.clamp(0, length);
      final to = slice.end.clamp(from, length);
      if (slice.wholeItem && from == 0 && to == length) {
        removed.add(id);
      } else if (from != to) {
        final kept = c.text.substring(0, from) + c.text.substring(to);
        replacements[id] = (
          kept,
          [
            ..._sliceMarks(c.marks, 0, from),
            for (final m in _sliceMarks(c.marks, to, length))
              {...m, 'a': (m['a'] as int) + from, 'b': (m['b'] as int) + from},
          ],
        );
      }
    }
    _cancelItemSelection();
    _clearBlockRange();
    if (removed.isEmpty && replacements.isEmpty) return;
    for (final block in blocks) {
      final change = replacements[block['id']];
      if (change == null) continue;
      block['text'] = change.$1;
      block['marks'] = change.$2;
    }
    note.blocks.removeWhere((b) => removed.contains(b['id']));

    // Keep an edit point at the deletion boundary. Do not retain an orphan
    // bullet when there are no editable survivors; create a plain paragraph.
    final visible = _editableVisibleBlocks();
    final byId = {for (final b in visible) b['id'] as String: b};
    var point = byId[firstId];
    var offset = slices[firstId]!.start;
    if (point == null) {
      final index = originalIndex.clamp(0, note.blocks.length);
      point = note.blocks
          .skip(index)
          .where((b) => byId.containsKey(b['id']))
          .firstOrNull;
      if (point != null) {
        offset = 0;
      } else {
        point = note.blocks
            .take(index)
            .where((b) => byId.containsKey(b['id']))
            .lastOrNull;
        if (point != null) {
          offset = (point['text'] as String? ?? '').length;
        } else {
          point = {
            'id': uid(),
            'type': 'text',
            'text': '',
            'marks': <dynamic>[],
          };
          note.blocks.insert(index, point);
          offset = 0;
        }
      }
    }
    final targetId = point['id'] as String;
    final targetNote = note;
    restoreSnapshot(document());
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(note, targetNote)) return;
      final block = note.blocks.where((b) => b['id'] == targetId).firstOrNull;
      if (block == null) return;
      final c = controller(block);
      c.selection = TextSelection.collapsed(
        offset: offset.clamp(0, c.text.length),
      );
      focus(targetId).requestFocus();
    });
  }

  Future<void> _copyBlockRange() async {
    final blocks = _selectedBlocks();
    if (blocks.isEmpty) return;
    final a = _rangeAnchor!;
    final z = _rangeExtent!;
    final ai = blocks.indexWhere((b) => b['id'] == a.id);
    final zi = blocks.indexWhere((b) => b['id'] == z.id);
    final forward = ai <= zi;
    final first = forward ? ai : zi;
    final last = forward ? zi : ai;
    final text = StringBuffer();
    final marks = <Map<String, dynamic>>[];
    for (var i = first; i <= last; i++) {
      final b = blocks[i];
      final c = controller(b);
      final length = c.text.length;
      final start = i == first
          ? (forward ? a.offset : z.offset).clamp(0, length)
          : 0;
      final end = i == last
          ? (forward ? z.offset : a.offset).clamp(start, length)
          : length;
      if (i != first) text.write('\n');
      final prefix = b['type'] == 'check'
          ? (b['done'] == true ? '☑ ' : '☐ ')
          : switch (b['list']) {
              'bullet' => '${ListUtils.bulletGlyph(b['indent'] as int? ?? 0)} ',
              'dash' => '— ',
              'number' =>
                '${ListUtils.numberFor(note.blocks, note.blocks.indexOf(b))}. ',
              _ => '',
            };
      if (start < end || (i > first && i < last)) text.write(prefix);
      final base = text.length;
      text.write(c.text.substring(start, end));
      for (final mark in _sliceMarks(c.marks, start, end)) {
        marks.add({
          'a': base + (mark['a'] as int),
          'b': base + (mark['b'] as int),
          's': mark['s'],
        });
      }
    }
    final selected = text.toString();
    RichClipboard.store(selected, marks);
    await Native.writeClipboardRich(
      selected,
      html: RichClipboard.toHtml(selected, marks),
    );
  }

  double _measureWidthForKey(GlobalKey? key, {double fallback = 520.0}) {
    final box = key?.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.size.width > 40) {
      return box.size.width;
    }
    return fallback;
  }

  double _measureWidthForBlock(Map<String, dynamic> b) {
    final raw = _measureWidthForKey(_blockKeys[b['id'] as String]);
    final lead = (b['type'] == 'check' || b['list'] != null ? 28.0 : 0.0) +
        (b['quote'] == true ? 30.0 : 0.0);
    return (raw - lead).clamp(80.0, 2000.0);
  }

  TextStyle _titleTextStyle() {
    final phone = MediaQuery.sizeOf(context).width < 700;
    return TextStyle(
      fontFamily: 'MangoInter',
      fontSize: phone ? 30 : 40,
      fontWeight: FontWeight.w600,
      // Preserve compact title rhythm with a non-forced strut.
      height: 1.18,
      letterSpacing: phone ? -.65 : -1,
    );
  }

  TextStyle _blockMeasureStyle(Map<String, dynamic> b) {
    final isListOrCheck = b['type'] == 'check' || b['list'] != null;
    final isQuote = b['quote'] == true;
    final lvl = SectionTree.levelOf(b);
    final double fontSize = switch (lvl) {
      0 => 28.0,
      1 => 24.0,
      2 => 20.0,
      _ => 17.0,
    };
    return TextStyle(
      fontFamily: 'MangoInter',
      fontSize: fontSize,
      fontWeight: lvl <= 2 ? FontWeight.w600 : FontWeight.normal,
      fontStyle: isQuote ? FontStyle.italic : null,
      height: lvl <= 2
          ? _compactHeadingHeight
          : isListOrCheck
              ? 1.25
              : ((Platform.isAndroid || MediaQuery.sizeOf(context).width < 600)
                    ? 1.32
                    : 1.38),
    );
  }

  ({bool onFirstLine, bool onLastLine, double caretX}) _measureCaretLine(
    TextEditingController ctrl, {
    required TextStyle style,
    required TextDirection dir,
    required double maxWidth,
  }) {
    final text = ctrl.text;
    if (text.isEmpty) {
      return (onFirstLine: true, onLastLine: true, caretX: 0.0);
    }
    final offset = ctrl.selection.isValid
        ? ctrl.selection.baseOffset.clamp(0, text.length)
        : text.length;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: dir,
      textScaler: MediaQuery.textScalerOf(context),
    );
    try {
      painter.layout(maxWidth: maxWidth);
      final lines = painter.computeLineMetrics();
      final caretPos = painter.getOffsetForCaret(
        TextPosition(offset: offset),
        Rect.zero,
      );
      if (lines.length <= 1) {
        return (onFirstLine: true, onLastLine: true, caretX: caretPos.dx);
      }
      final firstLineHeight = lines.first.height;
      final lastLineTop = painter.height - lines.last.height;
      return (
        onFirstLine: caretPos.dy < firstLineHeight - 1.0,
        onLastLine: caretPos.dy >= lastLineTop - 1.0,
        caretX: caretPos.dx,
      );
    } finally {
      painter.dispose();
    }
  }

  int _offsetForVisualLine(
    TextEditingController ctrl, {
    required TextStyle style,
    required TextDirection dir,
    required double maxWidth,
    required double targetX,
    required bool toLastLine,
  }) {
    final text = ctrl.text;
    if (text.isEmpty) return 0;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: dir,
      textScaler: MediaQuery.textScalerOf(context),
    );
    try {
      painter.layout(maxWidth: maxWidth);
      final y = toLastLine
          ? (painter.height - 2.0).clamp(0.0, painter.height)
          : 2.0;
      final pos = painter.getPositionForOffset(Offset(targetX, y));
      return pos.offset.clamp(0, text.length);
    } finally {
      painter.dispose();
    }
  }

  void _focusTitleAt({
    required bool toLastLine,
    double? targetX,
    bool? toEnd,
  }) {
    final int offset;
    if (toEnd == true) {
      offset = title.text.length;
    } else if (toEnd == false) {
      offset = 0;
    } else {
      offset = _offsetForVisualLine(
        title,
        style: _titleTextStyle(),
        dir: Directionality.of(context),
        maxWidth: _measureWidthForKey(_titleKey),
        targetX: targetX ?? 0.0,
        toLastLine: toLastLine,
      );
    }
    title.selection = TextSelection.collapsed(offset: offset);
    titleFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _titleKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.1,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _focusEditableBlock(
    Map<String, dynamic> target, {
    required bool fromAbove,
    double? targetX,
    bool? atEnd,
  }) {
    final id = target['id'] as String;
    final tc = controller(target);
    final int offset;
    if (atEnd == true) {
      offset = tc.text.length;
    } else if (atEnd == false) {
      offset = 0;
    } else {
      final dir =
          target['dir'] == 'rtl' ? TextDirection.rtl : TextDirection.ltr;
      offset = _offsetForVisualLine(
        tc,
        style: _blockMeasureStyle(target),
        dir: dir,
        maxWidth: _measureWidthForBlock(target),
        targetX: targetX ?? 0.0,
        toLastLine: !fromAbove,
      );
    }
    tc.selection = TextSelection.collapsed(offset: offset);
    active = tc;
    activeId = id;
    focus(id).requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _blockKeys[id]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: fromAbove ? 0.88 : 0.12,
          alignmentPolicy: fromAbove
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  /// Moves caret seamlessly across Title and all visible editable blocks
  /// (paragraphs, headings, lists, checklists, quotes) using arrow keys.
  bool _handleArrowNavigation(
    Map<String, dynamic>? currentBlock,
    LogicalKeyboardKey key,
  ) {
    final editable = _editableVisibleBlocks();
    if (currentBlock == null) {
      // Currently focused in the Note Title field.
      if (editable.isEmpty) return false;
      final sel = title.selection;
      if (!sel.isValid || !sel.isCollapsed) return false;
      if (key == LogicalKeyboardKey.arrowRight) {
        if (sel.baseOffset >= title.text.length) {
          _preferredCaretX = -1;
          _focusEditableBlock(editable.first, fromAbove: true, atEnd: false);
          return true;
        }
        return false;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        final metrics = _measureCaretLine(
          title,
          style: _titleTextStyle(),
          dir: Directionality.of(context),
          maxWidth: _measureWidthForKey(_titleKey),
        );
        if (!metrics.onLastLine) return false;
        final x = _preferredCaretX >= 0 ? _preferredCaretX : metrics.caretX;
        _preferredCaretX = x;
        _focusEditableBlock(editable.first, fromAbove: true, targetX: x);
        return true;
      }
      return false;
    }

    final pos = editable.indexWhere((x) => x['id'] == currentBlock['id']);
    if (pos < 0) return false;
    final c = controller(currentBlock);
    final sel = c.selection;
    if (!sel.isValid || !sel.isCollapsed) return false;

    if (key == LogicalKeyboardKey.arrowLeft) {
      if (sel.baseOffset > 0) return false;
      _preferredCaretX = -1;
      if (pos > 0) {
        _focusEditableBlock(editable[pos - 1], fromAbove: false, atEnd: true);
      } else {
        _focusTitleAt(toLastLine: true, toEnd: true);
      }
      return true;
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      if (sel.baseOffset < c.text.length) return false;
      if (pos + 1 >= editable.length) return false;
      _preferredCaretX = -1;
      _focusEditableBlock(editable[pos + 1], fromAbove: true, atEnd: false);
      return true;
    }

    final dir =
        currentBlock['dir'] == 'rtl' ? TextDirection.rtl : TextDirection.ltr;
    final metrics = _measureCaretLine(
      c,
      style: _blockMeasureStyle(currentBlock),
      dir: dir,
      maxWidth: _measureWidthForBlock(currentBlock),
    );

    if (key == LogicalKeyboardKey.arrowUp) {
      if (!metrics.onFirstLine) return false;
      final x = _preferredCaretX >= 0 ? _preferredCaretX : metrics.caretX;
      _preferredCaretX = x;
      if (pos > 0) {
        _focusEditableBlock(editable[pos - 1], fromAbove: false, targetX: x);
      } else {
        _focusTitleAt(toLastLine: true, targetX: x);
      }
      return true;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      if (!metrics.onLastLine) return false;
      if (pos + 1 >= editable.length) return false;
      final x = _preferredCaretX >= 0 ? _preferredCaretX : metrics.caretX;
      _preferredCaretX = x;
      _focusEditableBlock(editable[pos + 1], fromAbove: true, targetX: x);
      return true;
    }

    return false;
  }

  int _consecutiveQuoteEnters(String id, TextEditingValue value) {
    final pending = _pendingQuoteEnter;
    return pending != null && pending.blockId == id && pending.value == value
        ? pending.count
        : 0;
  }

  void _rememberQuoteEnter(
    String id,
    TextEditingValue oldValue,
    TextEditingValue nextValue, {
    bool soft = false,
  }) {
    _pendingQuoteEnter = soft
        ? null
        : (
            blockId: id,
            value: nextValue,
            count: _consecutiveQuoteEnters(id, oldValue) + 1,
          );
  }

  bool _shouldEndQuote(String id, TextEditingValue value) =>
      _consecutiveQuoteEnters(id, value) == 2;

  bool _hasComposition(TextEditingValue value) =>
      value.isComposingRangeValid && !value.composing.isCollapsed;

  bool _handleQuoteKey(
    Map<String, dynamic> block,
    MarkController c, {
    required bool soft,
  }) {
    final value = c.value;
    final id = block['id'] as String;
    if (!soft && _shouldEndQuote(id, value)) {
      return _endQuote(block, c);
    }
    final selection = value.selection;
    final a = selection.isValid ? selection.start : value.text.length;
    final b = selection.isValid ? selection.end : value.text.length;
    final next = TextEditingValue(
      text: value.text.replaceRange(a, b, '\n'),
      selection: TextSelection.collapsed(offset: a + 1),
    );
    _rememberQuoteEnter(id, value, next, soft: soft);
    c.value = next;
    _ensureActiveBlockVisible();
    return true;
  }

  /// A software keyboard reports an edit, not a physical key. Recognize only
  /// a single newline replacing the old selection, never pasted paragraphs or
  /// composing edits. Defer a structural split until EditableText is done.
  TextEditingValue _formatQuoteInput(
    Map<String, dynamic> block,
    MarkController c,
    TextEditingValue oldValue,
    TextEditingValue nextValue,
  ) {
    final selection = oldValue.selection;
    if (_hasComposition(oldValue) ||
        _hasComposition(nextValue) ||
        !selection.isValid ||
        nextValue.selection !=
            TextSelection.collapsed(offset: selection.start + 1) ||
        oldValue.text.replaceRange(selection.start, selection.end, '\n') !=
            nextValue.text) {
      return nextValue;
    }
    final id = block['id'] as String;
    if (_shouldEndQuote(id, oldValue)) {
      _pendingQuoteEnter = null;
      final target = note;
      scheduleMicrotask(() {
        if (mounted &&
            identical(note, target) &&
            controllers[id] == c &&
            c.value == oldValue &&
            _canFind &&
            block['quote'] == true) {
          _endQuote(block, c);
        }
      });
      return oldValue;
    }
    _rememberQuoteEnter(id, oldValue, nextValue);
    return nextValue;
  }

  bool _endQuote(Map<String, dynamic> block, MarkController c) {
    final index = note.blocks.indexOf(block);
    final caret = c.selection.baseOffset;
    final text = c.text;
    if (index < 0 ||
        !c.selection.isCollapsed ||
        caret < 2 ||
        caret > text.length ||
        text.substring(caret - 2, caret) != '\n\n') {
      return false;
    }

    _pendingQuoteEnter = null;
    // Remove only the two Enter breaks that armed the exit and the existing
    // newline at a split, if any. Text to the right moves into the paragraph.
    final beforeEnd = caret - 2;
    final afterStart = caret < text.length && text[caret] == '\n'
        ? caret + 1
        : caret;
    final before = text.substring(0, beforeEnd);
    final after = text.substring(afterStart);
    final beforeMarks = _sliceMarks(c.marks, 0, beforeEnd);
    final afterMarks = _sliceMarks(c.marks, afterStart, text.length);
    final emptyQuote = before.isEmpty;
    final replacementText = emptyQuote ? after : before;
    final replacementMarks = emptyQuote ? afterMarks : beforeMarks;
    final targetNote = note;
    final paragraph = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': after,
      'marks': afterMarks,
    };

    setState(() {
      block['text'] = replacementText;
      block['marks'] = replacementMarks;
      if (emptyQuote) {
        block.remove('quote');
      } else {
        note.blocks.insert(index + 1, paragraph);
      }
      // Text and marks were already changed as one document operation. Do not
      // let the controller apply a second diff or save an intermediate state.
      c.marks = replacementMarks;
      c.previous = replacementText;
      c.value = TextEditingValue(
        text: replacementText,
        selection: TextSelection.collapsed(offset: emptyQuote ? 0 : beforeEnd),
      );
    });
    recordChange();

    if (!emptyQuote) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !identical(note, targetNote) ||
            !note.blocks.contains(paragraph) ||
            !_canFind) {
          return;
        }
        final id = paragraph['id'] as String;
        final controller = this.controller(paragraph);
        controller.selection = const TextSelection.collapsed(offset: 0);
        active = controller;
        activeId = id;
        focus(id).requestFocus();
        _ensureActiveBlockVisible();
      });
    }
    return true;
  }

  void insertSoftBreak([Map<String, dynamic>? target]) {
    final b = target ?? activeBlock;
    if (b == null) return;
    final id = b['id'] as String;
    final c = controller(b);
    final sel = c.selection;
    final a = sel.isValid ? sel.start : c.text.length;
    final e = sel.isValid ? sel.end : c.text.length;
    _softBreakBlockId = id;
    c.value = TextEditingValue(
      text: c.text.replaceRange(a, e, '\n'),
      selection: TextSelection.collapsed(offset: a + 1),
    );
    b['text'] = c.text;
    recordChange();
  }

  void _ensureActiveTextBlock() {
    if (active != null &&
        activeId != null &&
        note.blocks.any((b) => b['id'] == activeId)) {
      return;
    }
    var first = note.blocks
        .where((b) => b['type'] == 'text' || b['type'] == 'check')
        .firstOrNull;
    if (first == null) {
      first = <String, dynamic>{
        'id': uid(),
        'type': 'text',
        'text': '',
        'marks': <dynamic>[],
      };
      note.blocks.add(first);
    }
    active = controller(first);
    activeId = first['id'] as String;
    if (!active!.selection.isValid) {
      active!.restoreSelectionPreservingPending(
        TextSelection.collapsed(offset: active!.text.length),
      );
    }
  }

  void _restoreFocusAndSelection(String? id, TextSelection? sel) {
    if (id == null) return;
    final c = controllers[id];
    final f = focuses[id];
    if (c != null && sel != null && sel.isValid) {
      c.restoreSelectionPreservingPending(sel);
    }
    f?.requestFocus();
  }

  /// Splits a multi-line text block at `\n` boundaries into separate blocks while
  /// preserving formatting marks with adjusted offsets. Returns the block containing [caretOffset].
  Map<String, dynamic> _splitBlockIntoParagraphs(
    Map<String, dynamic> b, {
    int? caretOffset,
    bool stripHeadingFromRest = false,
  }) {
    final text = (b['text'] as String?) ?? '';
    if (!text.contains('\n')) return b;
    final idx = note.blocks.indexOf(b);
    if (idx < 0) return b;
    final rawMarks = (b['marks'] as List? ?? const [])
        .map((m) => Map<String, dynamic>.from(m as Map))
        .toList();
    final lines = text.split('\n');
    final newBlocks = <Map<String, dynamic>>[];
    int cursor = 0;
    Map<String, dynamic>? targetBlock;

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      final lineStart = cursor;
      final lineEnd = cursor + line.length;
      final lineMarks = <Map<String, dynamic>>[];
      for (final m in rawMarks) {
        final ma = m['a'] as int, mb = m['b'] as int;
        if (mb <= lineStart || ma >= lineEnd) continue;
        final s = m['s'] as String;
        if (stripHeadingFromRest &&
            i > 0 &&
            const ['title', 'heading', 'subheading'].contains(s)) {
          continue;
        }
        final na = (ma - lineStart).clamp(0, line.length);
        final nb = (mb - lineStart).clamp(0, line.length);
        if (nb > na) lineMarks.add({'a': na, 'b': nb, 's': s});
      }

      if (i == 0) {
        b['text'] = line;
        b['marks'] = lineMarks;
        final existingCtrl = controllers[b['id']];
        if (existingCtrl != null) {
          existingCtrl.marks = lineMarks;
          existingCtrl.value = TextEditingValue(
            text: line,
            selection: TextSelection.collapsed(offset: line.length),
          );
        }
        newBlocks.add(b);
      } else {
        final nb = <String, dynamic>{
          'id': uid(),
          'type': 'text',
          'text': line,
          'marks': lineMarks,
          if (b['indent'] != null) 'indent': b['indent'],
          if (b['align'] != null) 'align': b['align'],
          if (b['dir'] != null) 'dir': b['dir'],
        };
        newBlocks.add(nb);
      }

      if (caretOffset != null &&
          targetBlock == null &&
          caretOffset >= lineStart &&
          caretOffset <= lineEnd) {
        targetBlock = newBlocks.last;
      }
      cursor = lineEnd + 1; // +1 for '\n'
    }

    if (newBlocks.length > 1) {
      note.blocks.insertAll(idx + 1, newBlocks.skip(1));
    }
    return targetBlock ?? b;
  }

  /// When pressing Enter inside a heading/subheading/title block, moves trailing text
  /// into a fresh regular body block below so headings stay collapsible cleanly.
  bool _handleHeadingEnter(Map<String, dynamic> b, MarkController c) {
    if (b['type'] != 'text' || b['list'] != null) return false;
    if (!c.text.contains('\n')) return false;
    final lvl = SectionTree.levelOf(b);
    if (lvl > 2) return false;

    final rawText = c.text;
    final nl = rawText.indexOf('\n');
    final headText = rawText.substring(0, nl);
    final restText = rawText.substring(nl + 1);
    final idx = note.blocks.indexOf(b);
    if (idx < 0) return false;

    final headMarks = <Map<String, dynamic>>[];
    final restMarks = <Map<String, dynamic>>[];
    for (final m in c.marks) {
      final ma = m['a'] as int, mb = m['b'] as int;
      final s = m['s'] as String;
      if (ma < nl) {
        final nb = mb.clamp(0, nl);
        if (nb > ma) headMarks.add({'a': ma, 'b': nb, 's': s});
      }
      if (mb > nl + 1 && !const ['title', 'heading', 'subheading'].contains(s)) {
        final na = (ma - (nl + 1)).clamp(0, restText.length);
        final nb = (mb - (nl + 1)).clamp(0, restText.length);
        if (nb > na) restMarks.add({'a': na, 'b': nb, 's': s});
      }
    }

    b['text'] = headText;
    b['marks'] = headMarks;
    b['collapsed'] = false;
    c.marks = headMarks;
    c.typingOverride = false;
    c.pendingStyles.clear();
    c.value = TextEditingValue(
      text: headText,
      selection: TextSelection.collapsed(offset: headText.length),
    );

    final nextBlock = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': restText,
      'marks': restMarks,
    };
    note.blocks.insert(idx + 1, nextBlock);
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final nc = controller(nextBlock);
        nc.restoreSelectionPreservingPending(
          const TextSelection.collapsed(offset: 0),
        );
        active = nc;
        activeId = nextBlock['id'] as String;
        focus(nextBlock['id']).requestFocus();
      }
    });
    return true;
  }

  void format(String style) {
    _ensureActiveTextBlock();
    final savedId = activeId;
    final currentCtrl = active;
    final savedSel = currentCtrl == null
        ? null
        : (currentCtrl.selection.isValid
              ? currentCtrl.selection
              : currentCtrl.lastValidSelection);
    currentCtrl?.format(style);
    if (savedId != null) {
      final block = note.blocks.where((b) => b['id'] == savedId).firstOrNull;
      if (block != null && active != null) {
        block['marks'] = active!.marks;
        // If applying a heading/subheading to a multi-line block, split lines into
        // separate blocks so the heading can collapse the lines beneath it immediately.
        if (const ['title', 'heading', 'subheading'].contains(style) &&
            (block['text'] as String? ?? '').contains('\n')) {
          final carriedOverride = currentCtrl?.typingOverride ?? false;
          final carriedPending = Set<String>.from(
            currentCtrl?.pendingStyles ?? const <String>{},
          );
          final target = _splitBlockIntoParagraphs(
            block,
            caretOffset: savedSel?.baseOffset ?? 0,
          );
          final targetId = target['id'] as String;
          final targetCtrl = controller(target);
          if (carriedOverride) {
            targetCtrl.typingOverride = true;
            targetCtrl.pendingStyles
              ..clear()
              ..addAll(carriedPending);
          }
          active = targetCtrl;
          activeId = targetId;
          recordChange();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              targetCtrl.restoreSelectionPreservingPending(
                TextSelection.collapsed(offset: targetCtrl.text.length),
              );
              focus(targetId).requestFocus();
            }
          });
          return;
        }
        // If a heading/subheading is cleared to body/title, ensure it isn't left collapsed.
        if (!SectionTree.isCollapsible(block)) block.remove('collapsed');
        recordChange();
      }
      _restoreFocusAndSelection(savedId, savedSel);
    }
  }

  void removeActiveHighlight() {
    if(!_canFind)return;
    if(_rangeAnchor!=null && _rangeSlices.isNotEmpty) {
      _atomicEditDepth++;
      try {
        for(final block in _editableVisibleBlocks()) {
          final slice=_rangeSlices[block['id']];
          if(slice==null || slice.start==slice.end)continue;
          final c=controller(block);
          c.removeHighlight(range:TextSelection(baseOffset:slice.start,extentOffset:slice.end));
          block['marks']=c.marks;
        }
      } finally { _atomicEditDepth--; }
      recordChange();
      return;
    }
    final c=active;
    final id=activeId;
    if(c==null || id==null)return;
    final selected=c.selection.isValid?c.selection:c.lastValidSelection;
    if(!selected.isValid || selected.isCollapsed)return;
    c.removeHighlight(range:selected);
    final block=activeBlock;
    if(block!=null)block['marks']=c.marks;
    recordChange();
    _restoreFocusAndSelection(id,selected);
  }

  void clearActiveFormatting() {
    _ensureActiveTextBlock();
    final savedId = activeId;
    final savedSel = active?.selection;
    active?.clearFormatting();
    final b = activeBlock;
    if (b != null && active != null) {
      b['marks'] = active!.marks;
      b.remove('quote');
      b.remove('align');
      b.remove('dir');
      b.remove('collapsed');
      recordChange();
    }
    _restoreFocusAndSelection(savedId, savedSel);
  }

  void toggleQuote() {
    _ensureActiveTextBlock();
    final currentCtrl = active;
    final savedSel = currentCtrl == null
        ? null
        : (currentCtrl.selection.isValid
              ? currentCtrl.selection
              : currentCtrl.lastValidSelection);
    var b = activeBlock;
    if (b == null) return;
    if (b['type'] == 'text' && (b['text'] as String? ?? '').contains('\n')) {
      b = _splitBlockIntoParagraphs(
        b,
        caretOffset: savedSel?.baseOffset ?? 0,
      );
      final targetId = b['id'] as String;
      active = controller(b);
      activeId = targetId;
      setState(() {
        b!['quote'] = !(b['quote'] == true);
      });
      recordChange();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          final c = controllers[targetId];
          c?.restoreSelectionPreservingPending(
            TextSelection.collapsed(offset: c.text.length),
          );
          focus(targetId).requestFocus();
        }
      });
      return;
    }
    setState(() {
      b!['quote'] = !(b['quote'] == true);
    });
    recordChange();
    _restoreFocusAndSelection(b['id'] as String, savedSel);
  }

  void setAlignment(String align) {
    _ensureActiveTextBlock();
    final savedId = activeId;
    final savedSel = active?.selection;
    final b = activeBlock;
    if (b == null) return;
    setState(() {
      if (align == 'left') {
        b.remove('align');
      } else {
        b['align'] = align;
      }
    });
    recordChange();
    _restoreFocusAndSelection(savedId, savedSel);
  }

  void toggleDirection() {
    _ensureActiveTextBlock();
    final savedId = activeId;
    final savedSel = active?.selection;
    final b = activeBlock;
    if (b == null) return;
    setState(() {
      b['dir'] = b['dir'] == 'rtl' ? 'ltr' : 'rtl';
    });
    recordChange();
    _restoreFocusAndSelection(savedId, savedSel);
  }

  void toggleCollapse(Map<String, dynamic> b) {
    if (Platform.isAndroid) HapticFeedback.selectionClick();
    final willCollapse = !(b['collapsed'] == true);
    if (willCollapse &&
        b['type'] == 'text' &&
        (b['text'] as String? ?? '').contains('\n')) {
      // Legacy or pasted multi-line heading block: split lines below the heading
      // into a separate body block so collapsing hides them immediately.
      final idx = note.blocks.indexOf(b);
      if (idx >= 0) {
        final rawText = b['text'] as String;
        final nl = rawText.indexOf('\n');
        final headText = rawText.substring(0, nl);
        final restText = rawText.substring(nl + 1);
        final rawMarks = (b['marks'] as List? ?? const [])
            .map((m) => Map<String, dynamic>.from(m as Map))
            .toList();
        final headMarks = <Map<String, dynamic>>[];
        final restMarks = <Map<String, dynamic>>[];
        for (final m in rawMarks) {
          final ma = m['a'] as int, mb = m['b'] as int;
          final s = m['s'] as String;
          if (ma < nl) {
            final nb = mb.clamp(0, nl);
            if (nb > ma) headMarks.add({'a': ma, 'b': nb, 's': s});
          }
          if (mb > nl + 1 &&
              !const ['title', 'heading', 'subheading'].contains(s)) {
            final na = (ma - (nl + 1)).clamp(0, restText.length);
            final nb = (mb - (nl + 1)).clamp(0, restText.length);
            if (nb > na) restMarks.add({'a': na, 'b': nb, 's': s});
          }
        }
        b['text'] = headText;
        b['marks'] = headMarks;
        final existingCtrl = controllers[b['id']];
        if (existingCtrl != null) {
          existingCtrl.marks = headMarks;
          existingCtrl.value = TextEditingValue(
            text: headText,
            selection: TextSelection.collapsed(offset: headText.length),
          );
        }
        if (restText.isNotEmpty) {
          note.blocks.insert(idx + 1, {
            'id': uid(),
            'type': 'text',
            'text': restText,
            'marks': restMarks,
          });
        }
      }
    }
    setState(() {
      b['collapsed'] = willCollapse;
    });
    recordChange();
  }

  Future<void> copyRichSelection({
    bool silent = false,
    MarkController? controllerOverride,
  }) async {
    if (_selectedBlocks().isNotEmpty) {
      await _copyBlockRange();
      return;
    }
    final MarkController? c;
    if (controllerOverride != null) {
      c = controllerOverride;
    } else {
      _ensureActiveTextBlock();
      c = active;
    }
    if (c == null) return;
    final extracted = c.extractSelection();
    if (extracted.text.isEmpty) return;
    RichClipboard.store(extracted.text, extracted.marks);
    final html = RichClipboard.toHtml(extracted.text, extracted.marks);
    await Native.writeClipboardRich(extracted.text, html: html);
    if (!silent && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            lib.t('Copied with formatting', 'Скопировано с форматированием'),
          ),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  Future<void> cutRichSelection({
    MarkController? controllerOverride,
    Map<String, dynamic>? blockOverride,
  }) async {
    final MarkController? c;
    if (controllerOverride != null) {
      c = controllerOverride;
    } else {
      _ensureActiveTextBlock();
      c = active;
    }
    if (c == null || !c.selection.isValid || c.selection.isCollapsed) return;
    await copyRichSelection(silent: true, controllerOverride: c);
    c.insertTextWithMode('');
    final b = blockOverride ?? activeBlock;
    if (b != null) {
      b['text'] = c.text;
      b['marks'] = c.marks;
      recordChange();
    }
  }

  Future<void> _pasteBareLink(Map<String,dynamic> block, MarkController c,
      String url,List<Map<String,dynamic>> incoming) async {
    final start=c.selection.isValid?c.selection.start:c.text.length;
    final end=c.selection.isValid?c.selection.end:c.text.length;
    if(!_canFind || _hasComposition(c.value)) return;
    final style=LinkUtils.encodeExternal(url);
    final rich=incoming.where((m)=>!LinkUtils.isLinkStyle(m['s'] as String)).toList();
    // Inherit formatting at the insertion point for a plain standalone URL,
    // without accidentally inheriting another hyperlink's target.
    if(rich.isEmpty) {
      final current=c.marks.where((m)=>(m['a'] as int)<=start &&
          (m['b'] as int)>=end && !LinkUtils.isLinkStyle(m['s'] as String) &&
          !MarkController._isParagraphStyle(m['s'] as String));
      for(final mark in current) {
        rich.add({'a':0,'b':url.length,'s':mark['s']});
      }
    }
    void insert(String label,List<Map<String,dynamic>> marks) {
      _atomicEditDepth++;
      try {
        c.insertTextWithMode(label,insertedMarks:[
          ...marks,{'a':0,'b':label.length,'s':style},
        ]);
        block['text']=c.text;
        block['marks']=c.marks;
      } finally { _atomicEditDepth--; }
    }
    final documentBefore=document();
    insert(url,rich);
    recordChange();
    focus(block['id'] as String).requestFocus();
    await _completePastedLinkTitle(block,c,url,start,documentBefore);
  }

  Future<void> _completePastedLinkTitle(Map<String,dynamic> block,
      MarkController c,String url,int start,String documentBefore) async {
    final targetNote=note;
    final initialText=c.text;
    final style=LinkUtils.encodeExternal(url);
    final snapshot=document();
    final version=_restoreVersion;
    final historyLength=_history.length;
    // Do not request metadata for a protected note, even while unlocked.
    if(targetNote.locked || targetNote.deleted!=null || targetNote.purged) return;
    String? title;
    try {
      title=await (widget.linkTitleLookup??resolvePublicLinkTitle)(url);
    } catch (_) {
      return; // the URL already exists as a valid clickable inline link
    }
    final label=title?.trim()??'';
    if(label.isEmpty || label==url || !mounted || !identical(note,targetNote) ||
        targetNote.locked || !_canFind || _restoreVersion!=version ||
        !note.blocks.contains(block) || activeId!=block['id'] ||
        c.text!=initialText || _hasComposition(c.value) || _history.length!=historyLength ||
        _history.last!=snapshot || document()!=snapshot) return;
    final mark=LinkUtils.extractBlockLinks(block).where((l)=>l.start==start &&
        l.end==start+url.length && l.url==url && l.displayText==url).firstOrNull;
    if(mark==null)return;
    final kept=_sliceMarks(c.marks,start,start+url.length)
        .where((m)=>!LinkUtils.isLinkStyle(m['s'] as String) &&
            !MarkController._isParagraphStyle(m['s'] as String)).toList();
    int remap(int offset) {
      var at=offset*label.length~/url.length;
      if(at>0 && at<label.length) {
        final code=label.codeUnitAt(at);
        if(code>=0xdc00 && code<=0xdfff) at++;
      }
      return at;
    }
    final selection=c.selection;
    int mapCaret(int offset) {
      if(offset<=start)return offset;
      if(offset>=start+url.length)return offset+label.length-url.length;
      return start+remap(offset-start);
    }
    _atomicEditDepth++;
    try {
      c.selection=TextSelection(baseOffset:start,extentOffset:start+url.length);
      c.insertTextWithMode(label,insertedMarks:[
        for(final m in kept)
          if(remap(m['a'] as int)<remap(m['b'] as int))
            {...m,'a':remap(m['a'] as int),'b':remap(m['b'] as int)},
        {'a':0,'b':label.length,'s':style},
      ]);
      if(selection.isValid) c.selection=selection.copyWith(
        baseOffset:mapCaret(selection.baseOffset),
        extentOffset:mapCaret(selection.extentOffset),
      );
      block['text']=c.text;
      block['marks']=c.marks;
    } finally { _atomicEditDepth--; }
    // This is the completion of the same paste, not another user edit.
    if(snapshot!=documentBefore) {
      _history[_history.length-1]=document();
      widget.changed();
      if(mounted)setState((){});
    } else {
      recordChange();
    }
  }

  static bool _hasTableMarkup(String? html) =>
      html != null && RegExp(r'<table\b', caseSensitive: false).hasMatch(html);

  bool _isTableLiteralContext(Map<String, dynamic> block, MarkController c) {
    final selection = c.selection;
    final start = selection.isValid ? selection.start : c.text.length;
    final end = selection.isValid ? selection.end : start;
    return c.pendingStyles.contains('mono') || block['quote'] == true ||
        c.marks.any((m) =>
            (m['s'] == 'mono' || LinkUtils.isLinkStyle(m['s'] as String)) &&
            (start == end
                ? (m['a'] as int) <= start && (m['b'] as int) >= start
                : (m['a'] as int) < end && (m['b'] as int) > start));
  }

  Future<void> pasteWithMode(
    String mode, {
    Map<String, dynamic>? targetBlock,
    ({String text, String? html})? clipboard,
  }) async {
    if (!_canFind || _rangeAnchor != null) return;
    if (targetBlock == null) _ensureActiveTextBlock();
    final b = targetBlock ?? activeBlock;
    if (b == null) return;
    final targetNote = note;
    final c = controller(b);
    final savedValue = c.value;
    final restoreVersion = _restoreVersion;
    final clip = clipboard ?? await Native.readClipboardRich();
    if (!mounted || !identical(note, targetNote) || !_canFind ||
        _rangeAnchor != null || restoreVersion != _restoreVersion ||
        !note.blocks.contains(b) || c.value != savedValue ||
        _hasComposition(savedValue)) return;
    if (clip.text.isEmpty && (clip.html == null || clip.html!.isEmpty)) return;
    active=c;
    activeId=b['id'] as String;
    var text = clip.text;
    var marks = <Map<String, dynamic>>[];
    if (mode == 'original') {
      final literalTable = _isTableLiteralContext(b, c);
      final stored = RichClipboard.matchStored(text);
      final html = clip.html;
      final hasHtmlTable = _hasTableMarkup(html);
      // The DOM parser only accepts an entire, bounded, lossless table.
      // Prefer its verified cells/styles to a flattened text or bitmap flavor.
      final htmlTable = !literalTable && hasHtmlTable
          ? parseHtmlTable(html!, plainText: text.isEmpty ? null : text)
          : null;
      final table = htmlTable ??
          (!literalTable && !hasHtmlTable && stored == null
              ? parseTsvTable(text)
              : null);
      if (table != null &&
          _pasteMarkdownBlocks(b, c, [table.toBlock(id: uid())])) {
        return;
      }
      if (hasHtmlTable) {
        // Unsupported/mixed/over-limit HTML retains its original plain flavor.
        // If no plain flavor exists, keep the exact HTML as inert text rather
        // than concatenate unrelated cell values and lose boundaries.
        if (text.isEmpty) text = html!;
      } else if (stored != null) {
        marks = stored;
      } else {
        final normalizedPlain = text.replaceAll(RegExp(r'\r\n?'), '\n');
        // Rich clipboard HTML is inert, bounded formatting metadata. Strip
        // embedded/non-content elements and preserve readable block boundaries
        // for the rare clipboard which carries HTML without a plain flavour.
        final parsed = html != null && html.isNotEmpty &&
                html.length <= 2 * 1024 * 1024
            ? RichClipboard.parseHtml(
                html
                    .replaceAll(RegExp(
                      r'<(script|style|iframe|object|svg|template|head|noscript)\b[^>]*>[\s\S]*?</\1\s*>',
                      caseSensitive: false,
                    ), '')
                    .replaceAllMapped(RegExp(
                      r'</(?:li|h[1-6]|blockquote|pre|tr)\s*>',
                      caseSensitive: false,
                    ), (m) => '${m.group(0)}<br>'),
              )
            : null;
        // The actual plain clipboard may contain genuine Markdown which is
        // lost by a platform's flattened HTML representation. Prefer it.
        final candidateFragment = MarkdownImporter.parseClipboard(text);
        // An unsupported/mixed HTML table or literal code/link context must
        // never be reinterpreted as a different table using its flattened text.
        final fragment = (literalTable || hasHtmlTable) &&
                candidateFragment?.any((block) => block['type'] == 'table') == true
            ? null
            : candidateFragment;
        final single = fragment?.length == 1 ? fragment!.single : null;
        if (single != null && single['type'] != 'divider' &&
            single['type'] != 'table' && parsed != null &&
            single['text'] == parsed.text) {
          // A rendered HTML copy (e.g. <li><b>Text</b></li>) may expose
          // additional inline marks over exactly the native fragment's text.
          final combined = (single['marks'] as List<Map<String, dynamic>>);
          for (final m in parsed.marks) {
            if ((m['a'] as int) >= 0 &&
                (m['b'] as int) <= parsed.text.length &&
                (m['b'] as int) > (m['a'] as int) &&
                !combined.any((old) =>
                    old['a'] == m['a'] && old['b'] == m['b'] &&
                    old['s'] == m['s'])) {
              combined.add(Map<String, dynamic>.from(m));
            }
          }
        }
        if (single != null &&
            single['type'] == 'text' &&
            single['list'] == null &&
            single['quote'] != true &&
            !(single['marks'] as List).any((m) =>
                m['s'] == 'title' ||
                m['s'] == 'heading' || m['s'] == 'subheading') &&
            !normalizedPlain.contains('\n')) {
          text = single['text'] as String;
          marks = single['marks'] as List<Map<String, dynamic>>;
        } else if (fragment != null && _pasteMarkdownBlocks(b, c, fragment)) {
          return;
        } else if (parsed != null && parsed.text.isNotEmpty) {
          // Only use HTML marks when its actual text aligns. A flattened or
          // truncated HTML flavour must never discard part of the plain copy.
          if (text.isEmpty) {
            text = parsed.text;
            marks = [
              for (final m in parsed.marks)
                if ((m['a'] as int) >= 0 &&
                    (m['b'] as int) <= parsed.text.length &&
                    (m['b'] as int) > (m['a'] as int))
                  Map<String, dynamic>.from(m),
            ];
          } else {
            final at = normalizedPlain.indexOf(parsed.text);
            if (at >= 0 &&
                normalizedPlain.substring(0, at).trim().isEmpty &&
                normalizedPlain.substring(at + parsed.text.length).trim().isEmpty) {
              text = normalizedPlain;
              marks = [
                for (final m in parsed.marks)
                  if ((m['a'] as int) >= 0 &&
                      (m['b'] as int) <= parsed.text.length &&
                      (m['b'] as int) > (m['a'] as int))
                    {...m, 'a': (m['a'] as int) + at, 'b': (m['b'] as int) + at},
              ];
            }
          }
        }
      }
    }
    // Empty/unsupported HTML is not a request to delete the selection.
    if (text.isEmpty) return;
    final raw=clip.text.trim();
    if(mode=='original' && text.trim()==raw &&
        RegExp(r'^https?://[^\s]+$',caseSensitive:false).hasMatch(raw) &&
        !marks.any((m)=>LinkUtils.isLinkStyle(m['s'] as String) &&
          m['s']!=LinkUtils.encodeExternal(raw))) {
      await _pasteBareLink(b,c,raw,marks);
      return;
    }
    if (mode == 'original' &&
        Theme.of(context).platform == TargetPlatform.android &&
        _pasteListBlocks(b, c, text, marks)) {
      return;
    }

    c.insertTextWithMode(
      text,
      insertedMarks: marks,
      matchCurrentStyle: mode == 'match',
    );
    b['text'] = c.text;
    b['marks'] = c.marks;
    recordChange();
    focus(b['id'] as String).requestFocus();
  }

  bool _pasteMarkdownBlocks(
    Map<String, dynamic> block,
    MarkController current,
    List<Map<String, dynamic>> fragment, {
    TextEditingValue? originalValue,
    List<Map<String, dynamic>>? originalMarks,
  }) {
    final index = note.blocks.indexOf(block);
    if (index < 0 || _hasComposition(current.value)) return false;
    final source = originalValue?.text ?? current.text;
    final selection = originalValue?.selection ?? current.selection;
    final start = selection.isValid ? selection.start.clamp(0, source.length) : source.length;
    final end = selection.isValid ? selection.end.clamp(start, source.length) : start;
    final replacement = <Map<String, dynamic>>[];

    Map<String, dynamic> originalSlice(int from, int to) => {
      ...block,
      'id': uid(),
      'text': source.substring(from, to),
      'marks': _sliceMarks(originalMarks ?? current.marks, from, to),
    };
    if (start > 0) replacement.add(originalSlice(0, start));
    replacement.addAll(fragment);
    var caretBlock = replacement.length - 1;
    var caret = (replacement[caretBlock]['text'] as String?)?.length ?? 0;
    if (end < source.length) {
      final suffix = originalSlice(end, source.length);
      suffix.remove('collapsed');
      replacement.add(suffix);
    }
    if (replacement[caretBlock]['type'] != 'text' &&
        replacement[caretBlock]['type'] != 'check') {
      caretBlock++;
      if (caretBlock == replacement.length) {
        replacement.add({'id': uid(), 'type': 'text', 'text': '',
          'marks': <Map<String, dynamic>>[]});
      }
      caret = 0;
    }

    final first = replacement.first;
    first['id'] = block['id'];
    final targetNote = note;
    final restoreVersion = _restoreVersion;
    setState(() {
      block
        ..clear()
        ..addAll(first);
      note.blocks.insertAll(index + 1, replacement.skip(1));
      current.marks = (first['marks'] as List<Map<String, dynamic>>?) ?? [];
      current.previous = (first['text'] as String?) ?? '';
      current.value = TextEditingValue(
        text: current.previous,
        selection: TextSelection.collapsed(offset: caretBlock == 0 ? caret : 0),
      );
    });
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(note, targetNote) || !_canFind ||
          restoreVersion != _restoreVersion || !note.blocks.contains(block)) return;
      final target = caretBlock == 0 ? block : replacement[caretBlock];
      if (!note.blocks.contains(target)) return;
      activeId = target['id'] as String;
      active = controller(target)..selection = TextSelection.collapsed(offset: caret);
      focus(activeId!).requestFocus();
      _ensureActiveBlockVisible();
    });
    return true;
  }

  bool _pasteListBlocks(
    Map<String, dynamic> block,
    MarkController current,
    String text,
    List<Map<String, dynamic>> marks,
  ) {
    if (block['quote'] == true || text.isEmpty) return false;
    final start = current.selection.isValid
        ? current.selection.start
        : current.text.length;
    final end = current.selection.isValid ? current.selection.end : start;
    final insertionEnd = start + text.length;
    final combined = current.text.replaceRange(start, end, text);
    final lines = <({int start, int end, PastedListPrefix? prefix})>[];
    var lineStart = 0;
    final breaks = RegExp(r'\r\n?|\n').allMatches(combined);
    for (final separator in [...breaks, null]) {
      final lineEnd = separator?.start ?? combined.length;
      final prefix = lineStart >= start && lineStart < insertionEnd
          ? ListUtils.detectPastedListPrefix(
              combined.substring(
                lineStart,
                lineEnd.clamp(lineStart, insertionEnd),
              ),
            )
          : null;
      lines.add((start: lineStart, end: lineEnd, prefix: prefix));
      lineStart = separator?.end ?? combined.length;
    }
    if (!lines.any((line) => line.prefix != null)) return false;

    // Prepare the result without sending an intermediate plain-text save or
    // leaving a second undo step for the formatting conversion.
    final staged = MarkController(current.text, current.marks)
      ..selection = current.selection
      ..insertTextWithMode(text, insertedMarks: marks);
    final replacement = <Map<String, dynamic>>[];
    var caretBlock = 0;
    var caret = 0;
    for (final line in lines) {
      final first = replacement.isEmpty;
      final prefix = line.prefix;
      final contentStart = line.start + (prefix?.length ?? 0);
      final keepsOriginalStyle =
          prefix == null && (first || line.end > insertionEnd);
      final next = <String, dynamic>{
        if (keepsOriginalStyle) ...block,
        'id': first ? block['id'] : uid(),
        'type': prefix?.kind == 'check'
            ? 'check'
            : keepsOriginalStyle
            ? block['type']
            : 'text',
        if (block['align'] != null) 'align': block['align'],
        if (block['dir'] != null) 'dir': block['dir'],
        if (prefix != null) ...{
          if (prefix.kind == 'check')
            'done': prefix.done
          else
            'list': prefix.kind,
          if (prefix.indent > 0) 'indent': prefix.indent,
        },
        'text': combined.substring(contentStart, line.end),
        'marks': _sliceMarks(staged.marks, contentStart, line.end),
      };
      if (!first) next.remove('collapsed');
      if (insertionEnd >= line.start && insertionEnd <= line.end) {
        caretBlock = replacement.length;
        caret = insertionEnd.clamp(contentStart, line.end) - contentStart;
      }
      replacement.add(next);
    }
    staged.dispose();
    final index = note.blocks.indexOf(block);
    if (index < 0) return false;
    final first = replacement.first;
    setState(() {
      block
        ..clear()
        ..addAll(first);
      note.blocks.insertAll(index + 1, replacement.skip(1));
      current.marks = first['marks'] as List<Map<String, dynamic>>;
      current.previous = first['text'] as String;
      current.value = TextEditingValue(
        text: current.previous,
        selection: TextSelection.collapsed(offset: caretBlock == 0 ? caret : 0),
      );
    });
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !note.blocks.contains(block)) return;
      final target = caretBlock == 0 ? block : replacement[caretBlock];
      if (!note.blocks.contains(target)) return;
      activeId = target['id'] as String;
      active = controller(target)
        ..selection = TextSelection.collapsed(offset: caret);
      focus(activeId!).requestFocus();
      _ensureActiveBlockVisible();
    });
    return true;
  }

  Future<void> insertEmoji() async {
    _ensureActiveTextBlock();
    final savedId = activeId;
    final savedSel = active?.selection;
    final sym = await showEmojiAndSymbolPicker(context, lib);
    if (sym != null && savedId != null) {
      final c = controllers[savedId];
      if (c != null) {
        if (savedSel != null && savedSel.isValid) c.selection = savedSel;
        c.insertTextWithMode(sym, matchCurrentStyle: true);
        final b = note.blocks.where((x) => x['id'] == savedId).firstOrNull;
        if (b != null) {
          b['text'] = c.text;
          b['marks'] = c.marks;
          recordChange();
        }
      }
    }
    if (savedId != null) focuses[savedId]?.requestFocus();
  }

  Future<void> runSpellcheckDialog() async {
    _ensureActiveTextBlock();
    final savedId = activeId;
    final c = active;
    if (c == null || savedId == null) return;
    final issues = await Native.spellCheck(
      c.text,
      lang: lib.ru ? 'ru-RU' : 'en-US',
      dictionary: lib.customDictionary,
    );
    if (!mounted) return;
    await showSpellcheckDialog(
      context: context,
      lib: lib,
      text: c.text,
      issues: issues,
      onReplace: (start, len, rep) {
        final end = (start + len).clamp(0, c.text.length);
        final next = c.text.replaceRange(start.clamp(0, end), end, rep);
        c.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: start + rep.length),
        );
      },
      onAddToDictionary: (word) async {
        await lib.addDictionaryWord(word);
        await Native.addDictionaryWord(
          word,
          lang: lib.ru ? 'ru-RU' : 'en-US',
        );
        final block = note.blocks.where((b) => b['id'] == savedId).firstOrNull;
        if (block != null) _scheduleSpellCheck(block, c);
      },
    );
  }

  Future<void> translateSelection() async {
    _ensureActiveTextBlock();
    final savedId = activeId;
    final c = active;
    if (c == null || savedId == null) return;
    final extracted = c.extractSelection();
    final sourceText = extracted.text.trim().isNotEmpty
        ? extracted.text
        : c.text.trim();
    if (sourceText.isEmpty) return;
    final translated = await showTranslateSelectionDialog(
      context: context,
      lib: lib,
      selectedText: sourceText,
    );
    if (translated != null && translated.isNotEmpty) {
      if (extracted.text.isNotEmpty) {
        c.insertTextWithMode(translated, matchCurrentStyle: true);
      } else {
        c.value = TextEditingValue(
          text: translated,
          selection: TextSelection.collapsed(offset: translated.length),
        );
      }
      final b = note.blocks.where((x) => x['id'] == savedId).firstOrNull;
      if (b != null) {
        b['text'] = c.text;
        b['marks'] = c.marks;
        recordChange();
      }
    }
    focuses[savedId]?.requestFocus();
  }

  Future<void> triggerDictation() async {
    _ensureActiveTextBlock();
    if (activeId != null) focuses[activeId]?.requestFocus();
    final ok = await Native.startDictation();
    if (!ok && mounted) {
      error(
        lib.t(
          'Windows Voice Typing could not be activated.',
          'Не удалось запустить системную диктовку Windows.',
        ),
      );
    }
  }

  void add(String type) {
    final block = <String, dynamic>{'id': uid(), 'type': type};
    switch (type) {
      case 'text':
      case 'check':
        block['text'] = '';
        block['marks'] = [];
        block['done'] = false;
      case 'table':
        block['cells'] = [
          ['', ''],
          ['', ''],
        ];
      case 'drawing':
        block['strokes'] = <dynamic>[];
      case 'divider':
        break;
    }
    // The writable paragraph after a divider is the insertion point, not a
    // spacer. Use the same paragraph split and caret semantics as paste.
    if (type == 'table') {
      final anchor = activeBlock;
      final index = anchor == null ? -1 : note.blocks.indexOf(anchor);
      if (anchor != null && anchor['type'] == 'text' && index > 0 &&
          note.blocks[index - 1]['type'] == 'divider') {
        final current = controller(anchor);
        if (_hasComposition(current.value)) return;
        if (_pasteMarkdownBlocks(anchor, current, [block])) return;
      }
    }
    final insertIdx = activeId == null
        ? note.blocks.length
        : (note.blocks.indexWhere((b) => b['id'] == activeId) + 1)
            .clamp(0, note.blocks.length);
    setState(() {
      if (type == 'divider') {
        note.blocks.insert(insertIdx, block);
        // Ensure a writable text block exists right after a divider at the end.
        if (insertIdx == note.blocks.length - 1) {
          note.blocks.add({
            'id': uid(),
            'type': 'text',
            'text': '',
            'marks': <dynamic>[],
          });
        }
      } else {
        note.blocks.add(block);
      }
    });
    recordChange();
    if (type == 'drawing') {
      draw(block);
    } else if (type == 'text' || type == 'check') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        focus(block['id']).requestFocus();
      });
    } else if (type == 'divider') {
      final after = note.blocks[insertIdx + 1];
      if (after['type'] == 'text') {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          focus(after['id']).requestFocus();
        });
      }
    }
  }

  Future<void> recordVoiceNote() async {
    if (_voiceDialogOpen || !_voiceAudio.supported || note.locked || !_canFind) return;
    final targetNote = note;
    final targetBlock = activeId;
    bool allowed() => mounted && identical(note, targetNote) &&
        !targetNote.locked && !targetNote.purged && targetNote.deleted == null;
    _voiceDialogOpen = true;
    VoiceClip? clip;
    try {
      clip = await showDialog<VoiceClip>(
        context: context,
        barrierDismissible: false,
        builder: (_) => VoiceRecorderDialog(backend: _voiceAudio,
          translate: lib.t, isAllowed: allowed),
      );
    } finally { _voiceDialogOpen = false; }
    if (clip == null || !allowed()) return;
    final timestamp = DateTime.now().toIso8601String().substring(0, 19)
        .replaceAll('T', ' ').replaceAll(':', '-');
    final name = '${lib.t('Voice note', 'Голосовая заметка')} $timestamp.m4a';
    final index = targetNote.blocks.indexWhere((b) => b['id'] == targetBlock);
    _insertAttachments([(name: name, data: clip.data)],
        index: index < 0 ? targetNote.blocks.length : index + 1,
        voiceMetadata: {'voiceDurationMs': clip.durationMs});
  }

  Future<void> attach() async {
    try {
      final file = await Native.pick();
      if (file == null || !mounted) return;
      final data = file['data'] as String;
      if (data.length > 35 * 1024 * 1024) {
        throw StateError(
          lib.t(
            'Choose a file smaller than 25 MB.',
            'Выберите файл меньше 25 МБ.',
          ),
        );
      }
      if ((file['name'] as String).toLowerCase().endsWith('.folio')) {
        await lib.merge(
          Map<String, dynamic>.from(
            jsonDecode(utf8.decode(base64Decode(data))),
          ),
        );
        return;
      }
      _insertAttachment(file, index: note.blocks.length);
    } catch (e) {
      error(e);
    }
  }

  void error(Object e) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> draw(Map<String, dynamic> block) async {
    final result = await showDialog<List<dynamic>>(
      context: context,
      builder: (_) => InkSheet(strokes: block['strokes'] ?? [], ru: lib.ru),
    );
    if (result != null && mounted) {
      setState(() => block['strokes'] = result);
      recordChange();
    }
  }

  Map<String, dynamic>? get activeBlock =>
      note.blocks.where((b) => b['id'] == activeId).firstOrNull;

  void _setListKind(Map<String, dynamic> block, String kind) {
    if (kind == 'check') {
      final done = block['type'] == 'check' && block['done'] == true;
      block['type'] = 'check';
      block.remove('list');
      block['done'] = done;
    } else {
      block['type'] = 'text';
      block.remove('done');
      block['list'] = kind;
    }
  }

  void _restoreListRange(_ListPoint anchor, _ListPoint extent, bool whole) {
    final version = _restoreVersion;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || version != _restoreVersion || !_canFind) return;
      _extendRange(anchor, extent, selectWholeItems: whole);
      focus(anchor.id).requestFocus();
    });
  }

  // Return false only for a caret: keep each command's original fallback.
  // The focused field can have a collapsed selection within a document range.
  bool _formatSelectedLines(String kind) {
    if (!_canFind) return true;
    final slices = {..._rangeSlices};
    var anchor = _rangeAnchor;
    var extent = _rangeExtent;
    final whole = _includeEmptyRangeEnd;
    if (anchor == null || extent == null) {
      final id = activeId;
      final selection = active?.selection;
      if (id == null || selection == null || !selection.isValid ||
          selection.isCollapsed) return false;
      anchor = (id: id, offset: selection.baseOffset);
      extent = (id: id, offset: selection.extentOffset);
      slices[id] = (start: selection.start, end: selection.end, wholeItem: false);
    }
    final originalAnchor = anchor;
    final originalExtent = extent;
    var newAnchor = originalAnchor;
    var newExtent = originalExtent;
    final visible = _editableVisibleBlocks().map((b) => b['id']).toSet();
    if (!visible.containsAll(slices.keys)) return true;

    final result = <Map<String, dynamic>>[];
    final selected = <Map<String, dynamic>>[];
    for (final block in note.blocks) {
      final id = block['id'] as String;
      final slice = slices[id];
      if (slice == null ||
          (slice.start == slice.end && !slice.wholeItem &&
              (id == slices.keys.last || slice.start != 0))) {
        result.add(block);
        continue;
      }
      final c = controller(block);
      if (c.value.isComposingRangeValid && !c.value.composing.isCollapsed) {
        return true;
      }
      final text = c.text;
      if (slice.end > text.length) return true;

      // Split only at explicit newlines in the selected span. The untouched
      // prefix and suffix each remain a single block, including blank lines.
      void emit(int from, int to, {bool format = false}) {
        final newId = from == 0 ? id : uid();
        final part = <String, dynamic>{
          ...block,
          'id': newId,
          'text': text.substring(from, to),
          'marks': _sliceMarks(c.marks, from, to),
        };
        result.add(part);
        if (format) selected.add(part);
        if (originalAnchor.id == id && originalAnchor.offset >= from && originalAnchor.offset <= to) {
          newAnchor = (id: newId, offset: originalAnchor.offset - from);
        }
        if (originalExtent.id == id && originalExtent.offset >= from && originalExtent.offset <= to) {
          newExtent = (id: newId, offset: originalExtent.offset - from);
        }
      }

      var from = slice.start == 0 ? 0 : text.lastIndexOf('\n', slice.start - 1) + 1;
      if (from > 0) emit(0, from - 1);
      while (true) {
        final newline = text.indexOf('\n', from);
        emit(from, newline < 0 ? text.length : newline, format: true);
        if (newline < 0) break;
        from = newline + 1;
        if (from >= slice.end) {
          emit(from, text.length);
          break;
        }
      }
    }
    if (selected.isEmpty) return true;
    final remove = kind != 'check' && selected.every((b) => b['list'] == kind);
    for (final part in selected) {
      if (remove) {
        part.remove('list');
      } else {
        _setListKind(part, kind);
      }
    }
    note.blocks = result;
    restoreSnapshot(document());
    recordChange();
    _restoreListRange(newAnchor, newExtent, whole);
    return true;
  }

  void listStyle(String kind) {
    if (_formatSelectedLines(kind)) return;
    _ensureActiveTextBlock();
    final b = activeBlock;
    if (b == null) {
      add('text');
      return;
    }
    final text = (b['text'] as String?) ?? '';
    // Convert multi-line text block into separate list items automatically!
    if (b['type'] == 'text' && b['list'] == null && text.contains('\n')) {
      final idx = note.blocks.indexOf(b);
      if (idx >= 0) {
        final lines = text.split('\n');
        b['text'] = lines.first;
        b['list'] = kind;
        final existingCtrl = controllers[b['id']];
        if (existingCtrl != null) {
          existingCtrl.value = TextEditingValue(
            text: lines.first,
            selection: TextSelection.collapsed(offset: lines.first.length),
          );
        }
        final extra = [
          for (final line in lines.skip(1))
            <String, dynamic>{
              'id': uid(),
              'type': 'text',
              'list': kind,
              'indent': b['indent'] ?? 0,
              'text': line,
              'marks': <dynamic>[],
            },
        ];
        note.blocks.insertAll(idx + 1, extra);
        recordChange();
        return;
      }
    }
    setState(() {
      if (b['type'] == 'check') {
        b['type'] = 'text';
        b.remove('done');
        b['list'] = kind;
      } else {
        b['list'] = b['list'] == kind ? null : kind;
      }
    });
    recordChange();
  }

  /// Convert the logical line at the caret rather than append a new block.
  /// A selection spanning several lines uses the existing range conversion.
  void convertTextToChecklist() {
    if (_formatSelectedLines('check')) return;
    _ensureActiveTextBlock();
    final block = activeBlock;
    if (block == null || !const ['text','check'].contains(block['type'])) {
      final anchor = note.blocks.indexOf(block ?? {});
      final inserted = <String,dynamic>{
        'id':uid(),'type':'check','done':false,'text':'','marks':<dynamic>[],
      };
      note.blocks.insert(anchor < 0 ? note.blocks.length : anchor+1, inserted);
      recordChange();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if(!mounted || !note.blocks.contains(inserted))return;
        active=controller(inserted);activeId=inserted['id'] as String;
        focus(activeId!).requestFocus();
      });
      return;
    }
    final c = controller(block);
    if (_hasComposition(c.value)) return;
    if (block['type'] == 'check') return; // already a checklist, keep its state.
    final index = note.blocks.indexOf(block);
    if(index<0)return;
    final text = c.text;
    final sel = c.selection.isValid ? c.selection : c.lastValidSelection;
    final caret = sel.extentOffset.clamp(0,text.length);
    final start = caret == 0 ? 0 : text.lastIndexOf('\n',caret-1)+1;
    final newline = text.indexOf('\n',caret);
    final end = newline < 0 ? text.length : newline;
    final before = start > 0;
    final after = end < text.length;
    final originalMarks=List<Map<String,dynamic>>.from(c.marks);
    final id=block['id'] as String;
    Map<String,dynamic> part(int from,int to,{required String partId}) => {
      ...block, 'id':partId, 'text':text.substring(from,to),
      'marks':_sliceMarks(originalMarks,from,to),
    };
    // Retain the original block ID for the first logical segment (existing
    // backlinks must not be redirected to another paragraph).
    final target=part(start,end,partId:before?uid():id);
    _setListKind(target,'check');
    target.remove('quote');
    final lead=before?part(0,start-1,partId:id):null;
    final tail=after?part(end+1,text.length,partId:uid()):null;
    final replacement=<Map<String,dynamic>>[
      if(lead!=null)lead,target,if(tail!=null)tail,
    ];
    _atomicEditDepth++;
    try {
      final first=replacement.first;
      // Preserve the live instance/controller for its stable first segment.
      block..clear()..addAll(first);
      replacement[0]=block;
      final current=before?target:block;
      c.previous=block['text'] as String;
      c.marks=List<Map<String,dynamic>>.from(block['marks'] as List);
      c.value=TextEditingValue(text:c.previous,
          selection:TextSelection.collapsed(offset:before?c.previous.length:caret-start));
      note.blocks.replaceRange(index,index+1,replacement);
      active=controller(current);
      activeId=current['id'] as String;
      active!.restoreSelectionPreservingPending(
        TextSelection.collapsed(offset:caret-start));
    } finally {_atomicEditDepth--;}
    recordChange();
    final targetId=activeId!;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if(!mounted || activeId!=targetId)return;
      focus(targetId).requestFocus();
      _ensureActiveBlockVisible();
    });
  }

  void toggleCheckItem(Map<String, dynamic> b, [bool? value]) {
    if (b['type'] != 'check') return;
    final idx = note.blocks.indexOf(b);
    setState(() {
      b['done'] = value ?? !(b['done'] == true);
      if (lib.autoSortChecklists && idx >= 0) {
        ChecklistUtils.sortContiguousRun(note.blocks, idx);
      }
    });
    recordChange();
  }

  void toggleActiveCheckItem() {
    final b = activeBlock;
    if (b != null && b['type'] == 'check') {
      toggleCheckItem(b);
    }
  }

  void setAllChecklists(bool done) {
    if (ChecklistUtils.setAll(note.blocks, done)) {
      recordChange();
    }
  }

  void moveActiveBlock(int delta) {
    final b = activeBlock;
    if (b == null || b['type'] == 'divider') return;
    final idx = note.blocks.indexOf(b);
    final next = ListUtils.moveBlock(note.blocks, idx, delta);
    if (next != idx) {
      recordChange();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) focus(b['id'] as String).requestFocus();
      });
    }
  }

  void convertTextToTable() {
    _ensureActiveTextBlock();
    final b = activeBlock;
    if (b == null || b['type'] != 'text') {
      add('table');
      return;
    }
    final text = (b['text'] as String?) ?? '';
    final cells = TableUtils.textToCells(text);
    final idx = note.blocks.indexOf(b);
    if (idx < 0) return;
    setState(() {
      note.blocks[idx] = {
        'id': uid(),
        'type': 'table',
        'cells': cells,
      };
    });
    recordChange();
  }

  void convertTableToText(Map<String, dynamic> tableBlock) {
    final idx = note.blocks.indexOf(tableBlock);
    if (idx < 0) return;
    final text = TableUtils.cellsToText(TableUtils.cellsOf(tableBlock));
    final newBlock = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': text,
      'marks': <dynamic>[],
    };
    setState(() {
      note.blocks[idx] = newBlock;
    });
    recordChange();
  }

  void indent(int delta) {
    final b = activeBlock;
    if (b == null) return;
    setState(() {
      b['indent'] = ((b['indent'] as int? ?? 0) + delta).clamp(0, 5);
    });
    recordChange();
  }

  Timer? _visualPrefixTimer;
  ({Map<String,dynamic> block, MarkController ctrl, int start, String lead})? _deferredVisual;

  void _scheduleVisualCommit(Map<String,dynamic> b,MarkController c,int start,String lead) {
    final pending=(block:b,ctrl:c,start:start,lead:lead);
    _deferredVisual=pending;
    _visualPrefixTimer?.cancel();
    _visualPrefixTimer=Timer(const Duration(milliseconds:130),() {
      if(!mounted || _deferredVisual!=pending)return;
      // Do not touch preedit or abandon a pending marker while the IME is
      // composing. Its commit will come back through the same formatter.
      if(_hasComposition(c.value))return;
      _deferredVisual=null;
      final raw=c.text;
      if(!note.blocks.contains(b)||!c.selection.isValid ||
          !c.selection.isCollapsed || !raw.startsWith(lead) || start>raw.length)return;
      final nl=raw.indexOf('\n',start);
      final end=nl<0?raw.length:nl;
      final line=raw.substring(start,end);
      final list=ListUtils.detectAutoListPrefix(line);
      final other=RegExp(r'^(#{1,3}|>) ').firstMatch(line);
      final kind=list?.kind ?? const {'#':'title','##':'heading','###':'subheading','>':'quote'}[other?[1]];
      if(kind==null)return;
      final n=list?.prefixLength??other!.end;
      final caret=c.selection.extentOffset;
      if(caret<start+n)return;
      final task=kind=='check'||kind=='checked';
      final heading=kind=='title'||kind=='heading'||kind=='subheading';
      final idx=note.blocks.indexOf(b);
      final oldMarks=List<Map<String,dynamic>>.from(c.marks);
      final first=<String,dynamic>{...b,'id':uid(),'text':raw.substring(0,start-1),
          'marks':_sliceMarks(oldMarks,0,start-1)};
      final segment=raw.substring(start+n,end);
      final marks=_sliceMarks(oldMarks,start+n,end);
      if(heading&&segment.isNotEmpty)marks.add({'a':0,'b':segment.length,'s':kind});
      final activeLine=caret<=end;
      final converted=<String,dynamic>{...b,'id':activeLine?b['id']:uid(),
        'type':task?'check':'text','list':kind=='bullet'||kind=='number'?kind:null,
        if(task)'done':kind=='checked', if(kind=='quote')'quote':true,
        'text':segment,'marks':marks};
      // Keep later edits/newlines as typed. A fast Enter after a list marker
      // starts a native new item, preserving every character and mark.
      final trail=nl<0?null:<String,dynamic>{...b,'id':activeLine?uid():b['id'],
        'type':task?'check':'text','list':kind=='bullet'||kind=='number'?kind:null,
        if(task)'done':false,'text':raw.substring(nl+1),
        'marks':_sliceMarks(oldMarks,nl+1,raw.length)};
      final target=activeLine?converted:trail!;
      final activeText=target['text'] as String;
      final pos=(activeLine?caret-start-n:caret-end-1).clamp(0,activeText.length);
      _atomicEditDepth++;
      try {
        note.blocks.insert(idx,first);
        if(!activeLine)note.blocks.insert(idx+1,converted);
        b.addAll(target);
        if(activeLine && trail!=null)note.blocks.insert(idx+2,trail);
        c.previous=activeText;c.marks=List<Map<String,dynamic>>.from(target['marks'] as List);
        c.value=TextEditingValue(text:activeText,selection:TextSelection.collapsed(offset:pos));
        if(activeLine && heading && segment.isEmpty) {
          c.pendingStyles..clear()..add(kind);c.typingOverride=true;
        }
      } finally {_atomicEditDepth--;}
      recordChange();
    });
  }

  /// Return the consumed prefix as the committed IME edit itself. Updating
  /// the controller later in onChanged races a fast Android hardware/IME
  /// event stream: the character immediately after "- " could be lost.
  TextEditingValue? _formatInitialListPrefix(Map<String,dynamic> block,
      MarkController c,TextEditingValue old,TextEditingValue next) {
    final pending=_deferredVisual;
    if(pending!=null && identical(pending.ctrl,c)) {
      if(next.text.startsWith(pending.lead) && next.selection.isValid &&
          next.selection.start>=pending.start) {
        _scheduleVisualCommit(block,c,pending.start,pending.lead);
        return next;
      }
      _visualPrefixTimer?.cancel();_deferredVisual=null;
    }
    if(block['type']!='text' || block['quote']==true ||
       !next.selection.isValid || !next.selection.isCollapsed ||
       _hasComposition(next) || next.text==old.text ||
       next.selection.extentOffset!=next.text.length ||
       c.pendingStyles.contains('mono') || SectionTree.levelOf(block)!=99) return null;
    final start=next.text.lastIndexOf('\n')+1;
    final marker=next.text.substring(start);
    if(c.marks.any((m)=>(m['b'] as int)>start &&
        (m['s']=='mono'||LinkUtils.isLinkStyle(m['s'] as String))))return null;
    String? kind;
    if(block['list']=='bullet' && start==0) {
      if(marker=='[ ] ')kind='check';
      if(marker.toLowerCase()=='[x] ')kind='checked';
    } else if(block['list']==null) {
      final hit=ListUtils.detectAutoListPrefix(marker);
      if(hit?.prefixLength==marker.length) kind=hit?.kind;
      kind ??= const {'> ':'quote','# ':'title','## ':'heading','### ':'subheading'}[marker];
    }
    if(kind==null)return null;
    if(start>0 && Theme.of(context).platform==TargetPlatform.android) {
      // Android hardware events may arrive with the old paragraph offsets
      // while the platform is still acknowledging a large replacement. Keep
      // the entire input untouched until this short burst has gone quiet.
      _scheduleVisualCommit(block,c,start,next.text.substring(0,start));
      return next;
    }
    if(start>0) {
      final index=note.blocks.indexOf(block);
      if(index<0)return null;
      // Keep the live block/controller/focus on the *current* line. Moving
      // focus to a newly built TextField on the next frame loses queued keys
      // on Android; the previous plain text gets its own intact native block.
      final previous=<String,dynamic>{...block,'id':uid(),'text':next.text.substring(0,start-1),
          'marks':_sliceMarks(c.marks,0,start-1)};
      note.blocks.insert(index,previous);
      c.marks=<Map<String,dynamic>>[];
    }
    final task=kind=='check'||kind=='checked';
    block['type']=task?'check':'text';
    block['list']=kind=='bullet'||kind=='number'?kind:null;
    if(kind=='quote')block['quote']=true;
    if(kind=='title'||kind=='heading'||kind=='subheading') {
      c.pendingStyles..clear()..add(kind);
      c.typingOverride=true;
    }
    if(task)block['done']=kind=='checked';
    // Flutter applies the returned value and sends it back through its single
    // platform editing transaction; do not mutate c.value here.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if(mounted && note.blocks.contains(block)) recordChange();
    });
    return const TextEditingValue(text:'',selection:TextSelection.collapsed(offset:0));
  }

  bool _applyVisualInput(Map<String,dynamic> b,MarkController c) {
    if(_hasComposition(c.value)) return false;
    if(handleAutoDividerShortcut(b,c) || handleAutoListShortcut(b,c))return true;
    final res=VisualInline.tryComplete(c.value,c.marks,noteStyle:(target,alias) {
      final title=target.toLowerCase();
      final hits=lib.notes.where((n)=>!n.purged && n.deleted==null && !n.locked &&
          n.effectiveTitle.toLowerCase()==title).take(2).toList();
      if(hits.length!=1)return null;
      return LinkUtils.encodeNoteLink(hits.single.id,autoTitle:!alias);
    });
    if(res==null)return false;
    c.marks=res.marks;
    c._mergeAdjacentMarks();
    c.previous=res.value.text;
    c.misspelled=const [];
    c._spellingSnapshot=null;
    c._spellingSuggestions=const {};
    c.value=res.value;
    c.pendingStyles..clear()..addAll(res.continuationStyles);
    c.typingOverride=true;
    return true;
  }

  /// Convert just the line at the caret to a native Mango block. Disk and
  /// clipboard formats stay unchanged. A bullet upgrades to a task after [ ].
  bool handleAutoListShortcut(Map<String, dynamic> b, MarkController c) {
    if (b['type'] != 'text' || b['quote'] == true || _hasComposition(c.value) ||
        !c.selection.isValid || !c.selection.isCollapsed) return false;
    final text = c.text;
    final caret = c.selection.extentOffset;
    if (caret < 1 || caret > text.length || text[caret - 1] != ' ') return false;
    final start = text.lastIndexOf('\n', caret - 1) + 1;
    final endNl = text.indexOf('\n', caret);
    final end = endNl < 0 ? text.length : endNl;
    final marker = text.substring(start, caret);
    String? kind;
    if (b['list'] == 'bullet' && start == 0) {
      if (marker == '[ ] ') kind = 'check';
      if (marker.toLowerCase() == '[x] ') kind = 'checked';
    } else if (b['list'] == null && SectionTree.levelOf(b) == 99) {
      final hit = ListUtils.detectAutoListPrefix(marker);
      if (hit?.prefixLength == marker.length) kind = hit?.kind;
      kind ??= const {'# ': 'title', '## ': 'heading', '### ': 'subheading', '> ': 'quote'}[marker];
    }
    if (kind == null) return false;
    final idx = note.blocks.indexOf(b);
    if (idx < 0) return false;
    final styles = <String>{'title','heading','subheading'};
    final heading = styles.contains(kind);
    final task = kind == 'check' || kind == 'checked';
    final value = text.substring(caret, end);
    final marks = _sliceMarks(c.marks, caret, end);
    if (heading && value.isNotEmpty) marks.add({'a':0,'b':value.length,'s':kind});
    Map<String,dynamic> slice(int a, int z) => {...b, 'id':uid(),
      'text':text.substring(a,z),'marks':_sliceMarks(c.marks,a,z)};
    final tail = end < text.length ? slice(end+1,text.length) : null;
    final lead = start > 0 ? slice(0,start-1) : null;
    final built = <String,dynamic>{...b, if(lead!=null)'id':uid(),
      'type':task?'check':'text','text':value,'marks':marks,
      'list':kind=='bullet'||kind=='number'?kind:null,
      if(task)'done':kind=='checked', if(kind=='quote')'quote':true};
    void applyController(MarkController target,String val,
        List<Map<String,dynamic>> ranges,int pos) {
      target.previous=val;
      target.marks=ranges;
      target.value=TextEditingValue(text:val,selection:TextSelection.collapsed(offset:pos));
    }
    void armHeading(MarkController target) {
      if(heading && value.isEmpty) {
        target.pendingStyles..clear()..add(kind!);
        target.typingOverride=true;
      }
    }
    _atomicEditDepth++;
    try {
      if(lead==null) {
        b.addAll(built);
        applyController(c,value,marks,0);
        armHeading(c);
      } else {
        b['text']=lead['text']; b['marks']=lead['marks'];
        applyController(c,b['text'] as String,
            List<Map<String,dynamic>>.from(lead['marks'] as List), (b['text'] as String).length);
        note.blocks.insert(idx+1,built);
      }
      if(tail!=null) note.blocks.insert(idx+(lead==null?1:2),tail);
    } finally { _atomicEditDepth--; }
    final restoreQuoteFocus=lead==null && kind=='quote' && focus(b['id'] as String).hasFocus;
    recordChange();
    // The native quote decoration adds a parent around the TextField. Flutter
    // detaches the old EditableText; restore the actual IME connection, not
    // just the controller's caret, before the next character is typed.
    if(restoreQuoteFocus) WidgetsBinding.instance.addPostFrameCallback((_) {
      if(!mounted || !note.blocks.contains(b))return;
      final id=b['id'] as String;
      active=c;activeId=id;
      focus(id).requestFocus();
    });
    if(lead!=null) WidgetsBinding.instance.addPostFrameCallback((_) {
      if(!mounted || !note.blocks.contains(built))return;
      final next=controller(built);
      next.selection=const TextSelection.collapsed(offset:0);
      armHeading(next);
      active=next; activeId=built['id'] as String;
      focus(activeId!).requestFocus();
    });
    return true;
  }

  List<Map<String, dynamic>> _sliceMarks(
    List<Map<String, dynamic>> marks,
    int start,
    int end,
  ) {
    final out = <Map<String, dynamic>>[];
    for (final m in marks) {
      final a = (m['a'] as num).toInt();
      final b = (m['b'] as num).toInt();
      final ca = a < start ? start : a;
      final cb = b > end ? end : b;
      if (cb > ca) {
        out.add({...m, 'a': ca - start, 'b': cb - start});
      }
    }
    return out;
  }

  /// Automatically converts a line containing `---` into a native horizontal
  /// divider block right as the third hyphen is typed, moving focus to the
  /// writable text line immediately below it.
  bool handleAutoDividerShortcut(Map<String, dynamic> b, MarkController c) {
    if (b['type'] != 'text' || b['list'] != null || b['quote'] == true) {
      return false;
    }
    final text = c.text;
    if (text.length < 3) return false;
    final caret = c.selection.isValid && c.selection.isCollapsed
        ? c.selection.baseOffset.clamp(0, text.length)
        : text.length;
    final lineStart = caret > 0 ? text.lastIndexOf('\n', caret - 1) + 1 : 0;
    final nextNl = text.indexOf('\n', lineStart);
    final lineEnd = nextNl < 0 ? text.length : nextNl;
    final line = text.substring(lineStart, lineEnd);
    if (line != '---' || caret != lineEnd) return false;

    final idx = note.blocks.indexOf(b);
    if (idx < 0) return false;

    final dividerBlock = <String, dynamic>{
      'id': uid(),
      'type': 'divider',
    };
    late Map<String, dynamic> focusTarget;
    MarkController? ctrlToDispose;
    FocusNode? focusToDispose;

    if (lineStart == 0 && lineEnd == text.length) {
      // Single-line block containing only "---": replace with divider and
      // ensure a writable text block follows it.
      final oldId = b['id'] as String;
      setState(() {
        note.blocks[idx] = dividerBlock;
        if (idx + 1 < note.blocks.length &&
            note.blocks[idx + 1]['type'] == 'text') {
          focusTarget = note.blocks[idx + 1];
        } else {
          focusTarget = {
            'id': uid(),
            'type': 'text',
            'text': '',
            'marks': <dynamic>[],
          };
          note.blocks.insert(idx + 1, focusTarget);
        }
      });
      ctrlToDispose = controllers.remove(oldId);
      focusToDispose = focuses.remove(oldId);
    } else if (lineStart == 0) {
      // "---" on the first line of a multi-line block.
      final afterStart = lineEnd + 1;
      final afterText = text.substring(afterStart);
      final afterMarks = _sliceMarks(c.marks, afterStart, text.length);
      focusTarget = b;
      setState(() {
        b['text'] = afterText;
        b['marks'] = afterMarks;
        note.blocks.insert(idx, dividerBlock);
      });
      c.marks = afterMarks;
      c.value = TextEditingValue(
        text: afterText,
        selection: const TextSelection.collapsed(offset: 0),
      );
    } else {
      // "---" on the last or middle line of a multi-line block.
      final beforeEnd = lineStart - 1;
      final beforeText = text.substring(0, beforeEnd);
      final beforeMarks = _sliceMarks(c.marks, 0, beforeEnd);
      final hasAfter = lineEnd < text.length;
      final afterStart = hasAfter ? lineEnd + 1 : text.length;
      final afterText = hasAfter ? text.substring(afterStart) : '';
      final afterMarks = hasAfter
          ? _sliceMarks(c.marks, afterStart, text.length)
          : <Map<String, dynamic>>[];

      setState(() {
        b['text'] = beforeText;
        b['marks'] = beforeMarks;
        note.blocks.insert(idx + 1, dividerBlock);
        if (hasAfter) {
          focusTarget = {
            'id': uid(),
            'type': 'text',
            'text': afterText,
            'marks': afterMarks,
          };
          note.blocks.insert(idx + 2, focusTarget);
        } else if (idx + 2 < note.blocks.length &&
            note.blocks[idx + 2]['type'] == 'text') {
          focusTarget = note.blocks[idx + 2];
        } else {
          focusTarget = {
            'id': uid(),
            'type': 'text',
            'text': '',
            'marks': <dynamic>[],
          };
          note.blocks.insert(idx + 2, focusTarget);
        }
      });
      c.marks = beforeMarks;
      c.value = TextEditingValue(
        text: beforeText,
        selection: TextSelection.collapsed(offset: beforeText.length),
      );
    }

    AppMotion.hapticSelection();
    recordChange();
    final target = focusTarget;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ctrlToDispose?.dispose();
      focusToDispose?.dispose();
      if (!mounted) return;
      final tc = controller(target);
      tc.selection = const TextSelection.collapsed(offset: 0);
      active = tc;
      activeId = target['id'] as String;
      focus(target['id'] as String).requestFocus();
    });
    return true;
  }

  void continueList(Map<String, dynamic> b, String value, {int? insertedAt}) {
    if (b['type'] != 'check' && b['list'] == null) return;
    if (insertedAt==null && _softBreakBlockId == b['id']) {
      _softBreakBlockId = null;
      return;
    }
    if (!value.contains('\n')) return;
    _softBreakBlockId=null;
    final lines = insertedAt==null ? value.split('\n') :
        [value.substring(0,insertedAt),value.substring(insertedAt+1)];
    final index = note.blocks.indexOf(b);
    if (lines.first.isEmpty && lines.length == 2 && lines.last.isEmpty) {
      final curIndent = b['indent'] as int? ?? 0;
      if (curIndent > 0) {
        b['indent'] = curIndent - 1;
      } else {
        b['type'] = 'text';
        b['list'] = null;
      }
      controller(b).value = const TextEditingValue(
        text: '',
        selection: TextSelection.collapsed(offset: 0),
      );
      recordChange();
      return;
    }
    if (lines.first.isEmpty && lines.length == 2 && lines.last.isNotEmpty) {
      // Enter pressed at offset 0 of a non-empty list/checklist item:
      // keep the item (and its marks/done state) intact and insert a new line
      // directly ABOVE it. If it is the first item of the list (or start of
      // the note), insert a plain text paragraph so the user can type above
      // the list effortlessly.
      final c = controller(b);
      final shiftedMarks = _sliceMarks(c.marks, 1, value.length);
      b['text'] = lines.last;
      b['marks'] = shiftedMarks;
      c.marks = shiftedMarks;
      c.previous = lines.last;
      c.value = TextEditingValue(
        text: lines.last,
        selection: const TextSelection.collapsed(offset: 0),
      );
      final prev = index > 0 ? note.blocks[index - 1] : null;
      final isFirstInList =
          prev == null ||
          (b['type'] == 'check'
              ? prev['type'] != 'check'
              : prev['list'] != b['list']);
      final insertedAbove = isFirstInList
          ? <String, dynamic>{
              'id': uid(),
              'type': 'text',
              'text': '',
              'marks': <dynamic>[],
            }
          : <String, dynamic>{
              'id': uid(),
              'type': b['type'],
              'list': b['list'],
              'indent': b['indent'] ?? 0,
              'text': '',
              'marks': <dynamic>[],
              if (b['type'] == 'check') 'done': false,
            };
      setState(() {
        note.blocks.insert(index, insertedAbove);
      });
      recordChange();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final nc = controller(insertedAbove);
        nc.selection = const TextSelection.collapsed(offset: 0);
        active = nc;
        activeId = insertedAbove['id'] as String;
        focus(insertedAbove['id'] as String).requestFocus();
      });
      return;
    }
    final c=controller(b), oldMarks=List<Map<String,dynamic>>.from(controller(b).marks);
    final headMarks=_sliceMarks(oldMarks,0,lines.first.length);
    final added=<Map<String,dynamic>>[];
    var offset=lines.first.length+1;
    for(final line in lines.skip(1)) {
      added.add({'id':uid(),'type':b['type'],'list':b['list'],
        'indent':b['indent']??0,'text':line,
        'marks':_sliceMarks(oldMarks,offset,offset+line.length),
        if(b['type']=='check')'done':false});
      offset+=line.length+1;
    }
    _atomicEditDepth++;
    try {
      c.previous=lines.first; c.marks=headMarks;
      b['text']=lines.first; b['marks']=headMarks;
      c.value=TextEditingValue(text:lines.first,
        selection:TextSelection.collapsed(offset:lines.first.length));
      note.blocks.insertAll(index+1,added);
    } finally { _atomicEditDepth--; }
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final next = added.last;
        final c = controller(next);
        c.selection = const TextSelection.collapsed(offset:0);
        focus(next['id']).requestFocus();
      }
    });
  }

  final _paragraphMenuKey = GlobalKey<PopupMenuButtonState<FocusTool>>();
  final _focusToolbarKey = GlobalKey<FocusToolbarState>();

  // Dismiss only the floating selection UI. Do not unfocus EditableText or
  // collapse its selection: formatting still targets the original range.
  void _hideEditorSelectionToolbar() {
    if(Theme.of(context).platform!=TargetPlatform.android)return;
    void visit(Element element) {
      if(element is StatefulElement && element.state is EditableTextState) {
        (element.state as EditableTextState).hideToolbar();
        return;
      }
      element.visitChildElements(visit);
    }
    context.visitChildElements(visit);
  }


  Widget editingToolbar({required bool phone}) {
    // Listen only to selection changes on the active controller. Moving the
    // caret should repaint the toolbar, not lay out the entire note again.
    return ListenableBuilder(
      listenable: active ?? title,
      builder: (context, _) {
        final marks = active?.activeStyles() ?? const <String>{};
        final block = activeBlock;
        final list = block?['list'];
        final alignment = block?['align'] ?? 'left';
        final rtl = block?['dir'] == 'rtl';
        final heading = marks.contains('heading');
        final subheading = marks.contains('subheading');
        final mono = marks.contains('mono');

        FocusTool mark(
          String id,
          String style,
          String en,
          String ru,
          IconData icon, {
          bool? selected,
          Color? tint,
        }) => FocusTool(
          id,
          lib.t(en, ru),
          icon,
          () => format(style),
          selected: selected ?? marks.contains(style),
          tint: tint,
        );
        FocusTool listChoice(
          String kind,
          String en,
          String ru,
          IconData icon,
        ) => FocusTool(
          'focus-list-$kind',
          lib.t(en, ru),
          icon,
          () => listStyle(kind),
          selected: list == kind,
        );

        return FocusToolbar(
          key:_focusToolbarKey,
          onBeforeTool:_hideEditorSelectionToolbar,
          phone: phone,
          compact: widget.compactToolbar,
          paragraphMenuKey: _paragraphMenuKey,
          paragraphStyle: FocusTool(
            'focus-format',
            lib.t('Paragraph style', 'Стиль текста'),
            Icons.text_fields_rounded,
            null,
            glyph: 'Aa',
            selected: heading || subheading || mono,
            choices: [
              mark(
                'focus-style-body',
                'body',
                'Normal text',
                'Обычный текст',
                Icons.subject_rounded,
                selected:
                    !heading &&
                    !subheading &&
                    !mono &&
                    !marks.contains('title'),
              ),
              mark(
                'focus-style-heading',
                'heading',
                'Heading',
                'Заголовок',
                Icons.title_rounded,
              ),
              mark(
                'focus-style-subheading',
                'subheading',
                'Subheading',
                'Подзаголовок',
                Icons.short_text_rounded,
              ),
              mark(
                'focus-style-mono',
                'mono',
                'Monospaced',
                'Моноширинный',
                Icons.code_rounded,
              ),
            ],
          ),
          tools: [
            mark('focus-bold', 'bold', 'Bold', 'Жирный', AppIcons.bold),
            mark('focus-italic', 'italic', 'Italic', 'Курсив', AppIcons.italic),
            FocusTool(
              'focus-link',
              lib.t('Add / Edit Link', 'Добавить / изменить ссылку'),
              AppIcons.link,
              insertOrEditLink,
            ),
            FocusTool(
              'focus-checklist',
              lib.t('Add checklist item', 'Добавить задачу'),
              Icons.checklist_rounded,
              convertTextToChecklist,
              selected: block?['type'] == 'check',
            ),
            FocusTool(
              'focus-lists',
              lib.t('Lists and indents', 'Списки и отступы'),
              Icons.format_list_bulleted_rounded,
              null,
              selected: list != null,
              choices: [
                listChoice(
                  'bullet',
                  'Bulleted list',
                  'Маркированный список',
                  Icons.format_list_bulleted_rounded,
                ),
                listChoice(
                  'number',
                  'Numbered list',
                  'Нумерованный список',
                  Icons.format_list_numbered_rounded,
                ),
                listChoice(
                  'dash',
                  'Dash list',
                  'Список с тире',
                  Icons.remove_rounded,
                ),
                FocusTool(
                  'focus-indent-less',
                  lib.t('Decrease indent', 'Уменьшить отступ'),
                  Icons.format_indent_decrease_rounded,
                  () => indent(-1),
                ),
                FocusTool(
                  'focus-indent-more',
                  lib.t('Increase indent', 'Увеличить отступ'),
                  Icons.format_indent_increase_rounded,
                  () => indent(1),
                ),
              ],
            ),
            FocusTool(
              'focus-attach',
              _voiceAudio.supported && !note.locked
                  ? lib.t('Attachments','Вложения')
                  : lib.t('Attach a file', 'Прикрепить файл'),
              AppIcons.attachments,
              _voiceAudio.supported && !note.locked ? null : attach,
              choices: _voiceAudio.supported && !note.locked ? [
                FocusTool('focus-attach-file', lib.t('Attach a file','Прикрепить файл'),
                    AppIcons.attachments, attach),
                FocusTool('focus-voice-note', lib.t('Record voice note','Голосовая заметка'),
                    Icons.mic_none, recordVoiceNote),
              ] : const [],
            ),
            FocusTool(
              'focus-highlight',
              lib.t('Highlight', 'Маркер'),
              Icons.border_color_rounded,
              null,
              selected: marks.any(
                (s) => s.startsWith('hl:') || s == 'highlight',
              ),
              choices: [
                for (final hl in RichTextCatalog.highlights)
                  mark(
                    'btn-${hl.markKey}',
                    hl.markKey,
                    hl.en,
                    hl.ru,
                    Icons.circle,
                    tint: hl.swatch,
                  ),
                FocusTool(
                  'remove-highlight',
                  lib.t('Remove highlight','Убрать выделение'),
                  Icons.format_color_reset_rounded,
                  removeActiveHighlight,
                ),
              ],
            ),
            mark(
              'focus-underline',
              'underline',
              'Underline',
              'Подчёркивание',
              AppIcons.underline,
            ),
            mark(
              'focus-strike',
              'strike',
              'Strikethrough',
              'Зачёркнутый',
              AppIcons.strike,
            ),
            FocusTool(
              'focus-insert',
              lib.t('Insert a block', 'Вставить блок'),
              Icons.add_box_outlined,
              null,
              choices: [
                FocusTool(
                  'btn-quote',
                  lib.t('Block quote', 'Цитата'),
                  AppIcons.quote,
                  toggleQuote,
                  selected: block?['quote'] == true,
                ),
                FocusTool(
                  'btn-divider',
                  lib.t('Divider line', 'Разделительная линия'),
                  AppIcons.divider,
                  () => add('divider'),
                ),
                FocusTool(
                  'focus-table',
                  lib.t('Add table', 'Добавить таблицу'),
                  AppIcons.table,
                  () => add('table'),
                ),
                FocusTool(
                  'focus-draw',
                  lib.t('Draw', 'Рисовать'),
                  AppIcons.draw,
                  () => add('drawing'),
                ),
              ],
            ),
            FocusTool(
              'focus-font',
              lib.t('Font family', 'Шрифт'),
              Icons.font_download_outlined,
              null,
              choices: [
                for (final fam in RichTextCatalog.fontFamilies)
                  mark(
                    'focus-font-$fam',
                    'font:$fam',
                    fam == 'default' ? 'Default font' : fam,
                    fam == 'default' ? 'По умолчанию' : fam,
                    Icons.font_download_outlined,
                    selected: fam == 'default'
                        ? !marks.any((s) => s.startsWith('font:'))
                        : marks.contains('font:$fam'),
                  ),
              ],
            ),
            FocusTool(
              'focus-size',
              lib.t('Font size', 'Размер шрифта'),
              Icons.format_size_rounded,
              null,
              choices: [
                mark(
                  'focus-size-default',
                  'size:default',
                  'Default size',
                  'По умолчанию',
                  Icons.format_size_rounded,
                  selected: !marks.any((s) => s.startsWith('size:')),
                ),
                for (final size in RichTextCatalog.fontSizes)
                  mark(
                    'focus-size-$size',
                    'size:$size',
                    '${size}pt',
                    '$size пт',
                    Icons.format_size_rounded,
                  ),
              ],
            ),
            FocusTool(
              'focus-text-color',
              lib.t('Text color', 'Цвет текста'),
              Icons.format_color_text_rounded,
              null,
              choices: [
                for (final color in RichTextCatalog.textColors)
                  mark(
                    'focus-${color.markKey}',
                    color.markKey,
                    color.en,
                    color.ru,
                    Icons.circle,
                    tint: color.color,
                    selected: color.markKey == 'color:default'
                        ? !marks.any((s) => s.startsWith('color:'))
                        : marks.contains(color.markKey),
                  ),
              ],
            ),
            FocusTool(
              'focus-paragraph',
              lib.t('Paragraph', 'Абзац'),
              Icons.format_align_left_rounded,
              null,
              choices: [
                for (final (id, en, ru, icon) in const [
                  (
                    'left',
                    'Align left',
                    'По левому краю',
                    Icons.format_align_left_rounded,
                  ),
                  (
                    'center',
                    'Align center',
                    'По центру',
                    Icons.format_align_center_rounded,
                  ),
                  (
                    'right',
                    'Align right',
                    'По правому краю',
                    Icons.format_align_right_rounded,
                  ),
                  (
                    'justify',
                    'Justify',
                    'По ширине',
                    Icons.format_align_justify_rounded,
                  ),
                ])
                  FocusTool(
                    'focus-align-$id',
                    lib.t(en, ru),
                    icon,
                    () => setAlignment(id),
                    selected: alignment == id,
                  ),
                FocusTool(
                  'focus-direction',
                  lib.t(
                    rtl ? 'Switch to LTR' : 'Switch to RTL',
                    rtl
                        ? 'Направление слева направо'
                        : 'Направление справа налево',
                  ),
                  rtl
                      ? Icons.format_textdirection_l_to_r_rounded
                      : Icons.format_textdirection_r_to_l_rounded,
                  toggleDirection,
                ),
                FocusTool(
                  'focus-clear-format',
                  lib.t('Clear formatting', 'Сбросить форматирование'),
                  AppIcons.clearFormat,
                  clearActiveFormatting,
                ),
              ],
            ),
            if (_canFind)
              FocusTool(
                'focus-find',
                lib.t('Find in note', 'Найти в заметке'),
                AppIcons.search,
                _toggleFind,
                selected: _findOpen,
              ),
            FocusTool(
              'focus-undo',
              lib.t('Undo', 'Отменить'),
              AppIcons.undo,
              _history.length > 1 ? undo : null,
            ),
            FocusTool(
              'focus-redo',
              lib.t('Redo', 'Повторить'),
              AppIcons.redo,
              _future.isNotEmpty ? redo : null,
            ),
            if (_continuousEligible)
              FocusTool(
                'continuous-document-mode',
                lib.t('Continuous text editor', 'Сплошной редактор текста'),
                Icons.notes_rounded,
                _openContinuousEditor,
              ),
            FocusTool(
              'focus-edit-commands',
              lib.t('More editing commands', 'Ещё команды правки'),
              Icons.more_horiz_rounded,
              null,
              choices: _advancedEditingTools(),
            ),
          ],
        );
      },
    );
  }

  List<FocusTool> _advancedEditingTools() => [
    if (Platform.isWindows)
      FocusTool(
        'focus-paste-file',
        lib.t('Paste file or image', 'Вставить файл или изображение'),
        Icons.image_rounded,
        pasteClipboardAttachment,
      ),
    FocusTool(
      'focus-copy-rich',
      lib.t('Copy with formatting', 'Копировать с форматированием'),
      AppIcons.copy,
      copyRichSelection,
    ),
    FocusTool(
      'focus-paste-plain',
      lib.t('Paste without formatting', 'Вставить без форматирования'),
      Icons.text_snippet_rounded,
      () => pasteWithMode('plain'),
    ),
    FocusTool(
      'focus-paste-original',
      lib.t(
        'Paste with original formatting',
        'Вставить с исходным форматированием',
      ),
      Icons.content_paste_rounded,
      () => pasteWithMode('original'),
    ),
    FocusTool(
      'focus-paste-match',
      lib.t('Paste and match style', 'Вставить с текущим стилем'),
      Icons.format_paint_rounded,
      () => pasteWithMode('match'),
    ),
    FocusTool(
      'focus-emoji',
      lib.t('Emoji & symbols…', 'Эмодзи и спецсимволы…'),
      Icons.emoji_emotions_rounded,
      insertEmoji,
    ),
    FocusTool(
      'focus-spellcheck',
      lib.t('Check spelling…', 'Проверить орфографию…'),
      Icons.spellcheck_rounded,
      runSpellcheckDialog,
    ),
    FocusTool(
      'focus-dictionary',
      lib.t('Custom dictionary…', 'Пользовательский словарь…'),
      Icons.menu_book_rounded,
      () => showCustomDictionaryDialog(context, lib),
    ),
    if (Platform.isWindows)
      FocusTool(
        'focus-dictation',
        lib.t('Windows Dictation', 'Диктовка Windows'),
        Icons.mic_rounded,
        triggerDictation,
      ),
    FocusTool(
      'focus-translate',
      lib.t('Translate selection…', 'Перевести выделенный текст…'),
      Icons.translate_rounded,
      translateSelection,
    ),
    FocusTool(
      'focus-typography',
      lib.t('Typographic auto-replace', 'Типографские автозамены'),
      Icons.auto_fix_high_rounded,
      () => lib.preference(
        'typographicReplacements',
        (!lib.typographicReplacements).toString(),
      ),
      selected: lib.typographicReplacements,
    ),
    FocusTool(
      'focus-autocorrect',
      lib.t('Auto-correction', 'Автокоррекция'),
      Icons.auto_awesome_rounded,
      () => lib.preference('autoCorrect', (!lib.autoCorrect).toString()),
      selected: lib.autoCorrect,
    ),
    FocusTool(
      'focus-to-checklist',
      lib.t('Convert text to checklist', 'Преобразовать текст в чек-лист'),
      Icons.playlist_add_check_rounded,
      convertTextToChecklist,
    ),
    FocusTool(
      'focus-to-table',
      lib.t('Convert text to table', 'Преобразовать текст в таблицу'),
      Icons.grid_on_rounded,
      convertTextToTable,
    ),
    if (note.blocks.any((b) => b['type'] == 'check')) ...[
      FocusTool(
        'focus-check-all',
        lib.t('Check all tasks', 'Отметить все задачи'),
        Icons.done_all_rounded,
        () => setAllChecklists(true),
      ),
      FocusTool(
        'focus-uncheck-all',
        lib.t('Uncheck all tasks', 'Снять все отметки'),
        Icons.remove_done_rounded,
        () => setAllChecklists(false),
      ),
      FocusTool(
        'focus-sort-checks',
        lib.t('Auto-sort completed tasks', 'Автосортировка выполненных задач'),
        Icons.low_priority_rounded,
        () => lib.preference(
          'autoSortChecklists',
          (!lib.autoSortChecklists).toString(),
        ),
        selected: lib.autoSortChecklists,
      ),
    ],
  ];

  void _toggleDefaultHighlight() {
    final activeSet = active?.activeStyles() ?? const <String>{};
    final existingHl = activeSet
        .where((s) => s == 'highlight' || s.startsWith('hl:'))
        .firstOrNull;
    format(existingHl ?? 'hl:orange');
  }

  // Only opt in when every block can be round-tripped without dropping metadata.
  bool get _continuousEligible => note.blocks.isNotEmpty &&
      note.blocks.every((b) =>
          b['type'] == 'text' &&
          b.keys.every(const {'id', 'type', 'text', 'marks'}.contains) &&
          b['id'] is String &&
          b['text'] is String &&
          !(b['text'] as String).contains(RegExp(r'[\r\n]')) &&
          SectionTree.levelOf(b) == 99 &&
          (b['marks'] == null ||
              b['marks'] is List && (b['marks'] as List).every((m) =>
                  m is Map && m.keys.every(const {'a', 'b', 's'}.contains) &&
                  m['s'] is String && m['a'] is int && m['b'] is int &&
                  m['a'] >= 0 && m['b'] > m['a'] && m['b'] <= b['text'].length)));

  Future<void> _openContinuousEditor() async {
    if (!_continuousEligible) return;
    final targetNote = note;
    final baseline = jsonEncode(note.blocks);
    var paragraphIds = note.blocks.map((b) => b['id'] as String).toList();
    final initial = note.blocks.map((b) => b['text'] as String).join('\n');
    var offset = 0;
    final marks = <Map<String, dynamic>>[];
    for (final b in note.blocks) {
      for (final m in (b['marks'] as List? ?? const [])) {
        marks.add({'a': offset + (m['a'] as int), 'b': offset + (m['b'] as int), 's': m['s']});
      }
      offset += (b['text'] as String).length + 1;
    }
    final c = MarkController(initial, marks);
    var committed = initial;
    var committedMarks = marks.map((m) => {...m}).toList();
    TextSelection? priorSelection;
    ({int start, int end, int length, List<Map<String, dynamic>> marks})? explicit;
    var activeDialog = true;
    final pendingTags = <String>{};

    bool isHigh(int value) => value >= 0xD800 && value <= 0xDBFF;
    bool isLow(int value) => value >= 0xDC00 && value <= 0xDFFF;
    bool splitsPair(String text, int offset) =>
        offset > 0 && offset < text.length &&
        isHigh(text.codeUnitAt(offset - 1)) && isLow(text.codeUnitAt(offset));

    void trackParagraphs() {
      if (c.value.isComposingRangeValid && !c.value.composing.isCollapsed) return;
      final next = c.text;
      final operation = explicit;
      if (next == committed && operation == null) {
        c.marks = committedMarks.map((m) => {...m}).toList();
        priorSelection = c.selection;
        return;
      }
      var start = 0;
      var oldEnd = committed.length;
      var newEnd = next.length;
      final selection = priorSelection;
      final selected = selection != null && selection.isValid &&
          selection.end <= oldEnd ? selection : null;
      final limit = selected?.start ?? oldEnd;
      while (start < limit && start < newEnd &&
          committed.codeUnitAt(start) == next.codeUnitAt(start)) {
        start++;
      }
      while (splitsPair(committed, start) || splitsPair(next, start)) {
        start--;
      }
      final floor = selected == null ? start :
          (selected.end > start ? selected.end : start);
      while (oldEnd > floor && newEnd > start &&
          committed.codeUnitAt(oldEnd - 1) == next.codeUnitAt(newEnd - 1)) {
        oldEnd--;
        newEnd--;
      }
      if (splitsPair(committed, oldEnd) || splitsPair(next, newEnd)) {
        oldEnd++;
        newEnd++;
      }
      if (operation != null) {
        start = operation.start;
        oldEnd = operation.end;
        newEnd = start + operation.length;
      }
      final delta = newEnd - oldEnd;
      final reconciled = <Map<String, dynamic>>[];
      for (final m in committedMarks) {
        final a = m['a'] as int;
        final b = m['b'] as int;
        if (a < start) {
          reconciled.add({...m, 'b': b < start ? b : start});
        }
        final link = LinkUtils.isLinkStyle(m['s'] as String);
        if (operation == null && newEnd > start && a <= start &&
            (link ? a < start && b > start : b >= start)) {
          reconciled.add({...m, 'a': start, 'b': newEnd});
        }
        if (b > oldEnd) {
          reconciled.add({...m, 'a': (a > oldEnd ? a : oldEnd) + delta,
              'b': b + delta});
        }
      }
      if (operation != null) {
        for (final m in operation.marks) {
          reconciled.add({...m, 'a': start + (m['a'] as int), 'b': start + (m['b'] as int)});
        }
      }
      c.marks = reconciled;
      c._mergeAdjacentMarks();
      committedMarks = c.marks.map((m) => {...m}).toList();
      priorSelection = c.selection;
      // Preserve whole unchanged prefix and suffix paragraphs, including blanks.
      // Within a changed run, the surviving first paragraph keeps its identity.
      final before = committed.split('\n');
      final after = next.split('\n');
      var prefix = 0;
      while (prefix < before.length && prefix < after.length &&
          before[prefix] == after[prefix]) {
        prefix++;
      }
      var suffix = 0;
      while (suffix < before.length - prefix && suffix < after.length - prefix &&
          before[before.length - 1 - suffix] == after[after.length - 1 - suffix]) {
        suffix++;
      }
      final replacement = <String>[
        for (var i = 0; i < after.length - prefix - suffix; i++)
          if (i == 0 && before.length > prefix + suffix) paragraphIds[prefix] else uid(),
      ];
      paragraphIds = [
        ...paragraphIds.take(prefix),
        ...replacement,
        ...paragraphIds.skip(before.length - suffix),
      ];
      committed = next;
    }
    c.addListener(trackParagraphs);
    bool getComposing() => c.value.isComposingRangeValid && !c.value.composing.isCollapsed;

    void replaceSelected(String text, List<Map<String, dynamic>> ranges) {
      final sel = c.selection;
      if (!sel.isValid || getComposing() ||
          splitsPair(c.text, sel.start) || splitsPair(c.text, sel.end)) return;
      final normalized = text.replaceAll(RegExp(r'\r\n?'), '\n');
      final normalizedRanges = <Map<String, dynamic>>[];
      for (final m in ranges) {
        final a = m['a'] as int;
        final b = m['b'] as int;
        if (a < 0 || b > text.length || b <= a) continue;
        final start = text.substring(0, a).replaceAll(RegExp(r'\r\n?'), '\n').length;
        final end = text.substring(0, b).replaceAll(RegExp(r'\r\n?'), '\n').length;
        if (start < end) normalizedRanges.add({...m, 'a': start, 'b': end});
      }
      explicit = (start: sel.start, end: sel.end, length: normalized.length, marks: normalizedRanges);
      try {
        c.value = TextEditingValue(
          text: c.text.replaceRange(sel.start, sel.end, normalized),
          selection: TextSelection.collapsed(offset: sel.start + normalized.length),
        );
      } finally {
        explicit = null;
      }
    }

    Future<void> copy({bool cut = false}) async {
      if (getComposing()) return;
      final content = c.extractSelection();
      if (content.text.isEmpty) return;
      RichClipboard.store(content.text, content.marks);
      if (cut) replaceSelected('', const []);
      await Native.writeClipboardRich(content.text,
        html: RichClipboard.toHtml(content.text, content.marks));
    }

    Future<void> paste() async {
      final value = c.value;
      final clip = await Native.readClipboardRich();
      if (!activeDialog || c.value != value || getComposing()) return;
      var content = clip.text;
      var ranges = RichClipboard.matchStored(content) ?? <Map<String, dynamic>>[];
      if (ranges.isEmpty && (clip.html?.isNotEmpty ?? false)) {
        final parsed = RichClipboard.parseHtml(clip.html!);
        if (parsed.text.isNotEmpty) {
          content = parsed.text;
          ranges = parsed.marks;
        }
      }
      if (content.isNotEmpty) replaceSelected(content, ranges);
    }


    var applied = false;
    _ListPoint? selectionBase;
    _ListPoint? selectionEnd;
    void apply(BuildContext dialog, StateSetter update, {bool checklist = false}) {
      if (!mounted || !identical(note, targetNote) ||
          jsonEncode(note.blocks) != baseline) {
        update(() {});
        return;
      }
      // Refuse to save a partially composed IME candidate.
      if (c.value.isComposingRangeValid && !c.value.composing.isCollapsed) {
        FocusScope.of(dialog).unfocus();
        return;
      }
      if (!_canFind) return;
      trackParagraphs();
      for (final tag in pendingTags) {
        _storeInlineTag(tag);
        applied = true;
      }
      if (checklist || c.text != initial || jsonEncode(committedMarks) != jsonEncode(marks)) {
        var position = 0;
        final lines = c.text.split('\n');
        final replaced = <Map<String, dynamic>>[];
        for (var i = 0; i < lines.length; i++) {
          final end = position + lines[i].length;
          final id = paragraphIds[i];
          final part = <String, dynamic>{
            'id': id, 'type': 'text', 'text': lines[i],
            'marks': _sliceMarks(c.marks, position, end),
          };
          if (checklist) {
            final sel = c.selection;
            if (sel.start <= end && sel.end > position) {
              _setListKind(part, 'check');
            }
            if (sel.baseOffset >= position && sel.baseOffset <= end) {
              selectionBase = (id: id, offset: sel.baseOffset - position);
            }
            if (sel.extentOffset >= position && sel.extentOffset <= end) {
              selectionEnd = (id: id, offset: sel.extentOffset - position);
            }
          }
          replaced.add(part);
          position = end + 1;
        }
        note.blocks = replaced;
        applied = true;
      }
      Navigator.pop(dialog);
    }

    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, update) => AlertDialog(
          title: Text(lib.t('Continuous text editor', 'Сплошной редактор текста')),
          content: SizedBox(
            width: 720,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Focus(
                    canRequestFocus: false,
                    onKeyEvent: (_, event) {
                      if (event is! KeyDownEvent || !HardwareKeyboard.instance.isControlPressed ||
                          HardwareKeyboard.instance.isAltPressed || HardwareKeyboard.instance.isShiftPressed) {
                        return KeyEventResult.ignored;
                      }
                      if (event.physicalKey == PhysicalKeyboardKey.keyC) {
                        unawaited(copy());
                      } else if (event.physicalKey == PhysicalKeyboardKey.keyX) {
                        unawaited(copy(cut: true));
                      } else if (event.physicalKey == PhysicalKeyboardKey.keyV) {
                        unawaited(paste());
                      } else {
                        return KeyEventResult.ignored;
                      }
                      return KeyEventResult.handled;
                    },
                    child: TextField(
                    key: const ValueKey('continuous-document-field'),
                    inputFormatters: [
                      TextInputFormatter.withFunction((old, next) {
                        final delimiter = InlineTag.delimiter(old, next);
                        if (delimiter == null) return next;
                        final edit = InlineTag.consume(old, newline: delimiter == '\n');
                        if (edit == null) return next;
                        pendingTags.add(edit.tag);
                        return edit.value;
                      }),
                    ],
                    contextMenuBuilder: (_, editable) =>
                        AdaptiveTextSelectionToolbar.buttonItems(
                          anchors: editable.contextMenuAnchors,
                          buttonItems: documentSelectionItems(context,editable.contextMenuButtonItems).map((item) {
                            final action = switch (item.type) {
                              ContextMenuButtonType.copy => () => copy(),
                              ContextMenuButtonType.cut => () => copy(cut: true),
                              ContextMenuButtonType.paste => paste,
                              _ => null,
                            };
                            return action == null ? item : ContextMenuButtonItem(
                              type: item.type,
                              onPressed: () {
                                editable.hideToolbar();
                                unawaited(action());
                              },
                            );
                          }).toList(),
                        ),
                    controller: c,
                    autofocus: true,
                    keyboardType: TextInputType.multiline,
                    minLines: 5,
                    maxLines: 14,
                    decoration: const InputDecoration(border: OutlineInputBorder()),
                    ),
                  ),
                ),
                if (!identical(note, targetNote) || jsonEncode(note.blocks) != baseline)
                  Text(lib.t('The note changed. Copy your edits before closing.',
                    'Заметка изменилась. Скопируйте правки перед закрытием.')),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(lib.t('Cancel', 'Отмена')),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: c,
              builder: (_, value, _) => IconButton(
                key: const ValueKey('continuous-checklist'),
                tooltip: lib.t('Apply and convert selected lines to tasks',
                    'Применить и превратить выделенные строки в задачи'),
                icon: const Icon(Icons.checklist_rounded),
                onPressed: value.selection.isValid && !value.selection.isCollapsed
                    ? () => apply(dialog, update, checklist: true)
                    : null,
              ),
            ),
            FilledButton(
              onPressed: () => apply(dialog, update),
              child: Text(lib.t('Apply', 'Применить')),
            ),
          ],
        ),
      ),
    );
    await navigator.push(route);
    activeDialog = false;
    await route.completed;
    c.removeListener(trackParagraphs);
    c.dispose();
    if (!mounted) return;
    if (applied) {
      _clearBlockRange();
      restoreSnapshot(document());
      recordChange();
      if (selectionBase != null && selectionEnd != null) {
        _restoreListRange(selectionBase!, selectionEnd!, false);
      }
    }
  }

  Map<ShortcutActivator, VoidCallback> _buildEditorShortcuts() {
    final map = <ShortcutActivator, VoidCallback>{
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyF,
        physicalKey: PhysicalKeyboardKey.keyF,
        control: true,
      ): _toggleFind,
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyV,
        physicalKey: PhysicalKeyboardKey.keyV,
        control: true,
        shift: true,
      ): () => pasteWithMode('plain'),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.arrowUp,
        physicalKey: PhysicalKeyboardKey.arrowUp,
        control: true,
        shift: true,
      ): () => moveActiveBlock(-1),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.arrowDown,
        physicalKey: PhysicalKeyboardKey.arrowDown,
        control: true,
        shift: true,
      ): () => moveActiveBlock(1),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyA,
        control: true,
        shift: true,
      ): attach,
    };

    void bind(String id, VoidCallback cb) {
      final act = ShortcutCodec.parse(lib.shortcutFor(id));
      if (act != null) map[act] = cb;
    }

    bind('fmtBold', () => format('bold'));
    bind('fmtItalic', () => format('italic'));
    bind('fmtUnderline', () => format('underline'));
    bind('fmtStrike', () => format('strike'));
    bind('fmtHighlight', _toggleDefaultHighlight);
    bind('fmtHeading', () => format('heading'));
    bind('fmtSubheading', () => format('subheading'));
    bind('fmtBody', () => format('body'));
    bind('fmtMono', () => format('mono'));
    bind('fmtQuote', toggleQuote);
    bind('fmtBulletList', () => listStyle('bullet'));
    bind('fmtDashList', () => listStyle('dash'));
    bind('fmtNumberList', () => listStyle('number'));
    bind('fmtChecklist', convertTextToChecklist);
    bind('fmtToggleCheck', toggleActiveCheckItem);
    bind('fmtDivider', () => add('divider'));
    bind('fmtLink', insertOrEditLink);
    bind('fmtTable', () => add('table'));
    bind('fmtClear', clearActiveFormatting);
    bind('fmtPanel', () => _focusToolbarKey.currentState?.showParagraphMenu());
    return map;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < 700;
    final sections = SectionTree.compute(note.blocks);
    _outlineHeadings =
        _outlineAvailable && widget.onActiveSectionChanged != null
        ? [
            for (final section in LinkUtils.sectionsOf(note))
              if (!sections.hiddenIds.contains(section.blockId))
                section.blockId,
          ]
        : const [];
    _scheduleOutlineUpdate();
    title.searchQuery = _globalSearch;
    final hits = _findHits;
    _renderFindHits = {};
    for (final hit in hits) {
      (_renderFindHits[hit.block] ??= []).add(hit);
    }
    final findIndex = hits.isEmpty ? 0 : _findIndex.clamp(0, hits.length - 1);
    final findHit = hits.isEmpty ? null : hits[findIndex];
    // Searching can reveal a hidden match without changing stored fold state.
    final hiddenIds = hits.isEmpty && _globalSearch == null ? sections.hiddenIds : const <String>{};
    final editor = CallbackShortcuts(
      bindings: _buildEditorShortcuts(),
      child: Focus(
        focusNode: _historyFocus,
        onKeyEvent: (_, event) => _handleHistoryKey(event),
        child: LayoutBuilder(
        builder: (context, size) {
          _scheduleOutlineUpdate();
          // The shell already accounts for system bars and the IME. Limit
          // secondary panels using the actual remaining editor height.
          final panelHeight = (size.maxHeight * .56).clamp(0.0, 340.0);
          return Column(
            children: [
              if (_pickedListItems != null)
                Focus(
                  focusNode: _itemSelectionFocus,
                  onKeyEvent: (_, event) {
                    if (event is! KeyDownEvent) return KeyEventResult.ignored;
                    if (event.logicalKey == LogicalKeyboardKey.escape) {
                      _cancelItemSelection();
                    } else if (event.logicalKey == LogicalKeyboardKey.delete ||
                        event.logicalKey == LogicalKeyboardKey.backspace) {
                      _deletePickedItems();
                    } else {
                      return KeyEventResult.ignored;
                    }
                    return KeyEventResult.handled;
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(children: [
                      Expanded(child: Text(lib.t(
                        'Selected: ${_pickedListItems!.length}',
                        'Выбрано: ${_pickedListItems!.length}',
                      ), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      IconButton(
                        key: const ValueKey('delete-selected-list-items'),
                        tooltip: lib.t('Delete selected items', 'Удалить выбранные пункты'),
                        onPressed: _pickedListItems!.isEmpty ? null : _deletePickedItems,
                        icon: const Icon(Icons.delete_outline),
                      ),
                      IconButton(
                        tooltip: lib.t('Clear selection', 'Снять выделение'),
                        onPressed: _cancelItemSelection,
                        icon: const Icon(AppIcons.close),
                      ),
                    ]),
                  ),
                )
              else if (!phone) editingToolbar(phone: false),
              if (_findOpen && _canFind)
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: panelHeight),
                  child: SingleChildScrollView(
                    child: NoteFindBar(
                      russian: lib.ru,
                      count: hits.length,
                      index: findIndex,
                      onQuery: (value) {
                        setState(() {
                          _findQuery = value;
                          _findIndex = 0;
                        });
                        _showFindHit();
                      },
                      onStep: (step) {
                        if (hits.isEmpty) return;
                        setState(
                          () => _findIndex = (findIndex + step) % hits.length,
                        );
                        _showFindHit();
                      },
                      onReplace: _replaceFindHit,
                      onClose: _toggleFind,
                    ),
                  ),
                ),
              if (_linkSuggestions.isNotEmpty || _tagSuggestions.isNotEmpty)
                Row(
                  children: [
                    if (_linkSuggestions.isNotEmpty)
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.only(left: 16),
                          child: Row(
                            children: [
                              for (final target in _linkSuggestions)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ActionChip(
                                    key: ValueKey(
                                      'link-suggest-${target.noteId}${target.sectionBlockId != null ? '-${target.sectionBlockId}' : ''}',
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    avatar: Icon(
                                      target.sectionBlockId != null
                                          ? Icons.tag
                                          : Icons.description_outlined,
                                      size: 14,
                                      color: cs.primary,
                                    ),
                                    label: Text(
                                      target.displayLabel,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    onPressed: () => acceptLinkTarget(target),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      )
                    else if (_tagSuggestions.isNotEmpty)
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.only(left: 16),
                          child: Row(
                            children: [
                              for (final tag in _tagSuggestions)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: TagPill(
                                    key: ValueKey('inline-tag-suggest-$tag'),
                                    tag: tag,
                                    fontSize: 12,
                                    onTap: () => _acceptInlineTag(tag),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              Expanded(
                child: Builder(
                  builder: (context) {
                    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
                    if (bottomInset != _lastBottomInset) {
                      final grew = bottomInset > _lastBottomInset;
                      _lastBottomInset = bottomInset;
                      if (grew) _ensureActiveBlockVisible();
                    }
                    final completedTextIds = ChecklistUtils.completedTextIds(note.blocks);
                    final gutter = phone ? 24.0 : 32.0;
                    final trailing = phone ? 18.0 : 32.0;
                    Widget inDocumentColumn(Widget child) => Padding(
                      padding: EdgeInsets.only(left: gutter, right: trailing),
                      child: child,
                    );
                    final scrollView = SingleChildScrollView(
                      controller: _scrollController,
                      physics: AppMotion.scrollPhysics(context),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.manual,
                      padding: EdgeInsets.only(top: phone ? 8 : 20, bottom: 48),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: 820 + gutter + trailing,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              inDocumentColumn(
                                ColoredBox(
                                  color: findHit?.block == -1
                                      ? cs.tertiaryContainer
                                      : Colors.transparent,
                                  child: TextField(
                                    key: _titleKey,
                                    controller: title,
                                    contextMenuBuilder: documentSelectionToolbar,
                                    readOnly: _pickedListItems != null,
                                    focusNode: titleFocus,
                                    inputFormatters: const [TitleCapitalizationFormatter()],
                                    textCapitalization: TextCapitalization.sentences,
                                    onTap: () => _preferredCaretX = -1,
                                    autofocus: note.title.isEmpty && !_findOpen,
                                    maxLines: null,
                                    textInputAction: TextInputAction.next,
                                    onSubmitted: (_) => focusFirstBlock(
                                      atStart: true,
                                      insertBeforeSpecial: true,
                                    ),
                                    selectionControls: Platform.isAndroid
                                        ? null
                                        : CupertinoTextSelectionControls(),
                                    onChanged: handleTitleEnterFromInput,
                                    style: _titleTextStyle().copyWith(
                                      color: cs.onSurface,
                                    ),
                                    // Let fallback fonts use their actual metrics.
                                    strutStyle: const StrutStyle(forceStrutHeight: false),
                                    decoration: InputDecoration(
                                      hintText: lib.t('Title', 'Название'),
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      isCollapsed: true,
                                      contentPadding: EdgeInsets.zero,
                                      hintStyle: TextStyle(
                                        color: cs.onSurfaceVariant.withValues(
                                          alpha: .5,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 7),
                              inDocumentColumn(
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Tooltip(
                                    message: lib.t(
                                      showCreatedDate
                                          ? 'Showing created date (click for edited)'
                                          : 'Showing edited date (click for created)',
                                      showCreatedDate
                                          ? 'Дата создания (нажмите для даты изменения)'
                                          : 'Дата изменения (нажмите для даты создания)',
                                    ),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: () => setState(
                                        () =>
                                            showCreatedDate = !showCreatedDate,
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 0,
                                          vertical: 2,
                                        ),
                                        child: Text(
                                          showCreatedDate
                                              ? '${lib.t('Created', 'Создано')}: ${_date(note.created)}'
                                              : _date(note.updated),
                                          style: TextStyle(
                                            fontSize: phone ? 13 : 14,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              SizedBox(height: phone ? 20 : 26),
                              for (int bi = 0; bi < note.blocks.length; bi++)
                                if (!hiddenIds.contains(note.blocks[bi]['id']))
                                  () {
                                    final b = note.blocks[bi];
                                    final nextVisible = note.blocks
                                        .skip(bi + 1)
                                        .where(
                                          (x) => !hiddenIds.contains(x['id']),
                                        )
                                        .firstOrNull;
                                    final isListOrCheck =
                                        b['type'] == 'check' ||
                                        b['list'] != null;
                                    final nextIsListOrCheck =
                                        nextVisible != null &&
                                        (nextVisible['type'] == 'check' ||
                                            nextVisible['list'] != null);
                                    final isDivider = b['type'] == 'divider';
                                    final nextIsDivider =
                                        nextVisible?['type'] == 'divider';
                                    final isPlainPara =
                                        b['type'] == 'text' &&
                                        b['list'] == null &&
                                        b['quote'] != true &&
                                        !SectionTree.isCollapsible(b);
                                    final nextIsPlainPara =
                                        nextVisible != null &&
                                        nextVisible['type'] == 'text' &&
                                        nextVisible['list'] == null &&
                                        nextVisible['quote'] != true &&
                                        !SectionTree.isCollapsible(nextVisible);
                                    final compactMobile =
                                        Platform.isAndroid || phone;
                                    final double bottomGap =
                                        isDivider || nextIsDivider
                                        ? 3.0
                                        : isListOrCheck
                                        ? (nextIsListOrCheck ? 3.0 : 13.0)
                                        : (isPlainPara && nextIsPlainPara)
                                        ? (compactMobile ? 7.0 : 10.0)
                                        : (compactMobile ? 10.0 : 14.0);
                                    final indent =
                                        (b['indent'] as int? ?? 0) * 20.0;
                                    final body = Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        gutter + indent,
                                        0,
                                        trailing,
                                        bottomGap,
                                      ),
                                      child: block(b, completed: completedTextIds.contains(b['id'])),
                                    );
                                    return KeyedSubtree(
                                      key: ValueKey(b['id']),
                                      child: SectionTree.isCollapsible(b)
                                          ? _headingWithChevron(
                                              b,
                                              body,
                                              gutter,
                                              indent,
                                              phone,
                                            )
                                          : body,
                                    );
                                  }(),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  final last = note.blocks.lastOrNull;
                                  if (last == null ||
                                      last['type'] != 'text' ||
                                      hiddenIds.contains(last['id'])) {
                                    add('text');
                                  } else {
                                    focus(last['id']).requestFocus();
                                  }
                                },
                                child: const SizedBox(height: 70),
                              ),
                              if (widget.showInlineTags)
                                inDocumentColumn(_buildTagsEditor(cs)),
                            ],
                          ),
                        ),
                      ),
                    );
                    return Listener(
                      key: _documentViewportKey,
                      onPointerDown: _selectionPointerDown,
                      onPointerMove: _selectionPointerMove,
                      onPointerUp: _endSelectionPointer,
                      onPointerCancel: _endSelectionPointer,
                      child: NotificationListener<Notification>(
                        onNotification: _onDocumentScrollNotification,
                        child: scrollView,
                      ),
                    );
                  },
                ),
              ),
              if (_rangePick != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(children: [
                    Expanded(child: Text(lib.t(
                      'Scroll and tap the end of the selection.',
                      'Прокрутите и коснитесь конца выделения.',
                    ))),
                    IconButton(
                      tooltip: lib.t('Clear selection', 'Снять выделение'),
                      onPressed: _clearBlockRange,
                      icon: const Icon(AppIcons.close),
                    ),
                  ]),
                )
              else if (_rangeAnchor != null &&
                  Theme.of(context).platform == TargetPlatform.android)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: _copyBlockRange,
                          icon: const Icon(AppIcons.copy, size: 18),
                          label: Text(lib.t('Copy selection', 'Скопировать выделенное')),
                        ),
                        TextButton(
                          onPressed: _cutBlockRange,
                          child: Text(lib.t('Cut', 'Вырезать')),
                        ),
                        IconButton(
                          tooltip: lib.t('Delete selection', 'Удалить выделенное'),
                          onPressed: _deleteBlockRange,
                          icon: const Icon(Icons.delete_outline),
                        ),
                        IconButton(
                          tooltip: lib.t('Clear selection', 'Снять выделение'),
                          onPressed: _clearBlockRange,
                          icon: const Icon(AppIcons.close),
                        ),
                      ],
                    ),
                  ),
                ),
              if (phone && _pickedListItems == null)
                SafeArea(top: false, child: editingToolbar(phone: true)),
            ],
          );
        },
        ),
      ),
    );
    final surface = Material(type: MaterialType.transparency, child: editor);
    final target = Theme.of(context).platform;
    if (target != TargetPlatform.windows && target != TargetPlatform.android) {
      return surface;
    }
    return NoteFileDropTarget(
      document: note,
      enabled: _canReceiveFileDrop,
      russian: lib.ru,
      canReceive: () => _canReceiveFileDrop,
      insert: _insertDroppedAttachments,
      child: surface,
    );
  }

  /// Keep the disclosure control inside the row's hit area but out of the
  /// document text column, so revealing it never reflows a heading.
  Widget _headingWithChevron(
    Map<String, dynamic> block,
    Widget body,
    double gutter,
    double indent,
    bool phone,
  ) {
    final id = block['id'] as String;
    final collapsed = block['collapsed'] == true;
    final touch = phone || Theme.of(context).platform == TargetPlatform.android;
    final show = touch || collapsed || _hoveredHeadingId == id;
    final foreground = Theme.of(context).colorScheme.onSurfaceVariant;
    return MouseRegion(
      key: ValueKey('heading-hover-$id'),
      onEnter: (_) => setState(() => _hoveredHeadingId = id),
      onExit: (_) {
        if (_hoveredHeadingId == id) {
          setState(() => _hoveredHeadingId = null);
        }
      },
      child: Stack(
        children: [
          body,
          if (show)
            Positioned(
              left: indent,
              width: gutter,
              top: 0,
              height: SectionTree.levelOf(block) == 1 ? 36 : 32,
              child: Tooltip(
                message: collapsed
                    ? lib.t('Expand section', 'Развернуть раздел')
                    : lib.t('Collapse section', 'Свернуть раздел'),
                child: InkWell(
                  key: ValueKey('collapse-$id'),
                  borderRadius: BorderRadius.circular(9),
                  onTap: () => toggleCollapse(block),
                  child: AnimatedRotation(
                    turns: collapsed ? -.25 : 0,
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: touch ? 20 : 18,
                      color: foreground,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<String> _parsedNoteTags() {
    final seen = <String>{};
    final out = <String>[];
    for (final m in RegExp(r'#[\p{L}\p{N}_-]+', unicode: true).allMatches(note.tags)) {
      final raw = m.group(0)!;
      if (seen.add(raw.toLowerCase())) out.add(raw);
    }
    return out;
  }

  /// Inspector actions use the editor history just like inline tag edits.
  void addTag(String raw) {
    if (_canFind) _commitTagInput(raw);
  }

  void removeTag(String tag) {
    final normalized = TagUtils.normalize(tag);
    if (_canFind && normalized.isNotEmpty) _removeTag(normalized);
  }

  void _commitTagInput(String raw) {
    final tokens = raw
        .split(RegExp(r'[\s,]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (tokens.isEmpty) {
      setState(() => _tagInputSuggestions = const []);
      return;
    }
    final current = _parsedNoteTags();
    final existingLower = current.map((t) => t.toLowerCase()).toSet();
    bool added = false;
    for (final tok in tokens) {
      final normalized = TagUtils.normalize(tok);
      if (normalized.isEmpty) continue;
      if (existingLower.add(normalized)) {
        current.add(normalized);
        added = true;
      }
    }
    _tagInput.clear();
    _tagInputSuggestions = const [];
    if (added) {
      note.tags = current.join(' ');
      tags.text = note.tags;
      recordChange();
    } else {
      setState(() {});
    }
  }

  /// Keep an already-open editor aligned with a tag edit made by Library.
  /// Its text and mark offsets were changed together: don't apply a second
  /// controller diff to the saved marks.
  void syncAfterTagEdit(Note expected) {
    if (!mounted || !identical(note, expected)) return;
    final snapshot = document();
    if (_history.isNotEmpty && _history.last == snapshot) return;

    _pendingQuoteEnter = null;
    if (title.text != note.title) title.text = note.title;
    if (tags.text != note.tags) tags.text = note.tags;
    for (final block in note.blocks) {
      final c = controllers[block['id']];
      final next = block['text'];
      if (c == null || next is! String || !TagUtils.isTagTextBlock(block)) {
        continue;
      }
      final marks = block['marks'] as List? ?? const [];
      if (c.text == next && jsonEncode(c.marks) == jsonEncode(marks)) {
        continue;
      }
      final selection = c.selection;
      c.marks = marks.map((m) => Map<String, dynamic>.from(m as Map)).toList();
      c.previous = next;
      c.misspelled = const [];
      c.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(
          offset: selection.isValid
              ? selection.extentOffset.clamp(0, next.length)
              : next.length,
        ),
      );
    }
    _cancelItemSelection();
    _clearBlockRange();
    _history.add(snapshot);
    if (_history.length > 150) _history.removeAt(0);
    _future.clear();
    setState(() => _restoreVersion++);
  }

  Future<void> _showEditorTagMenu(String tag, Offset pos) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: [
        PopupMenuItem(
          value: 'color',
          child: Text(tagColorAction(lib)),
        ),
        PopupMenuItem(
          value: 'plain',
          child: Text(
            lib.t('Convert to plain text', 'Преобразовать в обычный текст'),
          ),
        ),
        PopupMenuItem(
          value: 'remove',
          child: Text(
            lib.t('Remove tag', 'Удалить тег'),
            style: const TextStyle(color: Colors.red),
          ),
        ),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'color') {
      await showTagColorPicker(context, lib, tag);
    } else if (action == 'plain') {
      final target = note;
      if (await lib.convertTagToPlainText(tag, onlyNote: target) > 0) {
        syncAfterTagEdit(target);
      }
    } else if (action == 'remove') {
      _removeTag(tag);
    }
  }

  void _removeTag(String tagToRemove) {
    final current = _parsedNoteTags()
      ..removeWhere((t) => t.toLowerCase() == tagToRemove.toLowerCase());
    note.tags = current.join(' ');
    tags.text = note.tags;
    recordChange();
  }

  Widget _buildTagsEditor(ColorScheme cs) {
    final tagList = _parsedNoteTags();
    return Padding(
      key: const ValueKey('editor-tags-bar'),
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                key: const ValueKey('editor-tag-input'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: .65),
                  ),
                ),
                child: IntrinsicWidth(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 88,
                      maxWidth: 220,
                    ),
                    child: TextField(
                      controller: _tagInput,
                      onChanged: (v) {
                        if (v.endsWith(' ') || v.endsWith(',')) {
                          _commitTagInput(v);
                        } else {
                          final trimmed = v.trim();
                          setState(() {
                            _tagInputSuggestions = trimmed.isEmpty
                                ? const []
                                : TagUtils.suggestions(
                                    lib.tags(),
                                    trimmed,
                                    exclude: note.tagSet,
                                    limit: 6,
                                  );
                          });
                        }
                      },
                      onSubmitted: _commitTagInput,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.2,
                        leadingDistribution: TextLeadingDistribution.even,
                        color: cs.onSurface,
                      ),
                      decoration: InputDecoration(
                        floatingLabelBehavior: FloatingLabelBehavior.always,
                        prefixText: '# ',
                        prefixStyle: TextStyle(
                          fontSize: 13.5,
                          height: 1.2,
                          leadingDistribution: TextLeadingDistribution.even,
                          fontWeight: FontWeight.w600,
                          color: cs.primary,
                        ),
                        hintText: lib.t('Add tag', 'Добавить тег'),
                        hintStyle: TextStyle(
                          fontSize: 13.5,
                          height: 1.2,
                          leadingDistribution: TextLeadingDistribution.even,
                          color: cs.onSurfaceVariant.withValues(alpha: .75),
                        ),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ),
              ),
              for (final tag in tagList)
                TagPill(
                  key: ValueKey('editor-tag-$tag'),
                  tag: tag,
                  searchQuery: _globalSearch,
                  onRemove: () => _removeTag(tag),
                  onSecondaryTapDown: (d) =>
                      _showEditorTagMenu(tag, d.globalPosition),
                  onLongPressStart: (d) =>
                      _showEditorTagMenu(tag, d.globalPosition),
                ),
            ],
          ),
          if (_tagInputSuggestions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in _tagInputSuggestions)
                    TagPill(
                      key: ValueKey('tag-suggest-$s'),
                      tag: s,
                      fontSize: 12,
                      onTap: () => _commitTagInput(s),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final months = lib.ru
        ? [
            'января',
            'февраля',
            'марта',
            'апреля',
            'мая',
            'июня',
            'июля',
            'августа',
            'сентября',
            'октября',
            'ноября',
            'декабря',
          ]
        : [
            'January',
            'February',
            'March',
            'April',
            'May',
            'June',
            'July',
            'August',
            'September',
            'October',
            'November',
            'December',
          ];
    return '${d.day} ${months[d.month - 1]} ${d.year}  ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  TextAlign _resolveAlign(Map<String, dynamic> b) => switch (b['align']) {
    'center' => TextAlign.center,
    'right' => TextAlign.right,
    'justify' => TextAlign.justify,
    _ => TextAlign.start,
  };

  Widget block(Map<String, dynamic> b, {bool completed = false}) {
    completed = completed || (b['type'] == 'check' && b['done'] == true);
    final cs = Theme.of(context).colorScheme;
    switch (b['type']) {
      case 'divider':
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            final i = note.blocks.indexOf(b);
            if (i < 0) return;
            Map<String, dynamic> target;
            if (i + 1 < note.blocks.length &&
                (note.blocks[i + 1]['type'] == 'text' ||
                    note.blocks[i + 1]['type'] == 'check')) {
              target = note.blocks[i + 1];
            } else {
              target = {
                'id': uid(),
                'type': 'text',
                'text': '',
                'marks': <dynamic>[],
              };
              setState(() => note.blocks.insert(i + 1, target));
              recordChange();
            }
            final tc = controller(target);
            tc.selection = const TextSelection.collapsed(offset: 0);
            active = tc;
            activeId = target['id'] as String;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) focus(target['id'] as String).requestFocus();
            });
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Divider(
              key: ValueKey('divider-${b['id']}'),
              height: 1,
              thickness: 1.2,
              color: cs.outlineVariant,
            ),
          ),
        );
      case 'text':
      case 'check':
        final c = controller(b);
        c.searchQuery = _globalSearch;
        final blockIndex = note.blocks.indexOf(b);
        final backlink = _backlinkHighlight;
        final highlightedLink = backlink != null && _outlineAvailable &&
            backlink.blockId == b['id'] && backlink.start != null &&
            LinkUtils.extractBlockLinks(b).any((link) => link.isInternal &&
                link.noteId == backlink.targetNoteId && link.sectionBlockId == backlink.sectionBlockId &&
                link.start == backlink.start && link.end == backlink.end);
        c.findHighlights = [
          if (highlightedLink) (start: backlink.start!, end: backlink.end!),
          for (final hit in _renderFindHits[blockIndex] ?? const <NoteFindHit>[])
            if (hit.row == null)
              (start: hit.start, end: hit.end),
        ];
        final isQuote = b['quote'] == true;
        final isRtl = b['dir'] == 'rtl';
        final isListOrCheck = b['type'] == 'check' || b['list'] != null;
        final picked = _pickedListItems?.contains(b['id']) == true;
        final range = picked ? (start: 0, end: c.text.length, wholeItem: true) : _rangeSlices[b['id']];
        final selectionTheme = TextSelectionTheme.of(context);
        final highlightColor = selectionTheme.selectionColor ??
            cs.primary.withValues(alpha: cs.brightness == Brightness.dark ? .38 : .32);
        c._documentHighlight = range == null || range.start == range.end
            ? null
            : (range: TextRange(start: range.start, end: range.end), color: highlightColor);
        final hasSelection = _rangeAnchor == null &&
            c.selection.isValid && !c.selection.isCollapsed && activeId == b['id'];
        Widget field = TextField(
          // A quote/list can change its decoration around this same block while
          // typing. Reparent the existing EditableText (and its IME client).
          key: GlobalObjectKey(c),
          controller: c,
          inputFormatters: [
            TextInputFormatter.withFunction((old, next) {
              _typedListEnter=null;
              final liveList=b['type']=='check'||b['list']!=null;
              if(liveList && !_hasComposition(next) && next.selection.isValid &&
                  next.selection.isCollapsed && old.selection.isValid) {
                final a=old.selection.start,z=old.selection.end;
                if(z<=old.text.length && next.selection.extentOffset==a+1 &&
                    next.text==old.text.replaceRange(a,z,'\n')) {
                  _typedListEnter=(id:b['id'] as String,text:next.text,offset:a);
                }
              }
              if(_hasComposition(old) && !_hasComposition(next) && old.text==next.text) {
                scheduleMicrotask(() {
                  if(mounted && c.value==next && note.blocks.contains(b)) _applyVisualInput(b,c);
                });
              }
              if (_recognizeImeMarkdown(b, c, old, next)) return next;
              final listCommit=_formatInitialListPrefix(b,c,old,next);
              if(listCommit!=null) return listCommit;
              final delimiter = InlineTag.delimiter(old, next);
              if (delimiter != null) {
                final finished = _finishInlineTag(b, old, newline: delimiter == '\n');
                if (finished != null) {
                  final offset=finished.selection.extentOffset-1;
                  if(liveList && delimiter=='\n' && offset>=0 &&
                      offset<finished.text.length && finished.text[offset]=='\n') {
                    _typedListEnter=(id:b['id'] as String,text:finished.text,offset:offset);
                  }
                  return finished;
                }
              }
              final formatted=b['quote']==true ? _formatQuoteInput(b, c, old, next) : next;
              _recognizeImeUrl(b,old,formatted);
              return formatted;
            }),
          ],
          readOnly: _rangeAnchor != null || _pickedListItems != null,
          onTap: () {
            _preferredCaretX = -1;
            if (_rangePick != null && c.selection.isValid) {
              _pickBlockRangeEnd(b['id'] as String, c.selection.extentOffset);
              return;
            }
          },
          onChanged: (v) {
            if (_hasComposition(c.value)||identical(_deferredVisual?.ctrl,c)) return;
            if (_imeMarkdownInsertion?.id == b['id'] &&
                _imeMarkdownInsertion?.after.text == v) return;
            if (_imeLiteralInsertion?.id == b['id'] &&
                _imeLiteralInsertion?.text == v) {
              _imeLiteralInsertion = null;
              return;
            }
            _preferredCaretX = -1;
            final enter=_typedListEnter;
            _typedListEnter=null;
            if(_applyVisualInput(b,c)) { _ensureActiveBlockVisible(); return; }
            c.maybeTransform(typography:lib.typographicReplacements,
                autoCorrect:lib.autoCorrect,ru:lib.ru);
            if(b['quote']==true || _handleHeadingEnter(b,c)) {
              _ensureActiveBlockVisible();return;
            }
            if(enter!=null && enter.id==b['id'] && enter.text==c.text) {
              continueList(b,c.text,insertedAt:enter.offset);
            }
          },
          textAlign: _resolveAlign(b),
          textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
          contextMenuBuilder: (ctx, editableTextState) {
            if(_namedLinkOpening ||
                (Theme.of(ctx).platform==TargetPlatform.android &&
                 _namedLinkPress?.id==b['id'])) return const SizedBox.shrink();
            // A linked paragraph may rebuild its toolbar during selection.
            // Keep the mouse anchor until the next input, not just first build.
            final pointer = _spellMenuPointer;
            if (_rangeAnchor != null) {
              _spellMenuPointer = null;
              return AdaptiveTextSelectionToolbar.buttonItems(
                anchors: editableTextState.contextMenuAnchors,
                buttonItems: [
                  ContextMenuButtonItem(
                    type: ContextMenuButtonType.copy,
                    onPressed: () {
                      editableTextState.hideToolbar();
                       _copyBlockRange();
                     },
                   ),
                   ContextMenuButtonItem(
                     type: ContextMenuButtonType.cut,
                     onPressed: () {
                       editableTextState.hideToolbar();
                       unawaited(_cutBlockRange());
                     },
                   ),
                 ],
               );
            }
            final items = documentSelectionItems(ctx,editableTextState.contextMenuButtonItems).map((item) {
              if (item.type == ContextMenuButtonType.paste) {
                return ContextMenuButtonItem(
                  type: item.type,
                  label: item.label,
                  onPressed: () {
                    editableTextState.hideToolbar();
                    _smartPasteInBlock(b, c);
                  },
                );
              }
              if (item.type == ContextMenuButtonType.copy) {
                return ContextMenuButtonItem(
                  type: item.type,
                  label: item.label,
                  onPressed: () {
                    editableTextState.hideToolbar();
                    copyRichSelection(silent: true, controllerOverride: c);
                  },
                );
              }
              if (item.type == ContextMenuButtonType.cut) {
                return ContextMenuButtonItem(
                  type: item.type,
                  label: item.label,
                  onPressed: () {
                    editableTextState.hideToolbar();
                    cutRichSelection(controllerOverride: c, blockOverride: b);
                  },
                );
              }
              return item;
             }).toList();
             final copyIndex = items.indexWhere(
               (item) => item.type == ContextMenuButtonType.copy,
             );
             if (isListOrCheck && _canPickListItems) {
               items.insert(copyIndex + 1, ContextMenuButtonItem(
                 label: lib.t('Select items…', 'Выбрать пункты…'),
                 onPressed: () {
                   editableTextState.hideToolbar();
                   _startItemSelection(b);
                 },
               ));
             }
             if (isListOrCheck && Theme.of(ctx).platform != TargetPlatform.android) {
               items.insert(
                 copyIndex + 1,
                 ContextMenuButtonItem(
                   label: lib.t('Select list', 'Выделить список'),
                   onPressed: () {
                     editableTextState.hideToolbar();
                     _selectContiguousList(b);
                   },
                 ),
               );
             }
             if (c.selection.isValid && !c.selection.isCollapsed) {
              items.insert(
                copyIndex < 0 ? items.length : copyIndex + 1,
                ContextMenuButtonItem(
                  label: lib.t('Insert link…', 'Вставить ссылку…'),
                  onPressed: () {
                    editableTextState.hideToolbar();
                    insertOrEditLink(targetBlock: b);
                  },
                ),
              );

            }
            if (Theme.of(ctx).platform==TargetPlatform.windows && _canFind &&
                !note.locked && pointer?.id==b['id']) {
              final link=_namedLinkAt(b,pointer!.position);
              if(link!=null) {
                final snapshot=c.text;
                items.insert(0,ContextMenuButtonItem(
                  label:lib.t('Edit link…','Редактировать ссылку…'),
                  onPressed:() {
                    _spellMenuPointer=null;
                    editableTextState.hideToolbar();
                    if(mounted && _canFind && !note.locked && c.text==snapshot &&
                        note.blocks.contains(b) && identical(controllers[b['id']],c) &&
                        LinkUtils.extractBlockLinks(b).any((l)=>_sameLink(l,link))) {
                      unawaited(insertOrEditLink(targetBlock:b,existingLink:link));
                    }
                  },
                ));
              }
            }
            if (Theme.of(ctx).platform == TargetPlatform.windows &&
                _canFind && !note.locked && pointer?.id == b['id'] &&
                c._spellingSnapshot == c.text) {
              final render = editableTextState.renderEditable;
              final local = render.globalToLocal(pointer!.position);
              for (final span in c.misspelled) {
                final boxes = render.getBoxesForSelection(TextSelection(
                  baseOffset: span.start, extentOffset: span.end));
                if (!boxes.any((box) => box.toRect().contains(local))) continue;
                final snapshot = c.text;
                final word = snapshot.substring(span.start, span.end).toLowerCase();
                if (lib.customDictionary.any((w) => w.toLowerCase() == word)) break;
                final target = note;
                final suggestions = c._spellingSuggestions[(span.start, span.end)] ?? const <String>[];
                items.insertAll(0, [
                  for (final suggestion in suggestions)
                    ContextMenuButtonItem(
                      label: suggestion,
                      onPressed: () {
                        _spellMenuPointer = null;
                        editableTextState.hideToolbar();
                        if (!mounted || !identical(note, target) || !_canFind ||
                            note.locked || _rangeAnchor != null ||
                            lib.customDictionary.any((w) => w.toLowerCase() == word) ||
                            !identical(controllers[b['id']], c)) return;
                        c.replaceSpelling(span.start, span.end, snapshot, suggestion);
                      },
                    ),
                ]);
                break;
              }
            }
            return AdaptiveTextSelectionToolbar.buttonItems(
              anchors: editableTextState.contextMenuAnchors,
              buttonItems: items,
            );
          },
          scrollPadding: const EdgeInsets.only(top: 16, bottom: 28),
          focusNode: focus(b['id']),
          maxLines: null,
          keyboardType: TextInputType.multiline,
          // EditableText's default forced strut locks every visual line to
          // this 17dp base font. A 28dp H1 span would then overlap the next
          // line. Disable the forced strut only for blocks with larger rich
          // text so ordinary checklist/paragraph spacing stays unchanged.
          strutStyle: c.marks.any((mark) {
            final kind = mark['s'] as String;
            return const ['title','heading','subheading'].contains(kind) ||
                (kind.startsWith('size:') &&
                    (double.tryParse(kind.substring(5)) ?? 17) > 17);
          }) ? const StrutStyle(forceStrutHeight: false) : null,
          style: TextStyle(
            fontFamily: 'MangoInter',
            fontSize: 17,
            height: isListOrCheck
                ? 1.25
                : ((Platform.isAndroid || MediaQuery.sizeOf(context).width < 600)
                      ? 1.32
                      : 1.38),
            fontStyle: isQuote ? FontStyle.italic : null,
            color: b['done'] == true
                ? cs.onSurfaceVariant
                : isQuote
                ? cs.onSurface.withValues(alpha: .88)
                : cs.onSurface,
            decoration: completed ? TextDecoration.lineThrough : null,
          ),
          decoration: InputDecoration(
            hintText: b['type'] == 'check'
                ? lib.t('To do', 'Задача')
                : (note.blocks.length == 1
                      ? lib.t('Start writing…', 'Начните писать…')
                      : null),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            isCollapsed: true,
            contentPadding: EdgeInsets.symmetric(
              vertical: isListOrCheck ? 1 : 2,
            ),
            hintStyle: TextStyle(
              color: cs.onSurface.withValues(alpha: .27),
            ),
          ),
        );

        if (Theme.of(context).platform == TargetPlatform.windows ||
            Theme.of(context).platform == TargetPlatform.android) {
          field = Listener(
            onPointerDown: (event) {
              if(Theme.of(context).platform==TargetPlatform.windows) {
                _spellMenuPointer = event.buttons == kSecondaryButton
                    ? (id: b['id'] as String, position: event.position) : null;
              }
              _namedLinkDown(b,c,event);
            },
            onPointerMove: _namedLinkMove,
            onPointerUp: (event)=>_namedLinkUp(b,c,event),
            onPointerCancel: (_)=>_cancelNamedLinkTap(),
            child: field,
          );
        }

        Widget marker(Widget child) {
          if (Theme.of(context).platform == TargetPlatform.android && _canPickListItems &&
              _pickedListItems == null) {
            child = GestureDetector(
              key: ValueKey('pick-marker-${b['id']}'),
              behavior: HitTestBehavior.opaque,
              onLongPress: () => _startItemSelection(b),
              child: ConstrainedBox(constraints: const BoxConstraints(minWidth: 28), child: child),
            );
          }
          return range?.wholeItem == true
            ? ColoredBox(
                key: ValueKey('selected-item-marker-${b['id']}'),
                color: highlightColor,
                child: child,
              )
            : child;
        }

        Widget contentRow = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (b['list'] != null)
              marker(
                SizedBox(
                  height: 24,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Text(switch (b['list']) {
                        'bullet' => ListUtils.bulletGlyph(
                          b['indent'] as int? ?? 0,
                        ),
                        'dash' => '—',
                        _ =>
                          '${ListUtils.numberFor(note.blocks, note.blocks.indexOf(b))}.',
                      }, style: TextStyle(fontSize: 16, height: 1.0,
                        decoration: completed ? TextDecoration.lineThrough : null)),
                    ),
                  ),
                ),
              ),
            if (b['type'] == 'check')
              marker(
                SizedBox(
                  width: 28,
                  height: 25,
                  child: Checkbox(
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(4),
                    ),
                    side: BorderSide(color: cs.onSurfaceVariant, width: 1.35),
                    activeColor: cs.primary,
                    checkColor: cs.onPrimary,
                    value: b['done'] ?? false,
                    onChanged: (v) {
                      AppMotion.hapticSelection();
                      toggleCheckItem(b, v);
                    },
                  ),
                ),
              ),
            Expanded(
              child: TextSelectionTheme(
                data: _rangeAnchor == null
                    ? selectionTheme
                    : selectionTheme.copyWith(
                        selectionColor: Colors.transparent,
                      ),
                child: field,
              ),
            ),
            if (hasSelection)
              Draggable<_TextSnippetDrag>(
                data: _TextSnippetDrag(
                  sourceBlockId: b['id'] as String,
                  start: c.selection.start,
                  end: c.selection.end,
                  text: c.extractSelection().text,
                  marks: c.extractSelection().marks,
                ),
                feedback: Material(
                  elevation: 6,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Text(
                      c.extractSelection().text.length > 40
                          ? '${c.extractSelection().text.substring(0, 40)}…'
                          : c.extractSelection().text,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
                child: Tooltip(
                  message: lib.t(
                    'Drag selected text to another paragraph',
                    'Перетащите выделенный текст в другой абзац',
                  ),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6, left: 4),
                    child: Icon(
                      Icons.drag_indicator,
                      size: 16,
                      color: cs.primary,
                    ),
                  ),
                ),
              ),
          ],
        );

        if (isQuote) {
          final theme = Theme.of(context);
          final isDark = theme.brightness == Brightness.dark;
          final quoteTint = cs.primary.withValues(alpha: isDark ? .14 : .09);
          final quoteStroke = FolioTheme.accentStrokeColor(
            theme, Color.alphaBlend(quoteTint, cs.surface),
          );
          contentRow = Container(
            key: ValueKey('quote-${b['id']}'),
            padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
            decoration: BoxDecoration(
              color: quoteTint,
              border: Border(left: BorderSide(color: quoteStroke, width: 4)),
              borderRadius: const BorderRadius.horizontal(
                right: Radius.circular(8),
              ),
            ),
            child: contentRow,
          );
        }

        final blockKey = _blockKeys.putIfAbsent(
          b['id'] as String,
          () => GlobalKey(),
        );
        Widget blockSurface = KeyedSubtree(
          key: blockKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              contentRow,
            ],
          ),
        );

        if (_pickedListItems != null) {
          if (!isListOrCheck) return AbsorbPointer(child: blockSurface);
          return Semantics(
            button: true, selected: picked,
            child: GestureDetector(
              key: ValueKey('pick-list-item-${b['id']}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _togglePickedItem(b),
              onLongPress: Theme.of(context).platform == TargetPlatform.android
                  ? () => _extendPickedRange(b) : null,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: picked ? highlightColor.withValues(alpha: .13) : null,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Row(children: [
                  Padding(padding: const EdgeInsets.only(right: 6),
                    child: Icon(picked ? AppIcons.checkCircle : AppIcons.uncheckedCircle,
                        size: 20, color: picked ? cs.primary : cs.onSurfaceVariant)),
                  Expanded(child: AbsorbPointer(child: blockSurface)),
                ]),
              ),
            ),
          );
        }
        return DragTarget<_TextSnippetDrag>(
          onWillAcceptWithDetails: (d) => d.data.sourceBlockId != b['id'],
          onAcceptWithDetails: (d) {
            final srcBlock = note.blocks
                .where((x) => x['id'] == d.data.sourceBlockId)
                .firstOrNull;
            if (srcBlock == null) return;
            final srcCtrl = controller(srcBlock);
            final srcEnd = d.data.end.clamp(0, srcCtrl.text.length);
            final srcStart = d.data.start.clamp(0, srcEnd);
            srcCtrl.value = TextEditingValue(
              text: srcCtrl.text.replaceRange(srcStart, srcEnd, ''),
              selection: TextSelection.collapsed(offset: srcStart),
            );
            srcBlock['text'] = srcCtrl.text;
            srcBlock['marks'] = srcCtrl.marks;
            final dstPos = c.text.length;
            c.selection = TextSelection.collapsed(offset: dstPos);
            final prefix = c.text.isEmpty || c.text.endsWith(' ') ? '' : ' ';
            c.insertTextWithMode(
              '$prefix${d.data.text}',
              insertedMarks: [
                for (final m in d.data.marks)
                  {
                    'a': (m['a'] as int) + prefix.length,
                    'b': (m['b'] as int) + prefix.length,
                    's': m['s'],
                  },
              ],
            );
            b['text'] = c.text;
            b['marks'] = c.marks;
            recordChange();
          },
          builder: (context, candidates, _) => Container(
            decoration: candidates.isNotEmpty
                ? BoxDecoration(
                    border: Border.all(color: cs.primary.withValues(alpha: .6)),
                    borderRadius: BorderRadius.circular(6),
                  )
                : null,
            child: blockSurface,
          ),
        );
      case 'link':
        final backlink = _backlinkHighlight;
        final highlightedCard = _outlineAvailable && backlink != null &&
            backlink.blockId == b['id'] && backlink.start == null &&
            backlink.targetNoteId == b['noteId'] && backlink.sectionBlockId == b['sectionBlockId'];
        return KeyedSubtree(
          key: _blockKeys.putIfAbsent(b['id'] as String, () => GlobalKey()),
          child: Container(
            decoration: highlightedCard ? BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: cs.primary, width: 2),
            ) : null,
            child: _globalSearch?.ranges((b['url'] ?? '').toString()).isNotEmpty != true
                ? _buildLinkPreviewCard(b, cs)
                : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    _buildLinkPreviewCard(b, cs),
                    searchHighlightedText(context, (b['url'] ?? '').toString(), _globalSearch,
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  ]),
          ),
        );
      case 'table':
        final index = note.blocks.indexOf(b);
        final hits = _renderFindHits[index] ?? const <NoteFindHit>[];
        return TableBlockWidget(
          key: _findTableKeys.putIfAbsent(b['id'] as String, () => GlobalKey<TableBlockWidgetState>()),
          globalSearch: _globalSearch,
          findCells: {
            for (final m in hits)
              if (m.block == index && m.row != null) (m.row!, m.col!),
          },
          block: b,
          lib: lib,
          restoreVersion: _restoreVersion,
          onChanged: recordChange,
          onConvertToText: () => convertTableToText(b),
        );
      case 'drawing':
        return InkWell(
          onTap: () => draw(b),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 250,
              width: double.infinity,
              child: CustomPaint(
                painter: InkPainter(b['strokes'] ?? [], grid: true),
              ),
            ),
          ),
        );
      case 'file':
        final name = (b['name'] as String?) ?? 'file';
        final rawData = (b['data'] as String?) ?? '';
        final image = RegExp(
          r'\.(png|jpe?g|gif|webp|bmp)$',
          caseSensitive: false,
        ).hasMatch(name);
        final cacheHint =
            (b['sha256'] ?? b['attachmentId'] ?? b['id'])?.toString();
        if (image) {
          final provider = ImageByteCache.providerFor(
            rawData,
            idHint: cacheHint,
          );
          void openFullImage() {
            showDialog(
              context: context,
              builder: (_) => ExpandedImageViewer(image: provider),
            );
          }

          final fullWidthImage =
              Platform.isAndroid || MediaQuery.sizeOf(context).width < 600;
          final preview = Align(
            alignment: Alignment.centerLeft,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Stack(
                children: [
                  GestureDetector(
                    onTap: openFullImage,
                    child: fullWidthImage
                        ? SizedBox(
                            width: double.infinity,
                            child: Image(
                              image: provider,
                              gaplessPlayback: true,
                              width: double.infinity,
                              fit: BoxFit.fitWidth,
                              errorBuilder: (_, _, _) => const Padding(
                                padding: EdgeInsets.all(20),
                                child: Icon(Icons.broken_image_outlined),
                              ),
                            ),
                          )
                        : ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 360),
                            child: Image(
                              image: provider,
                              gaplessPlayback: true,
                              fit: BoxFit.contain,
                              errorBuilder: (_, _, _) => const Padding(
                                padding: EdgeInsets.all(20),
                                child: Icon(Icons.broken_image_outlined),
                              ),
                            ),
                          ),
                  ),
                  Positioned(
                    right: 8,
                    top: 8,
                    child: Material(
                      color: Colors.black.withValues(alpha: 0.48),
                      shape: const CircleBorder(),
                      child: PopupMenuButton<String>(
                        key: ValueKey('img-menu-${b['id']}'),
                        tooltip: lib.t('Image actions', 'Действия с изображением'),
                        icon: const Icon(
                          AppIcons.more,
                          size: 18,
                          color: Colors.white,
                        ),
                        padding: const EdgeInsets.all(4),
                        constraints: const BoxConstraints(
                          minWidth: 30,
                          minHeight: 30,
                        ),
                        onSelected: (action) async {
                          if (action == 'open') {
                            openFullImage();
                          } else if (action == 'download') {
                            try {
                              final savedPath = await Native.saveToDownloads(
                                name,
                                rawData,
                              );
                              if (savedPath != null && mounted) {
                                final messenger = ScaffoldMessenger.of(context);
                                messenger.hideCurrentSnackBar();
                                final ctrl = messenger.showSnackBar(
                                  SnackBar(
                                    duration: const Duration(seconds: 2),
                                    behavior: SnackBarBehavior.floating,
                                    content: Text(
                                      lib.t(
                                        'Saved to Downloads',
                                        'Сохранено в Загрузки',
                                      ),
                                    ),
                                  ),
                                );
                                Timer(const Duration(seconds: 2), () {
                                  if (mounted) ctrl.close();
                                });
                              }
                            } catch (e) {
                              error(e);
                            }
                          } else if (action == 'delete') {
                            setState(() => note.blocks.remove(b));
                            recordChange();
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'open',
                            child: Row(
                              children: [
                                const Icon(Icons.fullscreen, size: 18),
                                const SizedBox(width: 8),
                                Text(
                                  lib.t('Open full size', 'Открыть полностью'),
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'download',
                            child: Row(
                              children: [
                                const Icon(Icons.download_outlined, size: 18),
                                const SizedBox(width: 8),
                                Text(
                                  lib.t(
                                    'Save to Downloads',
                                    'Скачать в Загрузки',
                                  ),
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                  color: cs.error,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  lib.t('Delete', 'Удалить'),
                                  style: TextStyle(color: cs.error),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
          if (_globalSearch?.ranges(name).isNotEmpty != true) return preview;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            searchHighlightedText(context, name, _globalSearch,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            preview,
          ]);
        }
        if (_voiceAudio.supported && !note.locked && !note.purged &&
            note.deleted == null && RegExp(r'\.(m4a|mp3|wav|ogg)$',
                caseSensitive: false).hasMatch(name)) {
          final owner = note;
          bool allowed() => mounted && identical(note, owner) && !owner.locked &&
              !owner.purged && owner.deleted == null &&
              owner.blocks.any((block) => identical(block, b));
          Future<String> loadAudio() async {
            if (!allowed()) return '';
            if (rawData.isNotEmpty) return rawData;
            final path = b['relPath'] as String?;
            if (path == null) return '';
            final data = await lib.attachments.readBase64(path) ?? '';
            return allowed() ? data : '';
          }
          Future<void> openAudio(bool save) async {
            try {
              final data = await loadAudio();
              if (!allowed() || data.isEmpty) return;
              if (save) {
                await Native.saveToDownloads(name, data);
              } else {
                await Native.open(name, data);
              }
            } catch (e) { error(e); }
          }
          return VoiceAttachmentPlayer(
            key: ValueKey((owner.id, b['id'], cacheHint)),
            backend: _voiceAudio, name: name, loadData: loadAudio,
            translate: lib.t, isAllowed: allowed, globalSearch: _globalSearch,
            durationMs: (b['voiceDurationMs'] as num?)?.toInt() ?? 0,
            onOpen: () => openAudio(false), onSave: () => openAudio(true),
            onTranscribe: openTranscription != null && name.toLowerCase().endsWith('.m4a') &&
                !(b['voiceCapture'] == true && b['voiceTranscriptBlockId'] != null)
                ? () async {
                    if (!allowed()) return;
                    final open = openTranscription;
                    if (open == null) return;
                    final transcript = await open(context, loadAudio, allowed, lib.t);
                    if (transcript == null || transcript.trim().isEmpty || !allowed()) return;
                    if (b['voiceCapture'] == true) {
                      if (lib.insertVoiceTranscript(owner, b['id'] as String, transcript)) {
                        if (mounted) setState(() {});
                        recordChange();
                      }
                      return;
                    }
                    final index = owner.blocks.indexWhere((block) => identical(block, b));
                    if (index < 0) return;
                    setState(() => owner.blocks.insert(index + 1, {
                      'id': uid(), 'type': 'text', 'text': transcript,
                      'marks': <dynamic>[],
                    }));
                    recordChange();
                  }
                : null,
            onDelete: () {
              if (!allowed()) return;
              setState(() => owner.blocks.remove(b));
              recordChange();
            },
          );
        }
        if (!note.locked &&
            !note.purged &&
            (Platform.isWindows || Platform.isAndroid) &&
            name.toLowerCase().endsWith('.pdf')) {
          return PdfAttachmentPreview(
            key: ValueKey((note.id, b['id'], cacheHint)),
            name: name,
            globalSearch: _globalSearch,
            translate: lib.t,
            loadData: () async {
              if (rawData.isNotEmpty) return rawData;
              final path = b['relPath'] as String?;
              if (path == null) return '';
              return await lib.attachments.readBase64(path) ?? '';
            },
          );
        }
        final bytes = ImageByteCache.bytesFor(rawData, idHint: cacheHint);
        return Container(
          decoration: BoxDecoration(
            border: Border.all(color: cs.outlineVariant),
            borderRadius: BorderRadius.circular(10),
          ),
          child: ListTile(
            dense: true,
            leading: Icon(
              name.toLowerCase().endsWith('.pdf')
                  ? Icons.picture_as_pdf_outlined
                  : Icons.insert_drive_file_outlined,
              color: cs.primary,
            ),
            title: searchHighlightedText(context, name, _globalSearch, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              '${(bytes.length / 1024).toStringAsFixed(0)} KB · ${lib.t('Click to open', 'Нажмите, чтобы открыть')}',
              style: const TextStyle(fontSize: 11),
            ),
            trailing: const Icon(Icons.open_in_new, size: 16),
            onTap: () async {
              try {
                await Native.open(name, rawData);
              } catch (e) {
                error(e);
              }
            },
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildLinkPreviewCard(Map<String,dynamic> block,ColorScheme cs) {
    final targetId=block['noteId'] as String?;
    final sectionId=block['sectionBlockId'] as String?;
    final url=(block['url']??'').toString();
    final storedLabel=(block['title']??'').toString();
    final fallback=storedLabel.trim().isNotEmpty?storedLabel:
        (url.isNotEmpty?url:lib.t('Note','Заметка'));
    final label=targetId!=null && block['autoTitle']==true
        ? LinkUtils.resolveTargetLabel(lib.notes,targetId,sectionBlockId:sectionId)??fallback
        : fallback;
    final link=ParsedLink(start:0,end:label.length,displayText:label,
      isInternal:targetId!=null,noteId:targetId,sectionBlockId:sectionId,
      url:targetId==null?url:null);
    Future<void> edit() async {
      if(note.locked || !_canFind)return;
      final result=await showLinkDialog(context:context,lib:lib,currentNoteId:note.id,
        initialText:label,initialUrl:link.url,initialNoteId:targetId,
        initialSectionId:sectionId,editing:true);
      if(result==null || !mounted || !_canFind || !note.blocks.contains(block))return;
      if(result.removed) {
        setState(()=>note.blocks.remove(block));
        recordChange();
        return;
      }
      final target=_resolveLinkNoteId(result);
      if(result.isInternal && target==null)return;
      final style=result.isInternal
          ? LinkUtils.encodeNoteLink(target!,sectionBlockId:result.sectionBlockId,autoTitle:true)
          : LinkUtils.encodeExternal(result.url!);
      final index=note.blocks.indexOf(block);
      // A user-confirmed edit converts this single old card to one inline
      // block, retaining its original block identity.
      setState(()=>note.blocks[index]={
        'id':block['id'],'type':'text','text':result.displayText,
        'marks':[{'a':0,'b':result.displayText.length,'s':style}],
        if((block['description']??'').toString().trim().isNotEmpty)
          'description':block['description'],
      });
      recordChange();
    }
    final platform=Theme.of(context).platform;
    final mobile=platform==TargetPlatform.android;
    return Align(
      alignment:AlignmentDirectional.centerStart,
      child:InkWell(
        key:ValueKey('legacy-inline-link-${block['id']}'),
        onTap:() {
          if(note.locked || !_canFind)return;
          final id=block['id'] as String;
          if(platform==TargetPlatform.windows && HardwareKeyboard.instance.isControlPressed ||
              (mobile && _armedLegacyLink==id) ||
              (!mobile && platform!=TargetPlatform.windows)) {
            _armedLegacyLink=null;
            unawaited(_activateLink(block,link));
          } else {
            _armedLegacyLink=id;
          }
        },
        onLongPress:mobile?() {
          _armedLegacyLink=null;
          unawaited(edit());
        }:null,
        onSecondaryTap:platform==TargetPlatform.windows?() {
          _armedLegacyLink=null;
          unawaited(edit());
        }:null,
        child:Padding(padding:const EdgeInsets.symmetric(vertical:3),
          child:searchHighlightedText(context,label, label==block['title']?_globalSearch:null,
            style:TextStyle(
              color:targetId!=null && _isUnavailableLinkTarget(targetId)
                  ? cs.error : cs.primary,
              decoration:targetId!=null && _isUnavailableLinkTarget(targetId)
                  ? TextDecoration.combine([TextDecoration.underline,TextDecoration.lineThrough])
                  : TextDecoration.underline))),
      ),
    );
  }

  @override
  void dispose() {
    _visualPrefixTimer?.cancel();
    _cancelNamedLinkTap();
    _itemSelectionFocus.dispose();
    _historyFocus.dispose();
    _spellTimer?.cancel();
    _scrollController.dispose();
    title.dispose();
    titleFocus.dispose();
    tags.dispose();
    _tagInput.dispose();
    for (final c in controllers.values) {
      c.dispose();
    }
    for (final f in focuses.values) {
      f.dispose();
    }
    super.dispose();
  }
}
