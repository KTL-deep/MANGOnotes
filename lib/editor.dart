import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/cupertino.dart' show CupertinoTextSelectionControls;
import 'data/image_cache.dart';
import 'data/shortcut_config.dart';
import 'data/smart_folder_rules.dart';
import 'data/smart_search.dart';
import 'drawing.dart';
import 'editor/emoji_picker.dart';
import 'editor/link_utils.dart';
import 'editor/list_table_utils.dart';
import 'editor/math_engine.dart';
import 'editor/rich_text_utils.dart';
import 'editor/spell_dialog.dart';
import 'editor/table_block.dart';
import 'library.dart';
import 'models.dart';
import 'platform.dart';
import 'ui/icons.dart';
import 'ui/link_dialog.dart';
import 'ui/motion.dart';
import 'ui/tag_pill.dart';
import 'ui/theme.dart';

/// A native editable text field with persisted formatting ranges,
/// multi-color highlights, fonts/sizes/colors, rich paste, and spellcheck underlines.
class MarkController extends TextEditingController {
  List<Map<String, dynamic>> marks;
  String previous;
  final pendingStyles = <String>{};
  bool typingOverride = false;
  TextSelection _previousSelection = const TextSelection.collapsed(offset: -1);
  TextSelection lastValidSelection = const TextSelection.collapsed(offset: 0);
  bool _preservingPending = false;
  List<({int start, int end})> misspelled = const [];
  List<TextMatchRange> searchMatches = const [];
  TextMatchRange? activeSearchMatch;
  bool _suppressTransform = false;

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
    final cuts = <int>{0, text.length};
    for (final m in marks) {
      cuts.add((m['a'] as int).clamp(0, text.length));
      cuts.add((m['b'] as int).clamp(0, text.length));
    }
    for (final sp in misspelled) {
      cuts.add(sp.start.clamp(0, text.length));
      cuts.add(sp.end.clamp(0, text.length));
    }
    for (final sm in searchMatches) {
      cuts.add(sm.start.clamp(0, text.length));
      cuts.add(sm.end.clamp(0, text.length));
    }
    if (activeSearchMatch != null) {
      cuts.add(activeSearchMatch!.start.clamp(0, text.length));
      cuts.add(activeSearchMatch!.end.clamp(0, text.length));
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
    final linkColor = Theme.of(context).colorScheme.primary;
    final sorted = cuts.toList()..sort();
    return TextSpan(
      style: style,
      children: [
        for (int i = 0; i < sorted.length - 1; i++)
          TextSpan(
            text: text.substring(sorted[i], sorted[i + 1]),
            style: _style(sorted[i], style, linkColor, detectedUrls).merge(
              _overlayStyle(sorted[i], withComposing),
            ),
          ),
      ],
    );
  }

  TextStyle? _overlayStyle(int pos, bool withComposing) {
    TextStyle? overlay;
    if (activeSearchMatch != null &&
        activeSearchMatch!.start <= pos &&
        pos < activeSearchMatch!.end) {
      overlay = const TextStyle(
        backgroundColor: Color(0xD9f97316),
        color: Colors.white,
      );
    } else if (searchMatches.any((r) => r.start <= pos && pos < r.end)) {
      overlay = const TextStyle(backgroundColor: Color(0x73fbbf24));
    }
    if (withComposing &&
        value.isComposingRangeValid &&
        value.composing.start <= pos &&
        pos < value.composing.end) {
      overlay = (overlay ?? const TextStyle()).copyWith(
        decoration: TextDecoration.underline,
      );
    }
    for (final sp in misspelled) {
      if (sp.start <= pos && pos < sp.end) {
        return (overlay ?? const TextStyle()).copyWith(
          decoration: TextDecoration.underline,
          decorationStyle: TextDecorationStyle.wavy,
          decorationColor: const Color(0xffef4444),
        );
      }
    }
    return overlay;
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
    for (final m in marks.where((m) => m['a'] <= pos && pos < m['b'])) {
      final key = m['s'] as String;
      if (LinkUtils.isLinkStyle(key)) {
        isLink = true;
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
        'bold' => const TextStyle(fontWeight: FontWeight.w700),
        'italic' => const TextStyle(fontStyle: FontStyle.italic),
        'underline' => const TextStyle(decoration: TextDecoration.underline),
        'strike' => const TextStyle(decoration: TextDecoration.lineThrough),
        'title' => const TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
        'heading' => const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
        'subheading' => const TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
        'mono' => const TextStyle(fontFamily: 'Consolas'),
        _ => const TextStyle(),
      });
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

class _SearchHighlightTitleController extends TextEditingController {
  List<TextMatchRange> searchMatches = const [];
  TextMatchRange? activeSearchMatch;

  _SearchHighlightTitleController({super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (searchMatches.isEmpty && activeSearchMatch == null) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final cuts = <int>{0, text.length};
    for (final r in searchMatches) {
      cuts.add(r.start.clamp(0, text.length));
      cuts.add(r.end.clamp(0, text.length));
    }
    if (activeSearchMatch != null) {
      cuts.add(activeSearchMatch!.start.clamp(0, text.length));
      cuts.add(activeSearchMatch!.end.clamp(0, text.length));
    }
    final sorted = cuts.toList()..sort();
    return TextSpan(
      style: style,
      children: [
        for (int i = 0; i < sorted.length - 1; i++)
          TextSpan(
            text: text.substring(sorted[i], sorted[i + 1]),
            style: () {
              final pos = sorted[i];
              if (activeSearchMatch != null &&
                  activeSearchMatch!.start <= pos &&
                  pos < activeSearchMatch!.end) {
                return (style ?? const TextStyle()).copyWith(
                  backgroundColor: const Color(0xD9f97316),
                  color: Colors.white,
                );
              }
              if (searchMatches.any((r) => r.start <= pos && pos < r.end)) {
                return (style ?? const TextStyle()).copyWith(
                  backgroundColor: const Color(0x73fbbf24),
                );
              }
              return style;
            }(),
          ),
      ],
    );
  }
}

class NoteEditor extends StatefulWidget {
  final Note note;
  final Library lib;
  final VoidCallback changed;
  final VoidCallback? onPin;
  final VoidCallback? onMove;
  final VoidCallback? onProtect;
  final VoidCallback? onDuplicate;
  final VoidCallback? onOpenInNewWindow;
  final VoidCallback? onToggleFullscreen;
  final VoidCallback? onCustomizeToolbar;
  final void Function(String noteId, {String? sectionBlockId})? onNavigateToNote;
  final ValueChanged<bool>? onFormattingChanged;
  final String? highlightSectionBlockId;
  final bool isFullscreen;
  const NoteEditor({
    super.key,
    required this.note,
    required this.lib,
    required this.changed,
    this.onPin,
    this.onMove,
    this.onProtect,
    this.onDuplicate,
    this.onOpenInNewWindow,
    this.onToggleFullscreen,
    this.onCustomizeToolbar,
    this.onNavigateToNote,
    this.onFormattingChanged,
    this.highlightSectionBlockId,
    this.isFullscreen = false,
  });
  @override
  State<NoteEditor> createState() => NoteEditorState();
}

class NoteEditorState extends State<NoteEditor> {
  bool showFormatting = false;
  void setFormattingVisible(bool visible) {
    if (showFormatting != visible) {
      setState(() => showFormatting = visible);
      widget.onFormattingChanged?.call(visible);
    }
  }
  bool showCreatedDate = false;
  int _restoreVersion = 0;
  final List<String> _history = [];
  final List<String> _future = [];
  Timer? _spellTimer;
  List<String> _predictiveSuggestions = const [];
  List<MathLineResult> _mathSuggestions = const [];
  bool _applyingMath = false;
  String? _softBreakBlockId;

  final Map<String, String> _inlineDataPool = {};

  String document() {
    final lightBlocks = <Map<String, dynamic>>[];
    for (final b in note.blocks) {
      final raw = b['data'];
      if (raw is String && raw.length > 512) {
        final key = (b['id'] as String?) ?? uid();
        _inlineDataPool[key] = raw;
        final copy = Map<String, dynamic>.from(b);
        copy.remove('data');
        copy['__dataRef'] = key;
        lightBlocks.add(copy);
      } else {
        lightBlocks.add(b);
      }
    }
    return jsonEncode({
      'title': note.title,
      'tags': note.tags,
      'blocks': lightBlocks,
    });
  }

  void recordChange() {
    final snapshot = document();
    if (_history.isEmpty || _history.last != snapshot) {
      _history.add(snapshot);
      if (_history.length > 150) _history.removeAt(0);
      _future.clear();
    }
    widget.changed();
    if (_findOpen) {
      _recomputeFindMatches(jumpToActive: false, notify: false);
    }
    if (mounted) setState(() {});
  }

  void restoreSnapshot(String snapshot) {
    FocusManager.instance.primaryFocus?.unfocus();
    final saved = jsonDecode(snapshot);
    note.title = saved['title'];
    note.tags = saved['tags'];
    note.blocks = (saved['blocks'] as List).map((raw) {
      final map = Map<String, dynamic>.from(raw);
      final ref = map.remove('__dataRef');
      if (ref is String && _inlineDataPool.containsKey(ref)) {
        map['data'] = _inlineDataPool[ref];
      }
      return map;
    }).toList();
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

  void undo() {
    if (_history.length < 2) return;
    _future.add(_history.removeLast());
    restoreSnapshot(_history.last);
  }

  void redo() {
    if (_future.isEmpty) return;
    _history.add(_future.removeLast());
    restoreSnapshot(_history.last);
  }

  late _SearchHighlightTitleController title;
  late TextEditingController tags;
  final TextEditingController _tagInput = TextEditingController();
  late final FocusNode titleFocus;
  final GlobalKey _titleKey = GlobalKey();
  bool _findOpen = false;
  bool _findCaseSensitive = false;
  final TextEditingController _findCtrl = TextEditingController();
  late final FocusNode _findFocus;
  List<({String? blockId, int start, int end})> _findMatches = const [];
  int _findCurrent = 0;
  double _preferredCaretX = -1;
  List<String> _tagSuggestions = const [];
  List<String> _tagInputSuggestions = const [];
  List<LinkTarget> _linkSuggestions = const [];
  String? _hoveredHeadingId;
  final ScrollController _scrollController = ScrollController();
  double _lastBottomInset = 0;
  final Map<String, GlobalKey> _blockKeys = {};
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
    final hasInternalLink = note.blocks.any(
      (b) =>
          b['type'] == 'link' ||
          ((b['marks'] as List?)?.any(
                (m) => m is Map && LinkUtils.isLinkStyle('${m['s'] ?? ''}'),
              ) ??
              false),
    );
    if (hasInternalLink) {
      LinkUtils.syncNoteLinkTitles(note, lib.notes);
    }
    title = _SearchHighlightTitleController(text: note.title);
    tags = TextEditingController(text: note.tags);
    _findFocus = FocusNode(
      debugLabel: 'in-note-find',
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          closeFindBar();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          if (HardwareKeyboard.instance.isShiftPressed) {
            prevFindMatch();
          } else {
            nextFindMatch();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    );
    _history.add(document());
    if (lib.mathMode != 'off' &&
        note.blocks.any(
          (b) =>
              (b['type'] == 'text' || b['type'] == 'check') &&
              ((b['text'] as String?)?.contains('=') ?? false),
        )) {
      _refreshMathSuggestions(notify: false);
    }
    if (widget.highlightSectionBlockId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        focusSection(widget.highlightSectionBlockId!);
      });
    }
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

  /// Expands any collapsed ancestor section and focuses/scrolls to [blockId].
  void focusSection(String blockId) {
    final targetIdx = note.blocks.indexWhere((b) => b['id'] == blockId);
    if (targetIdx < 0) return;
    bool expanded = false;
    for (int i = targetIdx - 1; i >= 0; i--) {
      if (note.blocks[i]['collapsed'] == true) {
        note.blocks[i]['collapsed'] = false;
        expanded = true;
      }
    }
    if (expanded && mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final key = _blockKeys[blockId];
      if (key?.currentContext != null) {
        Scrollable.ensureVisible(
          key!.currentContext!,
          duration: const Duration(milliseconds: 220),
          alignment: 0.2,
        );
      }
      focus(blockId).requestFocus();
    });
  }

  MarkController controller(Map<String, dynamic> block) {
    final id = block['id'] as String;
    return controllers.putIfAbsent(id, () {
      final c = MarkController(block['text'] ?? '', block['marks'] ?? []);
      c.addListener(() {
        if (block['text'] != c.text ||
            jsonEncode(block['marks'] ?? []) != jsonEncode(c.marks)) {
          block['text'] = c.text;
          block['marks'] = c.marks;
          _updatePredictions(c);
          _scheduleSpellCheck(block, c);
          recordChange();
        } else if (activeId == id) {
          _updatePredictions(c);
          if ((showFormatting || LinkUtils.extractBlockLinks(block).isNotEmpty) &&
              mounted) {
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
      if (!mounted || c.text != text) return;
      final cursor = c.selection.isValid && c.selection.isCollapsed
          ? c.selection.baseOffset
          : -1;
      c.misspelled = [
        for (final i in issues)
          if (cursor < (i['start'] as num).toInt() ||
              cursor >
                  (i['start'] as num).toInt() + (i['length'] as num).toInt())
            (
              start: (i['start'] as num).toInt(),
              end: (i['start'] as num).toInt() + (i['length'] as num).toInt(),
            ),
      ];
      setState(() {});
    });
  }

  void _updatePredictions(MarkController c) {
    if (!c.selection.isValid || !c.selection.isCollapsed) {
      if (_predictiveSuggestions.isNotEmpty ||
          _tagSuggestions.isNotEmpty ||
          _linkSuggestions.isNotEmpty) {
        setState(() {
          _predictiveSuggestions = const [];
          _tagSuggestions = const [];
          _linkSuggestions = const [];
        });
      }
      return;
    }
    final offset = c.selection.baseOffset;
    if (offset < 1 || offset > c.text.length) {
      if (_predictiveSuggestions.isNotEmpty ||
          _tagSuggestions.isNotEmpty ||
          _linkSuggestions.isNotEmpty) {
        setState(() {
          _predictiveSuggestions = const [];
          _tagSuggestions = const [];
          _linkSuggestions = const [];
        });
      }
      return;
    }
    final prefix = c.text.substring(0, offset);
    // Internal note/section link autocomplete triggered by `>>`
    final linkMatch = RegExp(r'>>([^\n]{0,40})$').firstMatch(prefix);
    if (linkMatch != null) {
      final q = linkMatch.group(1)!;
      final targets = LinkUtils.searchTargets(
        lib.notes,
        q,
        excludeNoteId: note.id,
        limit: 8,
      );
      setState(() {
        _linkSuggestions = targets;
        _tagSuggestions = const [];
        _predictiveSuggestions = const [];
      });
      return;
    }
    if (_linkSuggestions.isNotEmpty) {
      setState(() => _linkSuggestions = const []);
    }
    // Inline `#tag` autocomplete right inside note body text
    final tagMatch = RegExp(
      r'(?:^|[^\p{L}\p{N}_-])#([\p{L}\p{N}_-]*)$',
      unicode: true,
    ).firstMatch(prefix);
    if (tagMatch != null) {
      final typedTag = tagMatch.group(1)!;
      final tagHits = TagUtils.suggestions(lib.tags(), typedTag, limit: 6);
      if (tagHits.join('|') != _tagSuggestions.join('|') ||
          _predictiveSuggestions.isNotEmpty) {
        setState(() {
          _tagSuggestions = tagHits;
          _predictiveSuggestions = const [];
        });
      }
      return;
    }
    if (_tagSuggestions.isNotEmpty) {
      setState(() => _tagSuggestions = const []);
    }
    if (offset < 3) {
      if (_predictiveSuggestions.isNotEmpty) {
        setState(() => _predictiveSuggestions = const []);
      }
      return;
    }
    final m = RegExp(r'([\p{L}]{3,})$', unicode: true).firstMatch(prefix);
    if (m == null) {
      if (_predictiveSuggestions.isNotEmpty) {
        setState(() => _predictiveSuggestions = const []);
      }
      return;
    }
    final typed = m.group(1)!.toLowerCase();
    final vocab = <String>{
      ...lib.customDictionary,
      for (final word in RegExp(
        r'[\p{L}]{4,}',
        unicode: true,
      ).allMatches(note.plain).map((x) => x.group(0)!))
        word,
    };
    final matches = vocab
        .where((w) => w.toLowerCase().startsWith(typed) && w.toLowerCase() != typed)
        .take(3)
        .toList();
    if (matches.join('|') != _predictiveSuggestions.join('|')) {
      setState(() => _predictiveSuggestions = matches);
    }
  }

  void _acceptInlineTag(String tag) {
    final c = active;
    if (c == null || !c.selection.isValid || !c.selection.isCollapsed) return;
    final offset = c.selection.baseOffset;
    final prefix = c.text.substring(0, offset);
    final hashIdx = prefix.lastIndexOf('#');
    if (hashIdx < 0) return;
    final nextText = c.text.replaceRange(hashIdx, offset, '$tag ');
    c.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: hashIdx + tag.length + 1),
    );
    setState(() => _tagSuggestions = const []);
    if (activeId != null) focuses[activeId]?.requestFocus();
  }

  /// Completes a `>>` trigger into a real internal note or section link with auto-title sync.
  void acceptLinkTarget(LinkTarget target) {
    _ensureActiveTextBlock();
    final c = active;
    final b = activeBlock;
    if (c == null || b == null || !c.selection.isValid) return;
    final offset = c.selection.baseOffset.clamp(0, c.text.length);
    final prefix = c.text.substring(0, offset);
    final triggerIdx = prefix.lastIndexOf('>>');
    if (triggerIdx < 0) return;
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
    final savedBlockId = b['id'] as String;
    final savedSelection = c.selection;

    ParsedLink? editLink = existingLink;
    if (editLink == null && c.selection.isValid) {
      final pos = c.selection.start;
      final links = LinkUtils.extractBlockLinks(b);
      editLink = links
          .where((l) => pos >= l.start && pos <= l.end)
          .firstOrNull;
    }

    final initialText = editLink != null
        ? editLink.displayText
        : (c.selection.isValid && !c.selection.isCollapsed)
        ? c.text.substring(c.selection.start, c.selection.end)
        : '';

    final result = await showLinkDialog(
      context: context,
      lib: lib,
      currentNoteId: note.id,
      initialText: initialText,
      initialUrl: editLink?.url,
      initialNoteId: editLink?.noteId,
      initialSectionId: editLink?.sectionBlockId,
      initialAutoTitle: editLink?.autoTitle ?? true,
      initialDisplayMode:
          editLink != null ? LinkDisplayMode.inline : LinkDisplayMode.compact,
      editing: editLink != null && !editLink.isAutoDetected,
    );
    if (result == null || !mounted) return;

    if (result.removed && editLink != null) {
      removeLinkMark(b, editLink);
      return;
    }

    if (result.displayMode != LinkDisplayMode.inline) {
      final modeStr = result.displayMode == LinkDisplayMode.compact
          ? 'compact'
          : 'card';
      if (result.isInternal && result.noteId != null) {
        addInternalLinkBlock(
          result.noteId!,
          sectionBlockId: result.sectionBlockId,
          customTitle: result.autoTitle ? null : result.displayText,
          displayMode: modeStr,
          atBlockId: savedBlockId,
          atSelection: savedSelection,
        );
      } else if (result.url != null) {
        await addLinkPreviewCard(
          result.url!,
          customTitle: result.displayText,
          displayMode: modeStr,
          atBlockId: savedBlockId,
          atSelection: savedSelection,
        );
      }
      return;
    }

    final markStyle = result.isInternal
        ? LinkUtils.encodeNoteLink(
            result.noteId!,
            sectionBlockId: result.sectionBlockId,
            autoTitle: result.autoTitle,
          )
        : LinkUtils.encodeExternal(result.url!);

    final start = editLink != null
        ? editLink.start
        : (c.selection.isValid ? c.selection.start : c.text.length);
    final end = editLink != null
        ? editLink.end
        : (c.selection.isValid ? c.selection.end : c.text.length);

    c.selection = TextSelection(
      baseOffset: start.clamp(0, c.text.length),
      extentOffset: end.clamp(0, c.text.length),
    );
    c.insertTextWithMode(
      result.displayText,
      insertedMarks: [
        {'a': 0, 'b': result.displayText.length, 's': markStyle},
      ],
    );
    b['text'] = c.text;
    b['marks'] = c.marks;
    recordChange();
    focus(b['id'] as String).requestFocus();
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

  /// Inserts a website link block in either `'compact'` or `'card'` display mode.
  Future<void> addLinkPreviewCard(
    String rawUrl, {
    String? customTitle,
    String displayMode = 'card',
    String? atBlockId,
    TextSelection? atSelection,
  }) async {
    final cleanUrl = LinkUtils.normalizeExternalUrl(rawUrl);
    if (cleanUrl.isEmpty) return;
    final card = <String, dynamic>{
      'id': uid(),
      'type': 'link',
      'display': displayMode == 'compact' ? 'compact' : 'card',
      'url': cleanUrl,
      'host': LinkUtils.hostOf(cleanUrl),
      'title': (customTitle != null &&
              customTitle.trim().isNotEmpty &&
              customTitle.trim() != cleanUrl)
          ? customTitle.trim()
          : LinkUtils.hostOf(cleanUrl),
      'description': '',
    };
    _insertLinkBlockAtCursor(
      card,
      atBlockId: atBlockId,
      atSelection: atSelection,
    );
    if (cleanUrl.startsWith('http://') || cleanUrl.startsWith('https://')) {
      final meta = await Native.fetchLinkPreview(cleanUrl);
      if (!mounted) return;
      final fetchedTitle = (meta['title'] as String?)?.trim() ?? '';
      final fetchedDesc = (meta['description'] as String?)?.trim() ?? '';
      final fetchedHost = (meta['host'] as String?)?.trim() ?? '';
      if (fetchedTitle.isNotEmpty &&
          (customTitle == null ||
              customTitle.trim().isEmpty ||
              customTitle.trim() == cleanUrl)) {
        card['title'] = fetchedTitle;
      }
      if (fetchedDesc.isNotEmpty) card['description'] = fetchedDesc;
      if (fetchedHost.isNotEmpty) card['host'] = fetchedHost;
      recordChange();
    }
  }

  /// Inserts an internal note/section link block in `'compact'` or `'card'` display mode.
  void addInternalLinkBlock(
    String noteId, {
    String? sectionBlockId,
    String? customTitle,
    String displayMode = 'compact',
    String? atBlockId,
    TextSelection? atSelection,
  }) {
    final target = lib.notes.where((n) => n.id == noteId).firstOrNull;
    final label = (customTitle != null && customTitle.trim().isNotEmpty)
        ? customTitle.trim()
        : (LinkUtils.resolveTargetLabel(
              lib.notes,
              noteId,
              sectionBlockId: sectionBlockId,
            ) ??
            target?.effectiveTitle ??
            lib.t('Note', 'Заметка'));
    final card = <String, dynamic>{
      'id': uid(),
      'type': 'link',
      'display': displayMode == 'compact' ? 'compact' : 'card',
      'noteId': noteId,
      if (sectionBlockId != null) 'sectionBlockId': sectionBlockId,
      'autoTitle': customTitle == null || customTitle.trim().isEmpty,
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

  /// Pastes an image (or optionally any file) directly from the Windows clipboard.
  Future<bool> pasteClipboardImage({bool imageOnly = true}) async {
    if (!Platform.isWindows) return false;
    final file = await Native.readClipboardAttachment(imageOnly: imageOnly);
    if (file == null || !mounted) return false;
    final insertIdx = activeId == null
        ? note.blocks.length
        : (note.blocks.indexWhere((b) => b['id'] == activeId) + 1)
            .clamp(0, note.blocks.length);
    setState(() {
      note.blocks.insert(insertIdx, {
        'id': uid(),
        'type': 'file',
        'name': file['name'],
        'data': file['data'],
      });
    });
    recordChange();
    return true;
  }

  Future<void> _smartPasteInBlock(Map<String, dynamic> b, MarkController c) async {
    if (Platform.isWindows) {
      final pastedImg = await pasteClipboardImage(imageOnly: true);
      if (pastedImg) return;
    }
    active = c;
    activeId = b['id'] as String;
    // If clipboard holds a standalone URL, insert it as a compact link pill (without showing raw URL text).
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = (clip?.text ?? '').trim();
    if (raw.isNotEmpty &&
        !raw.contains(RegExp(r'\s')) &&
        RegExp(r'^https?://[^\s]+$', caseSensitive: false).hasMatch(raw)) {
      await addLinkPreviewCard(raw, displayMode: 'compact');
      return;
    }
    await pasteWithMode('original');
  }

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

  void _acceptPrediction(String word) {
    final c = active;
    if (c == null || !c.selection.isValid || !c.selection.isCollapsed) return;
    final offset = c.selection.baseOffset;
    final prefix = c.text.substring(0, offset);
    final m = RegExp(r'([\p{L}]{3,})$', unicode: true).firstMatch(prefix);
    if (m == null) return;
    final nextText = c.text.replaceRange(m.start, offset, '$word ');
    c.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: m.start + word.length + 1),
    );
    setState(() => _predictiveSuggestions = const []);
    if (activeId != null) focuses[activeId]?.requestFocus();
  }

  FocusNode focus(String id) => focuses.putIfAbsent(
    id,
    () => FocusNode(
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final b = note.blocks.where((x) => x['id'] == id).firstOrNull;
        if (b == null) return KeyEventResult.ignored;
        final shift = HardwareKeyboard.instance.isShiftPressed;
        final ctrl = HardwareKeyboard.instance.isControlPressed;
        final alt = HardwareKeyboard.instance.isAltPressed;

        // Ctrl+V on Windows: paste image from clipboard if present, otherwise rich/plain text.
        if (Platform.isWindows &&
            (event.logicalKey == LogicalKeyboardKey.keyV ||
                event.physicalKey == PhysicalKeyboardKey.keyV) &&
            ctrl &&
            !shift &&
            !alt) {
          _smartPasteInBlock(b, controller(b));
          return KeyEventResult.handled;
        }

        // Quote block Enter handling:
        // - Ctrl+Enter inserts a newline inside the quote (press twice for a blank line inside quote)
        // - Double Enter (Enter on an empty line inside quote) exits quote mode into a normal paragraph below
        if (b['type'] == 'text' &&
            b['quote'] == true &&
            (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
            !alt) {
          if (ctrl && !shift) {
            if (handleQuoteEnter(b, controller(b), ctrl: true)) {
              return KeyEventResult.handled;
            }
          } else if (!ctrl && !shift) {
            if (handleQuoteEnter(b, controller(b), ctrl: false)) {
              return KeyEventResult.handled;
            }
          }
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
        if (focuses[id]!.hasFocus) {
          active = controllers[id];
          activeId = id;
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
    final hidden = SectionTree.compute(note.blocks).hiddenIds;
    return [
      for (final b in note.blocks)
        if ((b['type'] == 'text' || b['type'] == 'check') &&
            !hidden.contains(b['id']))
          b,
    ];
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
      fontSize: phone ? 30 : 28,
      fontWeight: FontWeight.w700,
      height: 1.2,
      letterSpacing: -.5,
    );
  }

  TextStyle _blockMeasureStyle(Map<String, dynamic> b) {
    final isListOrCheck = b['type'] == 'check' || b['list'] != null;
    final isQuote = b['quote'] == true;
    final lvl = SectionTree.levelOf(b);
    final double fontSize = switch (lvl) {
      0 => 26.0,
      1 => 22.0,
      2 => 19.0,
      _ => 17.0,
    };
    return TextStyle(
      fontSize: fontSize,
      fontWeight: lvl <= 2 ? FontWeight.w700 : FontWeight.normal,
      fontStyle: isQuote ? FontStyle.italic : null,
      height: isListOrCheck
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

  /// Handles Enter inside a quote block:
  /// - `ctrl: true`: always inserts `\n` inside the quote (two presses create a blank line inside the quote).
  /// - `ctrl: false`: on a second Enter (empty trailing line) or empty quote, exits quote mode into a plain paragraph below.
  bool handleQuoteEnter(
    Map<String, dynamic> b,
    MarkController c, {
    required bool ctrl,
  }) {
    if (b['type'] != 'text' || b['quote'] != true) return false;
    final text = c.text;
    final sel = c.selection;
    final a = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final e = sel.isValid ? sel.end.clamp(a, text.length) : text.length;

    if (ctrl) {
      final next = text.replaceRange(a, e, '\n');
      c.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: a + 1),
      );
      b['text'] = c.text;
      b['marks'] = c.marks;
      recordChange();
      return true;
    }

    if (a != e) return false;
    if (text.isEmpty) {
      setState(() => b.remove('quote'));
      recordChange();
      return true;
    }

    final onEmptyLineAfterBreak =
        a > 0 && text[a - 1] == '\n' && (a == text.length || text[a] == '\n');
    if (!onEmptyLineAfterBreak) return false;

    final idx = note.blocks.indexOf(b);
    if (idx < 0) return false;

    final beforeText = text.substring(0, a - 1);
    final afterText = a < text.length ? text.substring(a + 1) : '';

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
      if (afterText.isNotEmpty && mb > a + 1) {
        final na = (ma - (a + 1)).clamp(0, afterText.length);
        final nb = (mb - (a + 1)).clamp(0, afterText.length);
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

    final nextBlock = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': afterText,
      'marks': afterMarks,
    };
    setState(() {
      note.blocks.insert(idx + 1, nextBlock);
    });
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final nc = controller(nextBlock);
        nc.selection = const TextSelection.collapsed(offset: 0);
        active = nc;
        activeId = nextBlock['id'] as String;
        focus(nextBlock['id'] as String).requestFocus();
      }
    });
    return true;
  }

  /// Handles quote exit from software keyboards (Android IME) via `onChanged`:
  /// - Single Enter in an empty quote (`"\n"`) unwraps it to a normal paragraph.
  /// - Double Enter (`"\n\n"` right before caret) cleanly exits the quote and
  ///   creates a normal paragraph below, preserving marks before and after.
  bool handleQuoteEnterFromInput(Map<String, dynamic> b, MarkController c) {
    if (b['type'] != 'text' || b['quote'] != true) return false;
    final text = c.text;
    if (text == '\n') {
      setState(() {
        b.remove('quote');
        b['text'] = '';
        b['marks'] = <dynamic>[];
      });
      c.marks = <Map<String, dynamic>>[];
      c.value = const TextEditingValue(
        text: '',
        selection: TextSelection.collapsed(offset: 0),
      );
      AppMotion.hapticSelection();
      recordChange();
      return true;
    }
    final sel = c.selection;
    final caret = sel.isValid && sel.isCollapsed
        ? sel.baseOffset.clamp(0, text.length)
        : text.length;
    if (caret < 2 || text.substring(caret - 2, caret) != '\n\n') {
      return false;
    }
    final idx = note.blocks.indexOf(b);
    if (idx < 0) return false;

    final beforeEnd = caret - 2;
    final beforeText = text.substring(0, beforeEnd);
    final afterText = caret < text.length ? text.substring(caret) : '';
    final beforeMarks = _sliceMarks(c.marks, 0, beforeEnd);
    final afterMarks = afterText.isNotEmpty
        ? _sliceMarks(c.marks, caret, text.length)
        : <Map<String, dynamic>>[];

    b['text'] = beforeText;
    b['marks'] = beforeMarks;
    c.marks = beforeMarks;
    c.value = TextEditingValue(
      text: beforeText,
      selection: TextSelection.collapsed(offset: beforeText.length),
    );

    final nextBlock = <String, dynamic>{
      'id': uid(),
      'type': 'text',
      'text': afterText,
      'marks': afterMarks,
    };
    setState(() {
      note.blocks.insert(idx + 1, nextBlock);
    });
    AppMotion.hapticSelection();
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final nc = controller(nextBlock);
      nc.selection = const TextSelection.collapsed(offset: 0);
      active = nc;
      activeId = nextBlock['id'] as String;
      focus(nextBlock['id'] as String).requestFocus();
    });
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

  Future<void> copyRichSelection() async {
    _ensureActiveTextBlock();
    final c = active;
    if (c == null) return;
    final extracted = c.extractSelection();
    if (extracted.text.isEmpty) return;
    RichClipboard.store(extracted.text, extracted.marks);
    final html = RichClipboard.toHtml(extracted.text, extracted.marks);
    await Native.writeClipboardRich(extracted.text, html: html);
    if (mounted) {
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

  Future<void> pasteWithMode(String mode) async {
    _ensureActiveTextBlock();
    final savedId = activeId;
    final c = active;
    if (c == null) return;
    final clip = await Native.readClipboardRich();
    if (clip.text.isEmpty && (clip.html == null || clip.html!.isEmpty)) return;
    if (mode == 'plain') {
      c.insertTextWithMode(clip.text);
    } else if (mode == 'match') {
      c.insertTextWithMode(clip.text, matchCurrentStyle: true);
    } else {
      // 'original'
      final internalMarks = RichClipboard.matchStored(clip.text);
      if (internalMarks != null) {
        c.insertTextWithMode(clip.text, insertedMarks: internalMarks);
      } else if (clip.html != null && clip.html!.isNotEmpty) {
        final parsed = RichClipboard.parseHtml(clip.html!);
        c.insertTextWithMode(
          parsed.text.isNotEmpty ? parsed.text : clip.text,
          insertedMarks: parsed.marks,
        );
      } else {
        c.insertTextWithMode(clip.text);
      }
    }
    final b = activeBlock;
    if (b != null) {
      b['text'] = c.text;
      b['marks'] = c.marks;
      recordChange();
    }
    if (savedId != null) focuses[savedId]?.requestFocus();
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
          'Windows Voice Typing (Win+H) could not be activated.',
          'Не удалось запустить системную диктовку Windows (Win+H).',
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

  Future<void> attach() async {
    try {
      final files = await Native.pickMultiple();
      if (files.isEmpty) return;
      await attachFiles(files);
    } catch (e) {
      error(e);
    }
  }

  Future<void> attachFiles(List<Map<String, dynamic>> files) async {
    if (files.isEmpty) return;
    int added = 0;
    for (final file in files) {
      final name = (file['name'] as String?) ?? 'file';
      final data = (file['data'] as String?) ?? '';
      if (data.isEmpty) continue;
      if (data.length > 35 * 1024 * 1024) {
        throw StateError(
          lib.t(
            'Choose a file smaller than 25 MB.',
            'Выберите файл меньше 25 МБ.',
          ),
        );
      }
      if (name.toLowerCase().endsWith('.folio')) {
        await lib.merge(
          Map<String, dynamic>.from(
            jsonDecode(utf8.decode(base64Decode(data))),
          ),
        );
        continue;
      }
      note.blocks.add({
        'id': uid(),
        'type': 'file',
        'name': name,
        'data': data,
      });
      added++;
    }
    if (added > 0 && mounted) {
      setState(() {});
      recordChange();
    }
  }

  Future<void> _renameAttachment(Map<String, dynamic> b) async {
    final current = (b['name'] as String?) ?? 'file';
    final ctrl = TextEditingController(text: current);
    final nextName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(lib.t('Rename attachment', 'Переименовать вложение')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: lib.t('File name', 'Имя файла'),
          ),
          onSubmitted: (v) {
            if (v.trim().isNotEmpty) Navigator.pop(ctx, v.trim());
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(lib.t('Cancel', 'Отмена')),
          ),
          FilledButton(
            onPressed: () {
              final v = ctrl.text.trim();
              if (v.isNotEmpty) Navigator.pop(ctx, v);
            },
            child: Text(lib.t('Save', 'Сохранить')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (nextName == null || nextName == current || !mounted) return;
    setState(() => b['name'] = nextName);
    recordChange();
  }

  Future<void> _saveAttachmentToDownloads(String name, String rawData) async {
    try {
      final savedPath = await Native.saveToDownloads(name, rawData);
      if (savedPath != null && mounted) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        final ctrl = messenger.showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
            content: Text(
              lib.t('Saved to Downloads', 'Сохранено в Загрузки'),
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
  }

  bool get isFindOpen => _findOpen;

  void openFindBar({String? initialQuery}) {
    if (!mounted) return;
    setState(() {
      _findOpen = true;
      if (initialQuery != null && initialQuery.isNotEmpty) {
        _findCtrl.text = initialQuery;
        _findCtrl.selection = TextSelection(
          baseOffset: 0,
          extentOffset: initialQuery.length,
        );
      } else if (_findCtrl.text.isNotEmpty) {
        _findCtrl.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _findCtrl.text.length,
        );
      }
    });
    _recomputeFindMatches(jumpToActive: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _findOpen) _findFocus.requestFocus();
    });
  }

  void closeFindBar() {
    if (!_findOpen) return;
    _findOpen = false;
    _findMatches = const [];
    _findCurrent = 0;
    title.searchMatches = const [];
    title.activeSearchMatch = null;
    for (final c in controllers.values) {
      c.searchMatches = const [];
      c.activeSearchMatch = null;
    }
    if (mounted) setState(() {});
  }

  void nextFindMatch() {
    if (_findMatches.isEmpty) return;
    _findCurrent = (_findCurrent + 1) % _findMatches.length;
    _applyFindHighlightToControllers();
    if (mounted) setState(() {});
    _jumpToActiveFindMatch();
  }

  void prevFindMatch() {
    if (_findMatches.isEmpty) return;
    _findCurrent = (_findCurrent - 1 + _findMatches.length) % _findMatches.length;
    _applyFindHighlightToControllers();
    if (mounted) setState(() {});
    _jumpToActiveFindMatch();
  }

  void _recomputeFindMatches({bool jumpToActive = false, bool notify = true}) {
    final q = _findCtrl.text;
    final matches = <({String? blockId, int start, int end})>[];
    if (q.isNotEmpty) {
      for (final r in SearchHighlightHelper.findRanges(
        title.text,
        [q],
        caseSensitive: _findCaseSensitive,
      )) {
        matches.add((blockId: null, start: r.start, end: r.end));
      }
      for (final b in note.blocks) {
        final id = b['id'] as String?;
        if (id == null) continue;
        final type = b['type'] as String? ?? 'text';
        if (type == 'text' || type == 'check') {
          final txt = controllers[id]?.text ?? (b['text'] as String? ?? '');
          for (final r in SearchHighlightHelper.findRanges(
            txt,
            [q],
            caseSensitive: _findCaseSensitive,
          )) {
            matches.add((blockId: id, start: r.start, end: r.end));
          }
        } else if (type == 'table') {
          final cells = (b['cells'] as List? ?? const []);
          for (final row in cells) {
            if (row is! List) continue;
            for (final cell in row) {
              final s = '$cell';
              for (final r in SearchHighlightHelper.findRanges(
                s,
                [q],
                caseSensitive: _findCaseSensitive,
              )) {
                matches.add((blockId: id, start: r.start, end: r.end));
              }
            }
          }
        }
      }
    }
    _findMatches = matches;
    _findCurrent = matches.isEmpty
        ? 0
        : _findCurrent.clamp(0, matches.length - 1);
    _applyFindHighlightToControllers();
    if (notify && mounted) setState(() {});
    if (jumpToActive && matches.isNotEmpty) {
      _jumpToActiveFindMatch();
    }
  }

  void _applyFindHighlightToControllers() {
    final activeMatch =
        _findMatches.isNotEmpty && _findCurrent < _findMatches.length
        ? _findMatches[_findCurrent]
        : null;

    final titleRanges = <TextMatchRange>[];
    final byBlock = <String, List<TextMatchRange>>{};
    for (final m in _findMatches) {
      final range = TextMatchRange(m.start, m.end);
      if (m.blockId == null) {
        titleRanges.add(range);
      } else {
        byBlock.putIfAbsent(m.blockId!, () => []).add(range);
      }
    }
    title.searchMatches = titleRanges;
    title.activeSearchMatch = activeMatch != null && activeMatch.blockId == null
        ? TextMatchRange(activeMatch.start, activeMatch.end)
        : null;

    for (final c in controllers.values) {
      c.searchMatches = const [];
      c.activeSearchMatch = null;
    }
    for (final b in note.blocks) {
      final id = b['id'] as String?;
      if (id == null) continue;
      final type = b['type'] as String? ?? 'text';
      if (type != 'text' && type != 'check') continue;
      final ranges = byBlock[id];
      if (ranges != null && ranges.isNotEmpty) {
        final c = controller(b);
        c.searchMatches = ranges;
        c.activeSearchMatch = activeMatch != null && activeMatch.blockId == id
            ? TextMatchRange(activeMatch.start, activeMatch.end)
            : null;
      }
    }
  }

  void _jumpToActiveFindMatch() {
    if (_findMatches.isEmpty || _findCurrent >= _findMatches.length) return;
    final match = _findMatches[_findCurrent];
    if (match.blockId == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ctx = _titleKey.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: AppMotion.duration(
              context,
              const Duration(milliseconds: 180),
            ),
            alignment: 0.15,
          );
        }
      });
      return;
    }
    final targetIdx = note.blocks.indexWhere((b) => b['id'] == match.blockId);
    if (targetIdx >= 0) {
      bool expanded = false;
      for (int i = targetIdx - 1; i >= 0; i--) {
        if (note.blocks[i]['collapsed'] == true) {
          note.blocks[i]['collapsed'] = false;
          expanded = true;
        }
      }
      if (expanded && mounted) setState(() {});
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _blockKeys[match.blockId]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: AppMotion.duration(
            context,
            const Duration(milliseconds: 180),
          ),
          alignment: 0.28,
        );
      }
    });
  }

  Widget _buildInNoteFindBar(ColorScheme cs) {
    final counter = _findCtrl.text.isEmpty
        ? ''
        : (_findMatches.isEmpty
              ? '0 / 0'
              : '${_findCurrent + 1} / ${_findMatches.length}');
    return AnimatedSize(
      duration: AppMotion.duration(
        context,
        const Duration(milliseconds: 180),
      ),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: !_findOpen
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Container(
                key: const ValueKey('in-note-find-bar'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: AppRadii.brLg,
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.55),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      AppIcons.search,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('in-note-find-input'),
                        controller: _findCtrl,
                        focusNode: _findFocus,
                        onChanged: (_) =>
                            _recomputeFindMatches(jumpToActive: true),
                        style: const TextStyle(fontSize: 14.5),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: lib.t(
                            'Find in note…',
                            'Найти в заметке…',
                          ),
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 6,
                          ),
                        ),
                      ),
                    ),
                    if (counter.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          counter,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _findMatches.isEmpty
                                ? cs.error
                                : cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    Tooltip(
                      message: lib.t('Match case', 'Учитывать регистр'),
                      child: InkWell(
                        borderRadius: AppRadii.brSm,
                        onTap: () {
                          setState(
                            () => _findCaseSensitive = !_findCaseSensitive,
                          );
                          _recomputeFindMatches(jumpToActive: true);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _findCaseSensitive
                                ? cs.primary.withValues(alpha: 0.16)
                                : Colors.transparent,
                            borderRadius: AppRadii.brSm,
                          ),
                          child: Text(
                            'Aa',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: _findCaseSensitive
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      tooltip: lib.t(
                        'Previous match (Shift+Enter)',
                        'Предыдущее (Shift+Enter)',
                      ),
                      onPressed: _findMatches.isEmpty ? null : prevFindMatch,
                      icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 20),
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                    ),
                    IconButton(
                      tooltip: lib.t(
                        'Next match (Enter)',
                        'Следующее (Enter)',
                      ),
                      onPressed: _findMatches.isEmpty ? null : nextFindMatch,
                      icon: const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 20,
                      ),
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                    ),
                    IconButton(
                      tooltip: lib.t('Close (Esc)', 'Закрыть (Esc)'),
                      onPressed: closeFindBar,
                      icon: const Icon(AppIcons.close, size: 18),
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Future<void> _showImageOcrDialog(Map<String, dynamic> b) async {
    String text = lib.cachedOcrText(b) ?? '';
    bool loading = text.isEmpty;
    bool initialized = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          Future<void> runOcr({required bool force}) async {
            setDlgState(() => loading = true);
            try {
              final res = await lib.recognizeAttachmentText(
                note,
                b,
                force: force,
              );
              if (ctx.mounted) {
                setDlgState(() {
                  text = res.trim();
                  loading = false;
                });
              }
            } catch (_) {
              if (ctx.mounted) {
                setDlgState(() => loading = false);
              }
            }
          }

          if (!initialized) {
            initialized = true;
            if (loading) {
              unawaited(runOcr(force: false));
            }
          }

          final cs = Theme.of(ctx).colorScheme;
          return AlertDialog(
            title: Text(lib.t('Recognized Text (OCR)', 'Распознанный текст (OCR)')),
            content: SizedBox(
              width: 440,
              child: loading
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          ),
                          const SizedBox(width: 12),
                          Text(lib.t('Recognizing text…', 'Распознаю текст…')),
                        ],
                      ),
                    )
                  : text.isEmpty
                  ? Text(
                      lib.t(
                        'No readable text was detected on this image.',
                        'На этом изображении текст не обнаружен.',
                      ),
                      style: TextStyle(color: cs.onSurfaceVariant),
                    )
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 320),
                      child: SingleChildScrollView(
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerLow,
                            borderRadius: AppRadii.brMd,
                          ),
                          child: SelectableText(
                            text,
                            style: const TextStyle(fontSize: 14.5, height: 1.45),
                          ),
                        ),
                      ),
                    ),
            ),
            actions: [
              TextButton(
                onPressed: loading ? null : () => runOcr(force: true),
                child: Text(lib.t('Re-run', 'Повторить')),
              ),
              if (text.isNotEmpty) ...[
                TextButton(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: text));
                    Navigator.pop(ctx);
                  },
                  child: Text(lib.t('Copy', 'Копировать')),
                ),
                FilledButton(
                  onPressed: () {
                    final idx = note.blocks.indexOf(b);
                    final inserted = <String, dynamic>{
                      'id': uid(),
                      'type': 'text',
                      'text': text,
                      'marks': <dynamic>[],
                    };
                    setState(() {
                      if (idx >= 0) {
                        note.blocks.insert(idx + 1, inserted);
                      } else {
                        note.blocks.add(inserted);
                      }
                    });
                    recordChange();
                    Navigator.pop(ctx);
                  },
                  child: Text(lib.t('Insert into note', 'Вставить в заметку')),
                ),
              ] else
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(lib.t('Close', 'Закрыть')),
                ),
            ],
          );
        },
      ),
    );
  }

  void _syncControllersToBlocks() {
    for (final b in note.blocks) {
      final id = b['id'] as String?;
      if (id == null) continue;
      final c = controllers[id];
      if (c != null) b['text'] = c.text;
    }
  }

  void _refreshMathSuggestions({bool notify = true}) {
    if (lib.mathMode == 'off') {
      if (_mathSuggestions.isNotEmpty) {
        _mathSuggestions = const [];
        if (notify && mounted) setState(() {});
      }
      return;
    }
    _syncControllersToBlocks();
    final eval = MathEngine.evaluateNote(note);
    final pending = <MathLineResult>[];
    for (final line in eval.lines) {
      if (!line.isValid) continue;
      if (line.hasTrailingEquals) {
        pending.add(line);
      } else if (line.hasExistingResult &&
          line.existingResultStart != null &&
          line.existingResultEnd != null) {
        final b = note.blocks
            .where((x) => x['id'] == line.blockId)
            .firstOrNull;
        final txt = (b?['text'] as String?) ?? '';
        final s = line.existingResultStart!.clamp(0, txt.length);
        final e = line.existingResultEnd!.clamp(s, txt.length);
        if (txt.substring(s, e).trim() != line.formattedValue) {
          pending.add(line);
        }
      }
    }
    _mathSuggestions = pending;
    if (notify && mounted) setState(() {});
  }

  void _applyMathSuggestion(MathLineResult m) {
    final b = note.blocks.where((x) => x['id'] == m.blockId).firstOrNull;
    if (b == null || m.existingResultStart == null || m.existingResultEnd == null) {
      return;
    }
    final c = controller(b);
    final txt = c.text;
    final start = m.existingResultStart!.clamp(0, txt.length);
    final end = m.existingResultEnd!.clamp(start, txt.length);
    final insertion = ' ${m.formattedValue}';
    final nextText = txt.replaceRange(start, end, insertion);
    final nextCaret = start + insertion.length;
    _applyingMath = true;
    try {
      b['text'] = nextText;
      c.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: nextCaret),
      );
      b['marks'] = c.marks;
    } finally {
      _applyingMath = false;
    }
    recordChange();
    _refreshMathSuggestions();
    if (lib.mathMode == 'auto') {
      _recalculateDependentMathBlocks(excludeBlockId: null);
    }
  }

  void _recalculateDependentMathBlocks({String? excludeBlockId}) {
    if (_applyingMath || lib.mathMode != 'auto') return;
    _syncControllersToBlocks();
    final eval = MathEngine.evaluateNote(note);
    bool anyUpdated = false;
    _applyingMath = true;
    try {
      for (final entry in eval.byBlockId.entries) {
        final blockId = entry.key;
        final b = note.blocks.where((x) => x['id'] == blockId).firstOrNull;
        if (b == null) continue;
        final c = controllers[blockId];
        var txt = c?.text ?? (b['text'] as String? ?? '');
        final activeSel = (blockId == excludeBlockId && c != null)
            ? c.selection
            : null;

        final updates = entry.value
            .where(
              (m) =>
                  m.isValid &&
                  m.hasExistingResult &&
                  m.existingResultStart != null &&
                  m.existingResultEnd != null,
            )
            .toList()
          ..sort((a, b2) => b2.existingResultStart!.compareTo(a.existingResultStart!));

        bool blockChanged = false;
        for (final m in updates) {
          final s = m.existingResultStart!.clamp(0, txt.length);
          final e = m.existingResultEnd!.clamp(s, txt.length);
          // Do not overwrite while the user's caret is actively editing this RHS result.
          if (activeSel != null &&
              activeSel.isValid &&
              activeSel.baseOffset >= s &&
              activeSel.baseOffset <= e) {
            continue;
          }
          if (txt.substring(s, e).trim() == m.formattedValue) continue;
          txt = txt.replaceRange(s, e, ' ${m.formattedValue}');
          blockChanged = true;
        }
        if (blockChanged) {
          b['text'] = txt;
          if (c != null) {
            final prevSel = c.selection;
            final clampedOffset = prevSel.isValid
                ? prevSel.extentOffset.clamp(0, txt.length)
                : txt.length;
            c.value = TextEditingValue(
              text: txt,
              selection: TextSelection.collapsed(offset: clampedOffset),
            );
            b['marks'] = c.marks;
          }
          anyUpdated = true;
        }
      }
    } finally {
      _applyingMath = false;
    }
    if (anyUpdated) {
      recordChange();
    }
  }

  void _handleMathAfterTextChange(
    Map<String, dynamic> b,
    MarkController c, {
    required bool grew,
  }) {
    if (_applyingMath) return;
    if (lib.mathMode == 'off') {
      if (_mathSuggestions.isNotEmpty) {
        setState(() => _mathSuggestions = const []);
      }
      return;
    }
    _syncControllersToBlocks();
    final blockId = b['id'] as String? ?? '';
    final mode = MathNotesMode.parse(lib.mathMode);

    if (mode == MathNotesMode.auto && grew) {
      final caret = c.selection.isValid ? c.selection.extentOffset : c.text.length;
      final eval = MathEngine.evaluateNote(note);
      final blockLines = eval.byBlockId[blockId] ?? const [];
      for (final m in blockLines) {
        if (!m.isValid ||
            !m.hasTrailingEquals ||
            m.existingResultStart == null ||
            m.existingResultEnd == null) {
          continue;
        }
        // Trigger auto-insert when caret is right at the end of a `expr =` line.
        if (caret >= m.existingResultStart! && caret <= m.lineEndOffset) {
          final start = m.existingResultStart!.clamp(0, c.text.length);
          final end = m.existingResultEnd!.clamp(start, c.text.length);
          final insertion = ' ${m.formattedValue}';
          final nextText = c.text.replaceRange(start, end, insertion);
          _applyingMath = true;
          try {
            b['text'] = nextText;
            c.value = TextEditingValue(
              text: nextText,
              selection: TextSelection.collapsed(offset: start + insertion.length),
            );
            b['marks'] = c.marks;
          } finally {
            _applyingMath = false;
          }
          recordChange();
          break;
        }
      }
    }

    if (mode == MathNotesMode.auto) {
      _recalculateDependentMathBlocks(excludeBlockId: blockId);
    }
    _refreshMathSuggestions();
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

  Widget tool(IconData icon, String name, VoidCallback action) => IconButton(
    tooltip: name,
    onPressed: action,
    icon: Icon(icon, size: 20),
    style: IconButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.primary,
    ),
  );

  Widget formatPanel() {
    final cs = Theme.of(context).colorScheme;
    final b = activeBlock;
    final currentAlign = (b?['align'] as String?) ?? 'left';
    final isRtl = b?['dir'] == 'rtl';
    final isQuote = b?['quote'] == true;

    final activeSet = active?.activeStyles() ?? const <String>{};

    bool selected(String style) {
      if (style == 'body') {
        return !activeSet.contains('title') &&
            !activeSet.contains('heading') &&
            !activeSet.contains('subheading');
      }
      return activeSet.contains(style);
    }

    return FocusScope(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: Container(
        key: const ValueKey('format-panel'),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: .4)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    lib.t('Formatting', 'Форматирование'),
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: _shortcutTip(
                    lib.t('Clear formatting', 'Сбросить форматирование'),
                    'fmtClear',
                  ),
                  onPressed: clearActiveFormatting,
                  icon: const Icon(AppIcons.clearFormat, size: 19),
                ),
                IconButton(
                  tooltip: lib.t('Close formatting', 'Закрыть форматирование'),
                  onPressed: () {
                    AppMotion.hapticSelection();
                    setFormattingVisible(false);
                  },
                  icon: const Icon(AppIcons.close),
                  style: IconButton.styleFrom(
                    backgroundColor: cs.surfaceContainer,
                    shape: const CircleBorder(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // Row 1: Paragraph styles + Block quote + Divider
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: AppMotion.scrollPhysics(context, alwaysScrollable: false),
              child: Row(
                children: [
                  for (final option in [
                    ('heading', lib.t('Heading', 'Заголовок'), 20.0),
                    ('subheading', lib.t('Subheading', 'Подзаголовок'), 17.5),
                    ('body', lib.t('Body', 'Основной'), 15.5),
                    ('mono', lib.t('Monospaced', 'Моноширинный'), 15.0),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: AnimatedPressScale(
                        haptic: true,
                        onTap: () => format(option.$1),
                        child: AnimatedContainer(
                          duration: AppMotion.duration(context, AppMotion.fast),
                          curve: AppMotion.iosCurve,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: selected(option.$1)
                                ? cs.primary
                                : Colors.transparent,
                            borderRadius: AppRadii.brPill,
                          ),
                          child: AnimatedDefaultTextStyle(
                            duration: AppMotion.duration(
                              context,
                              AppMotion.fast,
                            ),
                            style: TextStyle(
                              fontSize: option.$3,
                              fontFamily: option.$1 == 'mono'
                                  ? 'Consolas'
                                  : null,
                              fontWeight: option.$1 == 'body'
                                  ? FontWeight.normal
                                  : FontWeight.w700,
                              color: selected(option.$1)
                                  ? cs.onPrimary
                                  : cs.onSurface,
                            ),
                            child: Text(option.$2),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            // Row 2: Inline styles + Quote/Divider + 5 Highlight colors
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final pair in [
                  (
                    AppIcons.bold,
                    'bold',
                    _shortcutTip(lib.t('Bold', 'Жирный'), 'fmtBold'),
                  ),
                  (
                    AppIcons.italic,
                    'italic',
                    _shortcutTip(lib.t('Italic', 'Курсив'), 'fmtItalic'),
                  ),
                  (
                    AppIcons.underline,
                    'underline',
                    _shortcutTip(
                      lib.t('Underline', 'Подчёркивание'),
                      'fmtUnderline',
                    ),
                  ),
                  (
                    AppIcons.strike,
                    'strike',
                    _shortcutTip(
                      lib.t('Strikethrough', 'Зачёркнутый'),
                      'fmtStrike',
                    ),
                  ),
                ])
                  IconButton(
                    tooltip: pair.$3,
                    onPressed: () => format(pair.$2),
                    icon: Icon(pair.$1),
                    style: IconButton.styleFrom(
                      backgroundColor: selected(pair.$2)
                          ? cs.primary
                          : cs.surfaceContainer,
                      foregroundColor: selected(pair.$2)
                          ? cs.onPrimary
                          : cs.onSurface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      minimumSize: const Size(42, 36),
                    ),
                  ),
                IconButton(
                  key: const ValueKey('btn-quote'),
                  tooltip: _shortcutTip(
                    lib.t('Block quote', 'Цитата'),
                    'fmtQuote',
                  ),
                  onPressed: toggleQuote,
                  icon: const Icon(AppIcons.quote, size: 20),
                  style: IconButton.styleFrom(
                    backgroundColor: isQuote ? cs.primary : cs.surfaceContainer,
                    foregroundColor: isQuote ? cs.onPrimary : cs.onSurface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    minimumSize: const Size(42, 36),
                  ),
                ),
                IconButton(
                  key: const ValueKey('btn-divider'),
                  tooltip: _shortcutTip(
                    lib.t('Divider line', 'Разделительная линия'),
                    'fmtDivider',
                  ),
                  onPressed: () => add('divider'),
                  icon: const Icon(AppIcons.divider, size: 20),
                  style: IconButton.styleFrom(
                    backgroundColor: cs.surfaceContainer,
                    foregroundColor: cs.onSurface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    minimumSize: const Size(42, 36),
                  ),
                ),
                const SizedBox(width: 4),
                for (final hl in RichTextCatalog.highlights)
                  Tooltip(
                    message: lib.t(
                      'Highlight: ${hl.en}',
                      'Выделение: ${hl.ru}',
                    ),
                    child: AnimatedPressScale(
                      haptic: true,
                      onTap: () => format(hl.markKey),
                      child: AnimatedContainer(
                        key: ValueKey('btn-${hl.markKey}'),
                        duration: AppMotion.duration(context, AppMotion.fast),
                        curve: AppMotion.iosCurve,
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: hl.swatch,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selected(hl.markKey)
                                ? cs.onSurface
                                : Colors.transparent,
                            width: 2.2,
                          ),
                        ),
                        child: AnimatedScale(
                          scale: selected(hl.markKey) ? 1.0 : 0.0,
                          duration: AppMotion.duration(context, AppMotion.fast),
                          curve: AppMotion.iosCurve,
                          child: const Icon(
                            Icons.check_rounded,
                            size: 15,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            // Row 3: Font family, font size, text color, alignment, direction, lists, editing tools
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: AppMotion.scrollPhysics(context, alwaysScrollable: false),
              child: Row(
                children: [
                  PopupMenuButton<String>(
                    tooltip: lib.t('Font family', 'Семейство шрифта'),
                    onSelected: (v) => format('font:$v'),
                    itemBuilder: (_) => [
                      for (final fam in RichTextCatalog.fontFamilies)
                        CheckedPopupMenuItem(
                          value: fam,
                          checked: fam == 'default'
                              ? !activeSet.any((s) => s.startsWith('font:'))
                              : activeSet.contains('font:$fam'),
                          child: Text(
                            fam == 'default'
                                ? lib.t('Default font', 'По умолчанию')
                                : fam,
                            style: TextStyle(
                              fontFamily: fam == 'default' ? null : fam,
                            ),
                          ),
                        ),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.font_download_outlined, size: 16),
                          const SizedBox(width: 4),
                          Text(
                            lib.t('Font', 'Шрифт'),
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  PopupMenuButton<String>(
                    tooltip: lib.t('Font size', 'Размер шрифта'),
                    onSelected: (v) => format('size:$v'),
                    itemBuilder: (_) => [
                      CheckedPopupMenuItem(
                        value: 'default',
                        checked: !activeSet.any((s) => s.startsWith('size:')),
                        child: Text(lib.t('Default size', 'По умолчанию')),
                      ),
                      for (final sz in RichTextCatalog.fontSizes)
                        CheckedPopupMenuItem(
                          value: '$sz',
                          checked: activeSet.contains('size:$sz'),
                          child: Text('${sz}pt'),
                        ),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.format_size, size: 16),
                          const SizedBox(width: 4),
                          Text(
                            lib.t('Size', 'Размер'),
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  PopupMenuButton<String>(
                    tooltip: lib.t('Text color', 'Цвет текста'),
                    onSelected: format,
                    itemBuilder: (_) => [
                      for (final c in RichTextCatalog.textColors)
                        CheckedPopupMenuItem(
                          value: c.markKey,
                          checked: c.markKey == 'color:default'
                              ? !activeSet.any((s) => s.startsWith('color:'))
                              : activeSet.contains(c.markKey),
                          child: Row(
                            children: [
                              Container(
                                width: 14,
                                height: 14,
                                decoration: BoxDecoration(
                                  color: c.color ?? cs.onSurface,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(lib.t(c.en, c.ru)),
                            ],
                          ),
                        ),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.format_color_text, size: 16),
                          const SizedBox(width: 4),
                          Text(
                            lib.t('Color', 'Цвет'),
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  for (final al in [
                    ('left', Icons.format_align_left, lib.t('Align left', 'По левому краю')),
                    ('center', Icons.format_align_center, lib.t('Align center', 'По центру')),
                    ('right', Icons.format_align_right, lib.t('Align right', 'По правому краю')),
                    ('justify', Icons.format_align_justify, lib.t('Justify', 'По ширине')),
                  ])
                    IconButton(
                      tooltip: al.$3,
                      onPressed: () => setAlignment(al.$1),
                      icon: Icon(al.$2, size: 18),
                      style: IconButton.styleFrom(
                        backgroundColor: currentAlign == al.$1
                            ? cs.primary.withValues(alpha: .18)
                            : Colors.transparent,
                        foregroundColor: currentAlign == al.$1
                            ? cs.primary
                            : cs.onSurfaceVariant,
                      ),
                    ),
                  IconButton(
                    tooltip: lib.t(
                      isRtl ? 'Direction: RTL (switch to LTR)' : 'Direction: LTR (switch to RTL)',
                      isRtl ? 'Направление: RTL (на LTR)' : 'Направление: LTR (на RTL)',
                    ),
                    onPressed: toggleDirection,
                    icon: Icon(
                      isRtl
                          ? Icons.format_textdirection_r_to_l
                          : Icons.format_textdirection_l_to_r,
                      size: 18,
                    ),
                    style: IconButton.styleFrom(
                      backgroundColor: isRtl
                          ? cs.primary.withValues(alpha: .18)
                          : Colors.transparent,
                      foregroundColor: isRtl ? cs.primary : cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 6),
                  tool(
                    Icons.format_list_bulleted,
                    lib.t(
                      'Bulleted list (Ctrl+Shift+7)',
                      'Маркированный список (Ctrl+Shift+7)',
                    ),
                    () => listStyle('bullet'),
                  ),
                  tool(
                    Icons.remove,
                    lib.t(
                      'Dash list (Ctrl+Shift+8)',
                      'Список с тире (Ctrl+Shift+8)',
                    ),
                    () => listStyle('dash'),
                  ),
                  tool(
                    Icons.format_list_numbered,
                    lib.t(
                      'Numbered list (Ctrl+Shift+9)',
                      'Нумерованный список (Ctrl+Shift+9)',
                    ),
                    () => listStyle('number'),
                  ),
                  tool(
                    Icons.format_indent_decrease,
                    lib.t(
                      'Decrease indent (Shift+Tab)',
                      'Уменьшить отступ (Shift+Tab)',
                    ),
                    () => indent(-1),
                  ),
                  tool(
                    Icons.format_indent_increase,
                    lib.t(
                      'Increase indent (Tab)',
                      'Увеличить отступ (Tab)',
                    ),
                    () => indent(1),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Map<String, dynamic>? get activeBlock =>
      note.blocks.where((b) => b['id'] == activeId).firstOrNull;

  void listStyle(String kind) {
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

  void convertTextToChecklist() {
    _ensureActiveTextBlock();
    final b = activeBlock;
    if (b == null || b['type'] != 'text') {
      add('check');
      return;
    }
    final text = (b['text'] as String?) ?? '';
    if (text.contains('\n')) {
      final idx = note.blocks.indexOf(b);
      final lines = text.split('\n');
      b['type'] = 'check';
      b['list'] = null;
      b['done'] = false;
      b['text'] = lines.first;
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
            'type': 'check',
            'indent': b['indent'] ?? 0,
            'text': line,
            'marks': <dynamic>[],
            'done': false,
          },
      ];
      note.blocks.insertAll(idx + 1, extra);
      recordChange();
      return;
    }
    setState(() {
      b['type'] = 'check';
      b['list'] = null;
      b['done'] = false;
    });
    recordChange();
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

  /// Automatically converts a plain text line into a numbered list (`1. `),
  /// interactive checklist (`- `), or bullet list (`* `) right when the user
  /// types the trailing space.
  bool handleAutoListShortcut(Map<String, dynamic> b, MarkController c) {
    if (b['type'] != 'text' || b['list'] != null) return false;
    final text = c.text;
    if (text.isEmpty) return false;
    final caret = c.selection.isValid && c.selection.isCollapsed
        ? c.selection.baseOffset.clamp(0, text.length)
        : text.length;
    final lineStart = caret > 0 ? text.lastIndexOf('\n', caret - 1) + 1 : 0;
    final nextNl = text.indexOf('\n', lineStart);
    final lineEnd = nextNl < 0 ? text.length : nextNl;
    final line = text.substring(lineStart, lineEnd);
    final hit = ListUtils.detectAutoListPrefix(line);
    if (hit == null) return false;
    // Only trigger immediately after typing the space following the marker.
    if (caret != lineStart + hit.prefixLength) return false;

    final remaining = line.substring(hit.prefixLength);
    final isCheck = hit.kind == 'check';

    if (lineStart == 0 && lineEnd == text.length) {
      // Single-line block: convert in place.
      setState(() {
        if (isCheck) {
          b['type'] = 'check';
          b['list'] = null;
          b['done'] = false;
        } else {
          b['type'] = 'text';
          b['list'] = hit.kind;
        }
        b['text'] = remaining;
      });
      c.value = TextEditingValue(
        text: remaining,
        selection: const TextSelection.collapsed(offset: 0),
      );
      recordChange();
      return true;
    }

    // Multi-line block: split preceding lines, insert the new list/checklist block,
    // and preserve any trailing lines below.
    final idx = note.blocks.indexOf(b);
    if (idx < 0) return false;
    final beforeText = lineStart > 0 ? text.substring(0, lineStart - 1) : '';
    final afterText = lineEnd < text.length ? text.substring(lineEnd + 1) : '';

    final newBlock = <String, dynamic>{
      'id': uid(),
      'type': isCheck ? 'check' : 'text',
      if (!isCheck) 'list': hit.kind,
      if (isCheck) 'done': false,
      'indent': b['indent'] ?? 0,
      'text': remaining,
      'marks': <dynamic>[],
    };

    setState(() {
      if (lineStart == 0) {
        // Trigger was on the first line of a multi-line block.
        b['text'] = remaining;
        if (isCheck) {
          b['type'] = 'check';
          b['list'] = null;
          b['done'] = false;
        } else {
          b['list'] = hit.kind;
        }
        c.value = TextEditingValue(
          text: remaining,
          selection: const TextSelection.collapsed(offset: 0),
        );
        if (afterText.isNotEmpty) {
          note.blocks.insert(idx + 1, {
            'id': uid(),
            'type': 'text',
            'text': afterText,
            'marks': <dynamic>[],
          });
        }
      } else {
        b['text'] = beforeText;
        c.value = TextEditingValue(
          text: beforeText,
          selection: TextSelection.collapsed(offset: beforeText.length),
        );
        note.blocks.insert(idx + 1, newBlock);
        if (afterText.isNotEmpty) {
          note.blocks.insert(idx + 2, {
            'id': uid(),
            'type': 'text',
            'text': afterText,
            'marks': <dynamic>[],
          });
        }
      }
    });
    recordChange();
    if (lineStart > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          final nc = controller(newBlock);
          nc.selection = const TextSelection.collapsed(offset: 0);
          active = nc;
          activeId = newBlock['id'] as String;
          focus(newBlock['id'] as String).requestFocus();
        }
      });
    }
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
        out.add({'a': ca - start, 'b': cb - start, 's': m['s']});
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

  void continueList(Map<String, dynamic> b, String value) {
    if (b['type'] != 'check' && b['list'] == null) return;
    if (_softBreakBlockId == b['id']) {
      _softBreakBlockId = null;
      return;
    }
    if (!value.contains('\n')) return;
    final lines = value.split('\n');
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
    final c = controller(b);
    c.value = TextEditingValue(
      text: lines.first,
      selection: TextSelection.collapsed(offset: lines.first.length),
    );
    final added = [
      for (final line in lines.skip(1))
        <String, dynamic>{
          'id': uid(),
          'type': b['type'],
          'list': b['list'],
          'indent': b['indent'] ?? 0,
          'text': line,
          'marks': <dynamic>[],
          'done': false,
        },
    ];
    note.blocks.insertAll(index + 1, added);
    recordChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final next = added.last;
        final c = controller(next);
        c.selection = TextSelection.collapsed(offset: c.text.length);
        focus(next['id']).requestFocus();
      }
    });
  }

  Widget? _toolbarItem(String id) {
    final cs = Theme.of(context).colorScheme;
    switch (id) {
      case 'table':
        return tool(
          AppIcons.table,
          lib.t('Add table', 'Добавить таблицу'),
          () => add('table'),
        );
      case 'format':
        return Tooltip(
          message: _shortcutTip(
            lib.t('Formatting', 'Форматирование'),
            'fmtPanel',
          ),
          child: AnimatedPressScale(
            haptic: true,
            child: AnimatedContainer(
              duration: AppMotion.duration(context, AppMotion.fast),
              curve: AppMotion.iosCurve,
              decoration: BoxDecoration(
                color: showFormatting
                    ? cs.primary.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: AppRadii.brPill,
              ),
              child: TextButton(
                onPressed: _toggleFormattingPanelPreservingFocus,
                style: TextButton.styleFrom(
                  foregroundColor: cs.primary,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  minimumSize: const Size(44, 36),
                  shape: const StadiumBorder(),
                ),
                child: const Text(
                  'Aa',
                  style: TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        );
      case 'checklist':
        return tool(
          AppIcons.checklist,
          lib.t('Add checklist item', 'Добавить задачу'),
          () => add('check'),
        );
      case 'attach':
        return tool(
          AppIcons.attachments,
          lib.t('Attach files', 'Прикрепить файлы'),
          attach,
        );
      case 'draw':
        return tool(
          AppIcons.draw,
          lib.t('Draw', 'Рисовать'),
          () => add('drawing'),
        );
      case 'undo':
        return IconButton(
          tooltip: lib.t('Undo', 'Отменить'),
          onPressed: _history.length > 1 ? undo : null,
          icon: const Icon(AppIcons.undo, size: 20),
          style: IconButton.styleFrom(foregroundColor: cs.primary),
        );
      case 'redo':
        return IconButton(
          tooltip: lib.t('Redo', 'Повторить'),
          onPressed: _future.isNotEmpty ? redo : null,
          icon: const Icon(AppIcons.redo, size: 20),
          style: IconButton.styleFrom(foregroundColor: cs.primary),
        );
      case 'pin':
        if (widget.onPin == null) return null;
        return tool(
          note.pinned ? Icons.push_pin : Icons.push_pin_outlined,
          lib.t(
            note.pinned ? 'Unpin' : 'Pin note',
            note.pinned ? 'Открепить' : 'Закрепить',
          ),
          widget.onPin!,
        );
      case 'move':
        if (widget.onMove == null) return null;
        return tool(
          Icons.drive_file_move_outline,
          lib.t('Move to folder', 'Переместить в папку'),
          widget.onMove!,
        );
      case 'lock':
        if (widget.onProtect == null) return null;
        return tool(
          note.locked ? Icons.lock : Icons.lock_outline,
          lib.t('Note protection', 'Защита заметки'),
          widget.onProtect!,
        );
      case 'duplicate':
        if (widget.onDuplicate == null || note.locked) return null;
        return tool(
          Icons.copy_outlined,
          lib.t('Duplicate', 'Дублировать'),
          widget.onDuplicate!,
        );
      case 'popout':
        if (widget.onOpenInNewWindow == null) return null;
        return IconButton(
          tooltip: lib.t('Open in new window', 'Открыть в новом окне'),
          onPressed: widget.onOpenInNewWindow,
          icon: FolioIcon(FolioGlyph.popout, size: 19, color: cs.primary),
        );
      case 'fullscreen':
        if (widget.onToggleFullscreen == null) return null;
        return IconButton(
          tooltip: lib.t(
            widget.isFullscreen ? 'Exit fullscreen' : 'Fullscreen',
            widget.isFullscreen
                ? 'Выйти из полноэкранного режима'
                : 'Полноэкранный режим',
          ),
          onPressed: widget.onToggleFullscreen,
          icon: FolioIcon(
            widget.isFullscreen
                ? FolioGlyph.exitFullscreen
                : FolioGlyph.fullscreen,
            size: 18,
            color: cs.primary,
          ),
        );
      default:
        return null;
    }
  }

  Widget editingToolbar({required bool phone}) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final keyboardOpen = phone && MediaQuery.viewInsetsOf(context).bottom > 40;
    final floatingPill = phone && !keyboardOpen && !showFormatting;
    final items = <Widget>[
      for (final id in lib.toolbarItems)
        if (_toolbarItem(id) case final w?) w,
    ];
    return FocusScope(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: AnimatedContainer(
        key: const ValueKey('editor-toolbar'),
        duration: AppMotion.duration(context, AppMotion.normal),
        curve: AppMotion.iosCurve,
        height: floatingPill ? 52 : 50,
        margin: floatingPill
            ? const EdgeInsets.fromLTRB(16, 4, 16, 12)
            : EdgeInsets.zero,
        decoration: BoxDecoration(
          color: floatingPill
              ? (isDark ? cs.surfaceContainerHigh : cs.surface)
                  .withValues(alpha: 0.96)
              : cs.surfaceContainerLow.withValues(alpha: .96),
          borderRadius: floatingPill ? AppRadii.brPill : BorderRadius.zero,
          border: floatingPill
              ? Border.all(color: cs.outlineVariant.withValues(alpha: .45))
              : Border(
                  top: BorderSide(
                    color: cs.outlineVariant.withValues(alpha: .4),
                  ),
                ),
          boxShadow: floatingPill
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.36 : 0.10),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        padding: EdgeInsets.symmetric(horizontal: floatingPill ? 12 : 10),
        child: Row(
          children: [
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: items,
              ),
            ),
            if (!phone) ...[
              PopupMenuButton<String>(
                key: const ValueKey('editor-text-tools'),
                tooltip: lib.t('Text & editing tools', 'Инструменты текста'),
                icon: const Icon(Icons.auto_fix_high_outlined, size: 18),
                onSelected: (v) async {
                  switch (v) {
                    case 'copy_rich':
                      await copyRichSelection();
                    case 'paste_plain':
                      await pasteWithMode('plain');
                    case 'paste_original':
                      await pasteWithMode('original');
                    case 'paste_match':
                      await pasteWithMode('match');
                    case 'emoji':
                      await insertEmoji();
                    case 'spell':
                      await runSpellcheckDialog();
                    case 'dictionary':
                      await showCustomDictionaryDialog(context, lib);
                    case 'dictation':
                      await triggerDictation();
                    case 'translate':
                      await translateSelection();
                    case 'toggle_typo':
                      await lib.preference(
                        'typographicReplacements',
                        (!lib.typographicReplacements).toString(),
                      );
                    case 'toggle_autocorrect':
                      await lib.preference(
                        'autoCorrect',
                        (!lib.autoCorrect).toString(),
                      );
                    case 'text_to_check':
                      convertTextToChecklist();
                    case 'check_all':
                      setAllChecklists(true);
                    case 'uncheck_all':
                      setAllChecklists(false);
                    case 'toggle_autosort_checks':
                      await lib.preference(
                        'autoSortChecklists',
                        (!lib.autoSortChecklists).toString(),
                      );
                    case 'text_to_table':
                      convertTextToTable();
                    case 'insert_link':
                      await insertOrEditLink();
                    case 'paste_image':
                      await pasteClipboardImage(imageOnly: false);
                    case 'find_in_note':
                      openFindBar();
                    case 'cycle_math_mode':
                      final next = switch (lib.mathMode) {
                        'auto' => 'suggest',
                        'suggest' => 'off',
                        _ => 'auto',
                      };
                      await lib.preference('mathMode', next);
                      _refreshMathSuggestions();
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'find_in_note',
                    child: Text(
                      lib.t('Find in note (Ctrl+F)', 'Найти в заметке (Ctrl+F)'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'cycle_math_mode',
                    child: Text(
                      switch (lib.mathMode) {
                        'auto' => lib.t(
                          'Math Notes: Auto insert',
                          'Математика: автовывод',
                        ),
                        'suggest' => lib.t(
                          'Math Notes: Suggest',
                          'Математика: предложение',
                        ),
                        _ => lib.t('Math Notes: Off', 'Математика: выкл.'),
                      },
                    ),
                  ),
                  PopupMenuItem(
                    value: 'insert_link',
                    child: Text(
                      lib.t('Add / Edit Link (Ctrl+K)', 'Ссылка (Ctrl+K)'),
                    ),
                  ),
                  if (Platform.isWindows)
                    PopupMenuItem(
                      value: 'paste_image',
                      child: Text(
                        lib.t(
                          'Paste image from clipboard (Ctrl+V)',
                          'Вставить картинку из буфера (Ctrl+V)',
                        ),
                      ),
                    ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'copy_rich',
                    child: Text(
                      lib.t(
                        'Copy with formatting',
                        'Копировать с форматированием',
                      ),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'paste_plain',
                    child: Text(
                      lib.t(
                        'Paste without formatting (Ctrl+Shift+V)',
                        'Вставить без форматирования (Ctrl+Shift+V)',
                      ),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'paste_original',
                    child: Text(
                      lib.t(
                        'Paste with original formatting',
                        'Вставить с исходным форматированием',
                      ),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'paste_match',
                    child: Text(
                      lib.t(
                        'Paste and match style',
                        'Вставить с текущим стилем',
                      ),
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'emoji',
                    child: Text(
                      lib.t('Emoji & symbols…', 'Эмодзи и спецсимволы…'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'spell',
                    child: Text(
                      lib.t('Check spelling…', 'Проверить орфографию…'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'dictionary',
                    child: Text(
                      lib.t(
                        'Custom dictionary…',
                        'Пользовательский словарь…',
                      ),
                    ),
                  ),
                  if (Platform.isWindows)
                    PopupMenuItem(
                      value: 'dictation',
                      child: Text(
                        lib.t(
                          'Windows Dictation (Win+H)',
                          'Диктовка Windows (Win+H)',
                        ),
                      ),
                    ),
                  PopupMenuItem(
                    value: 'translate',
                    child: Text(
                      lib.t(
                        'Translate selection…',
                        'Перевести выделенный текст…',
                      ),
                    ),
                  ),
                  const PopupMenuDivider(),
                  CheckedPopupMenuItem(
                    value: 'toggle_typo',
                    checked: lib.typographicReplacements,
                    child: Text(
                      lib.t(
                        'Typographic auto-replace',
                        'Типографские автозамены',
                      ),
                    ),
                  ),
                  CheckedPopupMenuItem(
                    value: 'toggle_autocorrect',
                    checked: lib.autoCorrect,
                    child: Text(
                      lib.t('Auto-correction', 'Автокоррекция'),
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'text_to_check',
                    child: Text(
                      lib.t(
                        'Convert text to checklist',
                        'Преобразовать текст в чек-лист',
                      ),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'text_to_table',
                    child: Text(
                      lib.t(
                        'Convert text to table',
                        'Преобразовать текст в таблицу',
                      ),
                    ),
                  ),
                  if (note.blocks.any((b) => b['type'] == 'check')) ...[
                    PopupMenuItem(
                      value: 'check_all',
                      child: Text(
                        lib.t('Check all tasks', 'Отметить все задачи'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'uncheck_all',
                      child: Text(
                        lib.t('Uncheck all tasks', 'Снять все отметки'),
                      ),
                    ),
                    CheckedPopupMenuItem(
                      value: 'toggle_autosort_checks',
                      checked: lib.autoSortChecklists,
                      child: Text(
                        lib.t(
                          'Auto-sort completed tasks',
                          'Автосортировка выполненных задач',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (widget.onCustomizeToolbar != null)
                IconButton(
                  tooltip: lib.t(
                    'Customize toolbar',
                    'Настроить панель инструментов',
                  ),
                  onPressed: widget.onCustomizeToolbar,
                  icon: const FolioIcon(FolioGlyph.sliders, size: 17),
                ),
            ],
          ],
        ),
      ),
    );
  }

  String _shortcutTip(String label, String shortcutId) {
    final combo = lib.shortcutFor(shortcutId);
    if (combo.isEmpty || combo.toLowerCase() == 'off') return label;
    return '$label ($combo)';
  }

  void _toggleFormattingPanelPreservingFocus() {
    final savedId = activeId;
    final savedSel = active?.selection;
    _ensureActiveTextBlock();
    setFormattingVisible(!showFormatting);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreFocusAndSelection(savedId ?? activeId, savedSel);
      if (showFormatting) {
        Future.delayed(const Duration(milliseconds: 240), () {
          if (mounted && showFormatting) {
            _ensureActiveBlockVisible();
          }
        });
      }
    });
  }

  void _toggleDefaultHighlight() {
    final activeSet = active?.activeStyles() ?? const <String>{};
    final existingHl = activeSet
        .where((s) => s == 'highlight' || s.startsWith('hl:'))
        .firstOrNull;
    format(existingHl ?? 'hl:orange');
  }

  Map<ShortcutActivator, VoidCallback> _buildEditorShortcuts() {
    final map = <ShortcutActivator, VoidCallback>{
      ...() {
        final act = ShortcutCodec.parse(lib.shortcutFor('findInNote'));
        if (act == null) return <ShortcutActivator, VoidCallback>{};
        return {act: openFindBar};
      }(),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyV,
        physicalKey: PhysicalKeyboardKey.keyV,
        control: true,
        shift: true,
      ): () => pasteWithMode('plain'),
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyZ,
        physicalKey: PhysicalKeyboardKey.keyZ,
        control: true,
      ): undo,
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyY,
        physicalKey: PhysicalKeyboardKey.keyY,
        control: true,
      ): redo,
      const PhysicalShortcutActivator(
        LogicalKeyboardKey.keyZ,
        physicalKey: PhysicalKeyboardKey.keyZ,
        control: true,
        shift: true,
      ): redo,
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
    bind('fmtPanel', _toggleFormattingPanelPreservingFocus);
    return map;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final phone = MediaQuery.sizeOf(context).width < 700;
    final sections = SectionTree.compute(note.blocks);
    return CallbackShortcuts(
      bindings: _buildEditorShortcuts(),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (_mathSuggestions.isNotEmpty)
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(left: 16),
                    child: Row(
                      children: [
                        for (final m in _mathSuggestions)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ActionChip(
                              key: ValueKey(
                                'math-suggest-${m.blockId}-${m.lineIndex}',
                              ),
                              visualDensity: VisualDensity.compact,
                              avatar: Icon(
                                AppIcons.math,
                                size: 15,
                                color: cs.primary,
                              ),
                              backgroundColor: cs.primary.withValues(
                                alpha: 0.13,
                              ),
                              side: BorderSide(
                                color: cs.primary.withValues(alpha: 0.45),
                              ),
                              shape: const StadiumBorder(),
                              label: Text(
                                '= ${m.formattedValue}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: cs.primary,
                                ),
                              ),
                              tooltip:
                                  '${m.expression} = ${m.formattedValue}',
                              onPressed: () => _applyMathSuggestion(m),
                            ),
                          ),
                      ],
                    ),
                  ),
                )
              else if (_linkSuggestions.isNotEmpty)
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
                )
              else if (_predictiveSuggestions.isNotEmpty)
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(left: 16),
                    child: Row(
                      children: [
                        for (final word in _predictiveSuggestions)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ActionChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                word,
                                style: const TextStyle(fontSize: 12),
                              ),
                              onPressed: () => _acceptPrediction(word),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              IconButton(
                tooltip: lib.t('Undo', 'Отменить'),
                onPressed: _history.length > 1 ? undo : null,
                icon: const Icon(Icons.undo, size: 21),
              ),
              IconButton(
                tooltip: lib.t('Redo', 'Повторить'),
                onPressed: _future.isNotEmpty ? redo : null,
                icon: const Icon(Icons.redo, size: 21),
              ),
              const SizedBox(width: 14),
            ],
          ),
          _buildInNoteFindBar(cs),
          Expanded(
            child: Builder(
              builder: (context) {
                final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
                if (bottomInset != _lastBottomInset) {
                  final grew = bottomInset > _lastBottomInset;
                  _lastBottomInset = bottomInset;
                  if (grew) _ensureActiveBlockVisible();
                }
                return SingleChildScrollView(
                  controller: _scrollController,
                  physics: AppMotion.scrollPhysics(context),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.manual,
                  padding: EdgeInsets.fromLTRB(
                    phone ? 22 : 38,
                    4,
                    phone ? 22 : 38,
                    48,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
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
                              () => showCreatedDate = !showCreatedDate,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              child: Text(
                                showCreatedDate
                                    ? '${lib.t('Created', 'Создано')}: ${_date(note.created)}'
                                    : _date(note.updated),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        key: _titleKey,
                        controller: title,
                        focusNode: titleFocus,
                        onTap: () => _preferredCaretX = -1,
                        autofocus: note.title.isEmpty,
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
                    style: TextStyle(
                      fontSize: phone ? 30 : 28,
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                      letterSpacing: -.5,
                      color: cs.onSurface,
                    ),
                    decoration: InputDecoration(
                      hintText: lib.t('Title', 'Название'),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      isCollapsed: true,
                      contentPadding: EdgeInsets.zero,
                      hintStyle: TextStyle(
                        color: cs.onSurfaceVariant.withValues(alpha: .5),
                      ),
                    ),
                  ),
                  SizedBox(height: phone ? 12 : 16),
                  for (int bi = 0; bi < note.blocks.length; bi++)
                    if (!sections.hiddenIds.contains(note.blocks[bi]['id']))
                      () {
                        final b = note.blocks[bi];
                        final nextVisible = note.blocks
                            .skip(bi + 1)
                            .where((x) => !sections.hiddenIds.contains(x['id']))
                            .firstOrNull;
                        final isListOrCheck =
                            b['type'] == 'check' || b['list'] != null;
                        final nextIsListOrCheck = nextVisible != null &&
                            (nextVisible['type'] == 'check' ||
                                nextVisible['list'] != null);
                        final isDivider = b['type'] == 'divider';
                        final nextIsDivider = nextVisible?['type'] == 'divider';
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
                        final compactMobile = Platform.isAndroid || phone;
                        final double bottomGap = isDivider || nextIsDivider
                            ? 3.0
                            : isListOrCheck
                            ? (nextIsListOrCheck ? 1.0 : 6.0)
                            : (isPlainPara && nextIsPlainPara)
                            ? (compactMobile ? 4.0 : 6.0)
                            : (compactMobile ? 6.0 : 8.0);
                        final isCollapsible = SectionTree.isCollapsible(b);
                        final isCollapsed = b['collapsed'] == true;
                        final alwaysShowChevron = Platform.isAndroid || phone;
                        final showChevron =
                            isCollapsible &&
                            (alwaysShowChevron ||
                                _hoveredHeadingId == b['id'] ||
                                isCollapsed);

                        Widget rowBody = Row(
                          crossAxisAlignment: isCollapsible
                              ? CrossAxisAlignment.center
                              : CrossAxisAlignment.start,
                          children: [
                            if (isCollapsible)
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 140),
                                curve: Curves.easeOutCubic,
                                width: showChevron
                                    ? (alwaysShowChevron ? 28 : 24)
                                    : 0,
                                clipBehavior: Clip.hardEdge,
                                decoration: const BoxDecoration(),
                                child: AnimatedOpacity(
                                  duration: const Duration(milliseconds: 120),
                                  opacity: showChevron ? 1 : 0,
                                  child: Padding(
                                    padding: const EdgeInsets.only(right: 2),
                                    child: InkWell(
                                      key: ValueKey('collapse-${b['id']}'),
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: () => toggleCollapse(b),
                                      child: Padding(
                                        padding: EdgeInsets.all(
                                          alwaysShowChevron ? 3 : 2,
                                        ),
                                        child: AnimatedRotation(
                                          turns: isCollapsed ? -0.25 : 0,
                                          duration: const Duration(
                                            milliseconds: 160,
                                          ),
                                          curve: Curves.easeOutCubic,
                                          child: Icon(
                                            Icons.expand_more_rounded,
                                            size: alwaysShowChevron ? 20 : 18,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            Expanded(child: block(b)),
                          ],
                        );

                        if (isCollapsible) {
                          rowBody = MouseRegion(
                            key: ValueKey('heading-hover-${b['id']}'),
                            onEnter: (_) {
                              if (_hoveredHeadingId != b['id']) {
                                setState(
                                  () => _hoveredHeadingId = b['id'] as String,
                                );
                              }
                            },
                            onExit: (_) {
                              if (_hoveredHeadingId == b['id']) {
                                setState(() => _hoveredHeadingId = null);
                              }
                            },
                            child: rowBody,
                          );
                        }

                        return Padding(
                          key: ValueKey(b['id']),
                          padding: EdgeInsets.only(
                            bottom: bottomGap,
                            left: (b['indent'] as int? ?? 0) * 20.0,
                          ),
                          child: rowBody,
                        );
                      }(),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      final last = note.blocks.lastOrNull;
                      if (last == null ||
                          last['type'] != 'text' ||
                          sections.hiddenIds.contains(last['id'])) {
                        add('text');
                      } else {
                        focus(last['id']).requestFocus();
                      }
                    },
                    child: const SizedBox(height: 70),
                  ),
                  _buildTagsEditor(cs),
                ],
              ),
            );
              },
            ),
          ),
          editingToolbar(phone: phone),
          AnimatedSize(
            duration: AppMotion.duration(context, const Duration(milliseconds: 250)),
            curve: AppMotion.iosCurve,
            alignment: Alignment.bottomCenter,
            child: AnimatedSwitcher(
              duration: AppMotion.duration(context, AppMotion.normal),
              switchInCurve: AppMotion.iosCurve,
              switchOutCurve: AppMotion.iosExitCurve,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.14),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: showFormatting
                  ? formatPanel()
                  : const SizedBox.shrink(key: ValueKey('format-panel-hidden')),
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

  void _syncControllersFromNote() {
    title.text = note.title;
    tags.text = note.tags;
    for (final b in note.blocks) {
      final c = controllers[b['id']];
      if (c != null && b['text'] is String && c.text != b['text']) {
        final next = b['text'] as String;
        c.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
      }
    }
    setState(() {});
  }

  Future<void> _showEditorTagMenu(String tag, Offset pos) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: [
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
    if (action == 'plain') {
      await lib.convertTagToPlainText(tag, onlyNote: note);
      _syncControllersFromNote();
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
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      '#',
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.2,
                        leadingDistribution: TextLeadingDistribution.even,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(width: 2),
                    IntrinsicWidth(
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
                            isCollapsed: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              for (final tag in tagList)
                TagPill(
                  key: ValueKey('editor-tag-$tag'),
                  tag: tag,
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

  Widget block(Map<String, dynamic> b) {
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
        final isQuote = b['quote'] == true;
        final isRtl = b['dir'] == 'rtl';
        final isListOrCheck = b['type'] == 'check' || b['list'] != null;
        final hasSelection =
            c.selection.isValid && !c.selection.isCollapsed && activeId == b['id'];
        Widget field = TextField(
          controller: c,
          onTap: () {
            _preferredCaretX = -1;
            if (HardwareKeyboard.instance.isControlPressed &&
                c.selection.isValid) {
              final pos = c.selection.baseOffset;
              final hit = LinkUtils.extractBlockLinks(b)
                  .where((l) => pos >= l.start && pos <= l.end)
                  .firstOrNull;
              if (hit != null) _activateLink(b, hit);
            }
          },
          onChanged: (v) {
            final prevLen = (b['text'] as String? ?? '').length;
            final grew = v.length > prevLen;
            _preferredCaretX = -1;
            c.maybeTransform(
              typography: lib.typographicReplacements,
              autoCorrect: lib.autoCorrect,
              ru: lib.ru,
            );
            if (handleQuoteEnterFromInput(b, c)) {
              _ensureActiveBlockVisible();
              return;
            }
            if (_handleHeadingEnter(b, c)) {
              _ensureActiveBlockVisible();
              return;
            }
            if (handleAutoDividerShortcut(b, c)) {
              _ensureActiveBlockVisible();
              return;
            }
            if (handleAutoListShortcut(b, c)) {
              _ensureActiveBlockVisible();
              return;
            }
            continueList(b, c.text);
            _handleMathAfterTextChange(b, c, grew: grew);
          },
          textAlign: _resolveAlign(b),
          textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
          selectionControls: Platform.isAndroid
              ? null
              : CupertinoTextSelectionControls(),
          contextMenuBuilder: (ctx, editableTextState) {
            final items = editableTextState.contextMenuButtonItems
                .map(
                  (item) => item.type == ContextMenuButtonType.paste
                      ? ContextMenuButtonItem(
                          type: item.type,
                          label: item.label,
                          onPressed: () {
                            editableTextState.hideToolbar();
                            _smartPasteInBlock(b, c);
                          },
                        )
                      : item,
                )
                .toList();
            return AdaptiveTextSelectionToolbar.buttonItems(
              anchors: editableTextState.contextMenuAnchors,
              buttonItems: items,
            );
          },
          scrollPadding: const EdgeInsets.only(top: 16, bottom: 28),
          focusNode: focus(b['id']),
          maxLines: null,
          keyboardType: TextInputType.multiline,
          style: TextStyle(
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
            decoration: b['done'] == true ? TextDecoration.lineThrough : null,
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

        Widget contentRow = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (b['list'] != null)
              SizedBox(
                height: 24,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      switch (b['list']) {
                        'bullet' => ListUtils.bulletGlyph(
                          b['indent'] as int? ?? 0,
                        ),
                        'dash' => '—',
                        _ =>
                          '${ListUtils.numberFor(note.blocks, note.blocks.indexOf(b))}.',
                      },
                      style: const TextStyle(
                        fontSize: 16,
                        height: 1.0,
                      ),
                    ),
                  ),
                ),
              ),
            if (b['type'] == 'check')
              AppMotion.useMobileMotion(context)
                  ? AnimatedCheckCircle(
                      checked: b['done'] == true,
                      onChanged: (v) => toggleCheckItem(b, v),
                    )
                  : SizedBox(
                      height: 24,
                      width: 28,
                      child: Center(
                        child: Transform.scale(
                          scale: 0.9,
                          child: Checkbox(
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                            shape: const CircleBorder(),
                            value: b['done'] ?? false,
                            onChanged: (v) => toggleCheckItem(b, v),
                          ),
                        ),
                      ),
                    ),
            Expanded(child: field),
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
          final isDark = Theme.of(context).brightness == Brightness.dark;
          contentRow = Container(
            key: ValueKey('quote-${b['id']}'),
            padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: isDark ? .14 : .09),
              border: Border(
                left: BorderSide(color: cs.primary, width: 4),
              ),
              borderRadius: const BorderRadius.horizontal(
                right: Radius.circular(8),
              ),
            ),
            child: contentRow,
          );
        }

        final blockLinks = LinkUtils.extractBlockLinks(b);
        final visibleLinks = blockLinks.where((l) {
          if (l.isInternal && l.noteId != null) {
            final t = lib.notes.where((n) => n.id == l.noteId).firstOrNull;
            if (t == null || t.purged || t.deleted != null) return true;
          }
          if (activeId == b['id'] && c.selection.isValid) {
            final pos = c.selection.baseOffset;
            return pos >= l.start && pos <= l.end;
          }
          return false;
        }).toList();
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
              if (visibleLinks.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 2),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final link in visibleLinks)
                        _buildLinkChip(b, link, cs),
                    ],
                  ),
                ),
            ],
          ),
        );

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
        return _buildLinkPreviewCard(b, cs);
      case 'table':
        return TableBlockWidget(
          key: ValueKey('tbl-widget-${b['id']}'),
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
        final isPdf = name.toLowerCase().endsWith('.pdf');
        final isScan = b['scan'] == true;
        final isCompact = b['view'] == 'compact';
        final sizePref = (b['size'] as String?) ?? 'full'; // 'small' | 'medium' | 'full'
        final cacheHint =
            (b['sha256'] ?? b['attachmentId'] ?? b['id'])?.toString();
        final bytes = ImageByteCache.bytesFor(rawData, idHint: cacheHint);
        final sizeLabel = bytes.length >= 1024 * 1024
            ? '${(bytes.length / (1024 * 1024)).toStringAsFixed(1)} MB'
            : '${(bytes.length / 1024).ceil()} KB';

        if (image) {
          final provider = ImageByteCache.providerFor(
            rawData,
            idHint: cacheHint,
          );
          void openFullImage() {
            showDialog(
              context: context,
              builder: (_) => Dialog(
                backgroundColor: Colors.transparent,
                insetPadding: const EdgeInsets.all(24),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    color: cs.surface,
                    child: Stack(
                      children: [
                        InteractiveViewer(
                          maxScale: 5.0,
                          child: Image(
                            image: provider,
                            gaplessPlayback: true,
                          ),
                        ),
                        Positioned(
                          right: 8,
                          top: 8,
                          child: IconButton.filledTonal(
                            onPressed: () => Navigator.pop(context),
                            icon: const Icon(Icons.close),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }

          Widget buildImageMenu({bool lightIcon = true}) => PopupMenuButton<String>(
            key: ValueKey('img-menu-${b['id']}'),
            tooltip: lib.t('Image actions', 'Действия с изображением'),
            icon: Icon(
              Icons.more_vert,
              size: 18,
              color: lightIcon ? Colors.white : cs.onSurfaceVariant,
            ),
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            onSelected: (action) async {
              switch (action) {
                case 'open':
                  openFullImage();
                case 'toggle_view':
                  setState(() {
                    b['view'] = isCompact ? 'large' : 'compact';
                  });
                  recordChange();
                case 'size_small':
                case 'size_medium':
                case 'size_full':
                  setState(() {
                    b['view'] = 'large';
                    b['size'] = action.substring(5);
                  });
                  recordChange();
                case 'rename':
                  await _renameAttachment(b);
                case 'ocr_text':
                  await _showImageOcrDialog(b);
                case 'copy_img':
                  await Native.writeClipboardImage(rawData);
                case 'download':
                  await _saveAttachmentToDownloads(name, rawData);
                case 'delete':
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
                    Text(lib.t('Open full size', 'Открыть полностью')),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'toggle_view',
                child: Row(
                  children: [
                    Icon(
                      isCompact
                          ? Icons.photo_size_select_large_rounded
                          : Icons.view_agenda_outlined,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      isCompact
                          ? lib.t('Large view', 'Крупный вид')
                          : lib.t('Compact view', 'Компактный вид'),
                    ),
                  ],
                ),
              ),
              if (!isCompact) ...[
                PopupMenuItem(
                  value: 'size_small',
                  child: Row(
                    children: [
                      Icon(
                        sizePref == 'small' ? Icons.check_rounded : Icons.photo_size_select_small_rounded,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(lib.t('Size: Small', 'Размер: Маленький')),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'size_medium',
                  child: Row(
                    children: [
                      Icon(
                        sizePref == 'medium' ? Icons.check_rounded : Icons.photo_size_select_large_rounded,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(lib.t('Size: Medium', 'Размер: Средний')),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'size_full',
                  child: Row(
                    children: [
                      Icon(
                        sizePref == 'full' ? Icons.check_rounded : Icons.aspect_ratio_rounded,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(lib.t('Size: Large', 'Размер: Крупный')),
                    ],
                  ),
                ),
              ],
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'rename',
                child: Row(
                  children: [
                    const Icon(AppIcons.rename, size: 18),
                    const SizedBox(width: 8),
                    Text(lib.t('Rename', 'Переименовать')),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'ocr_text',
                child: Row(
                  children: [
                    const Icon(Icons.text_snippet_rounded, size: 18),
                    const SizedBox(width: 8),
                    Text(lib.t('Recognize text (OCR)', 'Распознать текст (OCR)')),
                  ],
                ),
              ),
              if (Platform.isWindows)
                PopupMenuItem(
                  value: 'copy_img',
                  child: Row(
                    children: [
                      const Icon(Icons.copy_rounded, size: 18),
                      const SizedBox(width: 8),
                      Text(lib.t('Copy image', 'Копировать картинку')),
                    ],
                  ),
                ),
              PopupMenuItem(
                value: 'download',
                child: Row(
                  children: [
                    const Icon(Icons.download_outlined, size: 18),
                    const SizedBox(width: 8),
                    Text(lib.t('Save to Downloads', 'Скачать в Загрузки')),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'delete',
                child: Row(
                  children: [
                    Icon(Icons.delete_outline, size: 18, color: cs.error),
                    const SizedBox(width: 8),
                    Text(
                      lib.t('Delete', 'Удалить'),
                      style: TextStyle(color: cs.error),
                    ),
                  ],
                ),
              ),
            ],
          );

          if (isCompact) {
            return Container(
              key: ValueKey('file-compact-${b['id']}'),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                border: Border.all(color: cs.outlineVariant.withValues(alpha: .6)),
                borderRadius: AppRadii.brMd,
              ),
              child: ListTile(
                dense: true,
                contentPadding: const EdgeInsets.fromLTRB(8, 2, 4, 2),
                leading: ClipRRect(
                  borderRadius: AppRadii.brSm,
                  child: Image(
                    image: provider,
                    width: 40,
                    height: 40,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                ),
                title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(sizeLabel, style: const TextStyle(fontSize: 11)),
                trailing: buildImageMenu(lightIcon: false),
                onTap: openFullImage,
              ),
            );
          }

          final fullWidthDefault =
              Platform.isAndroid || MediaQuery.sizeOf(context).width < 600;
          final double? maxImgWidth = switch (sizePref) {
            'small' => 240.0,
            'medium' => 420.0,
            _ => null,
          };
          final double maxImgHeight = switch (sizePref) {
            'small' => 200.0,
            'medium' => 320.0,
            _ => 420.0,
          };
          return Align(
            alignment: Alignment.centerLeft,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Stack(
                children: [
                  GestureDetector(
                    onTap: openFullImage,
                    child: (fullWidthDefault && maxImgWidth == null)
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
                            constraints: BoxConstraints(
                              maxWidth: maxImgWidth ?? double.infinity,
                              maxHeight: maxImgHeight,
                            ),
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
                      child: buildImageMenu(lightIcon: true),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        Future<void> openFilePrimary() async {
          try {
            await Native.open(name, rawData);
          } catch (e) {
            error(e);
          }
        }

        final fileMenu = PopupMenuButton<String>(
          key: ValueKey('file-menu-${b['id']}'),
          tooltip: lib.t('Attachment actions', 'Действия с вложением'),
          icon: Icon(Icons.more_vert, size: 18, color: cs.onSurfaceVariant),
          padding: const EdgeInsets.all(4),
          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
          onSelected: (action) async {
            switch (action) {
              case 'open_ext':
                try {
                  await Native.open(name, rawData);
                } catch (e) {
                  error(e);
                }
              case 'toggle_view':
                setState(() {
                  b['view'] = isCompact ? 'large' : 'compact';
                });
                recordChange();
              case 'rename':
                await _renameAttachment(b);
              case 'download':
                await _saveAttachmentToDownloads(name, rawData);
              case 'delete':
                setState(() => note.blocks.remove(b));
                recordChange();
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'open_ext',
              child: Row(
                children: [
                  const Icon(Icons.open_in_new_rounded, size: 18),
                  const SizedBox(width: 8),
                  Text(lib.t('Open', 'Открыть')),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'toggle_view',
              child: Row(
                children: [
                  Icon(
                    isCompact
                        ? Icons.view_stream_outlined
                        : Icons.view_headline_rounded,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    isCompact
                        ? lib.t('Large card', 'Крупная карточка')
                        : lib.t('Compact view', 'Компактный вид'),
                  ),
                ],
              ),
            ),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'rename',
              child: Row(
                children: [
                  const Icon(AppIcons.rename, size: 18),
                  const SizedBox(width: 8),
                  Text(lib.t('Rename', 'Переименовать')),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'download',
              child: Row(
                children: [
                  const Icon(Icons.download_outlined, size: 18),
                  const SizedBox(width: 8),
                  Text(lib.t('Save to Downloads', 'Скачать в Загрузки')),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'delete',
              child: Row(
                children: [
                  Icon(Icons.delete_outline, size: 18, color: cs.error),
                  const SizedBox(width: 8),
                  Text(
                    lib.t('Delete', 'Удалить'),
                    style: TextStyle(color: cs.error),
                  ),
                ],
              ),
            ),
          ],
        );

        final fileIcon = isScan
            ? Icons.document_scanner_rounded
            : isPdf
            ? Icons.picture_as_pdf_rounded
            : Icons.insert_drive_file_outlined;
        final actionHint = isPdf
            ? lib.t('Tap to preview PDF', 'Нажмите для просмотра PDF')
            : lib.t('Tap to open', 'Нажмите, чтобы открыть');

        if (isCompact) {
          return Container(
            key: ValueKey('file-compact-${b['id']}'),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              border: Border.all(color: cs.outlineVariant.withValues(alpha: .55)),
              borderRadius: AppRadii.brMd,
            ),
            child: ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: const EdgeInsets.fromLTRB(10, 0, 4, 0),
              leading: Icon(fileIcon, size: 19, color: cs.primary),
              title: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    sizeLabel,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  ),
                  fileMenu,
                ],
              ),
              onTap: openFilePrimary,
            ),
          );
        }

        return Container(
          key: ValueKey('file-card-${b['id']}'),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            border: Border.all(color: cs.outlineVariant.withValues(alpha: .65)),
            borderRadius: AppRadii.brMd,
          ),
          child: ListTile(
            contentPadding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
            leading: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: .12),
                borderRadius: AppRadii.brSm,
              ),
              child: Icon(fileIcon, color: cs.primary, size: 22),
            ),
            title: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            subtitle: Text(
              '${isScan ? '${lib.t('Scan', 'Скан')} · ' : ''}$sizeLabel · $actionHint',
              style: const TextStyle(fontSize: 11.5),
            ),
            trailing: fileMenu,
            onTap: openFilePrimary,
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildLinkChip(
    Map<String, dynamic> b,
    ParsedLink link,
    ColorScheme cs,
  ) {
    final targetNote = link.isInternal && link.noteId != null
        ? lib.notes.where((n) => n.id == link.noteId).firstOrNull
        : null;
    final broken = link.isInternal &&
        (targetNote == null || targetNote.purged || targetNote.deleted != null);
    final label = link.isInternal
        ? (broken
              ? '${link.displayText} (${lib.t('deleted', 'удалена')})'
              : link.displayText)
        : (link.displayText.length > 36
              ? '${link.displayText.substring(0, 34)}…'
              : link.displayText);

    return Container(
      key: ValueKey(
        'link-chip-${b['id']}-${link.start}-${link.isInternal ? link.noteId : link.url}',
      ),
      padding: const EdgeInsets.fromLTRB(8, 3, 4, 3),
      decoration: BoxDecoration(
        color: broken
            ? cs.errorContainer.withValues(alpha: .35)
            : cs.primary.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: broken
              ? cs.error.withValues(alpha: .5)
              : cs.primary.withValues(alpha: .35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => _activateLink(b, link),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  broken
                      ? Icons.link_off
                      : link.isInternal
                      ? Icons.description_outlined
                      : Icons.open_in_new,
                  size: 13.5,
                  color: broken ? cs.error : cs.primary,
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: broken ? cs.error : cs.primary,
                    decoration: broken ? TextDecoration.lineThrough : null,
                  ),
                ),
              ],
            ),
          ),
          if (!link.isInternal &&
              link.url != null &&
              (link.url!.startsWith('http://') ||
                  link.url!.startsWith('https://')))
            Tooltip(
              message: lib.t('Insert preview card', 'Карточка предпросмотра'),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => addLinkPreviewCard(link.url!),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Icon(
                    Icons.web_outlined,
                    size: 13.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          if (!link.isAutoDetected)
            Tooltip(
              message: lib.t('Edit link', 'Редактировать ссылку'),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => insertOrEditLink(targetBlock: b, existingLink: link),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Icon(
                    Icons.edit_outlined,
                    size: 13,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLinkPreviewCard(Map<String, dynamic> b, ColorScheme cs) {
    final isInternal = b['noteId'] is String && (b['noteId'] as String).isNotEmpty;
    final noteId = b['noteId'] as String?;
    final sectionId = b['sectionBlockId'] as String?;
    final url = (b['url'] as String?) ?? '';
    final isCompact = b['display'] == 'compact';

    final targetNote = isInternal
        ? lib.notes.where((n) => n.id == noteId).firstOrNull
        : null;
    final broken = isInternal &&
        (targetNote == null || targetNote.purged || targetNote.deleted != null);

    final host = isInternal
        ? (broken
              ? lib.t('Deleted note', 'Заметка удалена')
              : lib.t('Note link', 'Ссылка на заметку'))
        : ((b['host'] as String?) ?? LinkUtils.hostOf(url));
    final cardTitle = isInternal && b['autoTitle'] == true && !broken
        ? (LinkUtils.resolveTargetLabel(
                lib.notes,
                noteId!,
                sectionBlockId: sectionId,
              ) ??
              (b['title'] as String? ?? host))
        : ((b['title'] as String?)?.trim().isNotEmpty == true
              ? b['title'] as String
              : host);
    final desc = (b['description'] as String?)?.trim() ?? '';

    Future<void> openBlockLink() async {
      if (isInternal) {
        await _activateLink(
          b,
          ParsedLink(
            start: 0,
            end: cardTitle.length,
            displayText: cardTitle,
            isInternal: true,
            noteId: noteId,
            sectionBlockId: sectionId,
          ),
        );
      } else {
        try {
          await Native.openUrl(url);
        } catch (e) {
          error(e);
        }
      }
    }

    Future<void> editBlockLink() async {
      final res = await showLinkDialog(
        context: context,
        lib: lib,
        currentNoteId: note.id,
        initialText: cardTitle,
        initialUrl: isInternal ? null : url,
        initialNoteId: noteId,
        initialSectionId: sectionId,
        initialAutoTitle: b['autoTitle'] == true,
        initialDisplayMode:
            isCompact ? LinkDisplayMode.compact : LinkDisplayMode.card,
        editing: true,
      );
      if (res == null || !mounted) return;
      if (res.removed) {
        setState(() => note.blocks.remove(b));
        recordChange();
        return;
      }
      if (res.displayMode == LinkDisplayMode.inline) {
        final idx = note.blocks.indexOf(b);
        if (idx >= 0) {
          final markStyle = res.isInternal
              ? LinkUtils.encodeNoteLink(
                  res.noteId!,
                  sectionBlockId: res.sectionBlockId,
                  autoTitle: res.autoTitle,
                )
              : LinkUtils.encodeExternal(res.url!);
          setState(() {
            note.blocks[idx] = {
              'id': uid(),
              'type': 'text',
              'text': res.displayText,
              'marks': [
                {'a': 0, 'b': res.displayText.length, 's': markStyle},
              ],
            };
          });
          recordChange();
        }
        return;
      }
      b['display'] =
          res.displayMode == LinkDisplayMode.compact ? 'compact' : 'card';
      if (res.isInternal && res.noteId != null) {
        b.remove('url');
        b['noteId'] = res.noteId;
        b['sectionBlockId'] = res.sectionBlockId;
        b['autoTitle'] = res.autoTitle;
        b['title'] = res.displayText;
        b['host'] = lib.t('Note link', 'Ссылка на заметку');
      } else if (res.url != null) {
        b.remove('noteId');
        b.remove('sectionBlockId');
        b['url'] = res.url!;
        b['host'] = LinkUtils.hostOf(res.url!);
        b['title'] = res.displayText;
      }
      recordChange();
    }

    if (isCompact) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Container(
          key: ValueKey('link-compact-${b['id']}'),
          margin: const EdgeInsets.symmetric(vertical: 2),
          decoration: BoxDecoration(
            color: broken
                ? cs.errorContainer.withValues(alpha: .35)
                : cs.primary.withValues(alpha: .11),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: broken
                  ? cs.error.withValues(alpha: .5)
                  : cs.primary.withValues(alpha: .35),
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: openBlockLink,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    broken
                        ? Icons.link_off
                        : isInternal
                        ? Icons.description_outlined
                        : Icons.public,
                    size: 15,
                    color: broken ? cs.error : cs.primary,
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      cardTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: broken ? cs.error : cs.primary,
                        decoration: broken ? TextDecoration.lineThrough : null,
                      ),
                    ),
                  ),
                  if (host.isNotEmpty && host != cardTitle) ...[
                    const SizedBox(width: 6),
                    Text(
                      '· $host',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () {
                      setState(() => b['display'] = 'card');
                      recordChange();
                    },
                    child: Tooltip(
                      message: lib.t('Expand to card', 'Развернуть в карточку'),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Icons.web_outlined,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: editBlockLink,
                    child: Tooltip(
                      message: lib.t('Edit link', 'Редактировать ссылку'),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Icons.edit_outlined,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: ValueKey('link-card-${b['id']}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: broken
              ? cs.error.withValues(alpha: .5)
              : cs.outlineVariant.withValues(alpha: .7),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: openBlockLink,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: (broken ? cs.error : cs.primary).withValues(alpha: .14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  broken
                      ? Icons.link_off
                      : isInternal
                      ? Icons.description_outlined
                      : Icons.public,
                  size: 22,
                  color: broken ? cs.error : cs.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cardTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        decoration: broken ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    if (desc.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          desc,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    const SizedBox(height: 3),
                    Text(
                      host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: broken ? cs.error : cs.primary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: lib.t('Compact view', 'Компактный вид'),
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  setState(() => b['display'] = 'compact');
                  recordChange();
                },
                icon: const Icon(Icons.label_outline, size: 17),
              ),
              IconButton(
                tooltip: lib.t('Edit link', 'Изменить адрес'),
                visualDensity: VisualDensity.compact,
                onPressed: editBlockLink,
                icon: const Icon(Icons.edit_outlined, size: 17),
              ),
              const Icon(Icons.open_in_new, size: 17),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _spellTimer?.cancel();
    _scrollController.dispose();
    _findCtrl.dispose();
    _findFocus.dispose();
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
