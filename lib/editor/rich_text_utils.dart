import 'package:flutter/material.dart';

class HighlightColorSpec {
  final String markKey;
  final String en;
  final String ru;
  final Color swatch;
  final Color fill;

  const HighlightColorSpec({
    required this.markKey,
    required this.en,
    required this.ru,
    required this.swatch,
    required this.fill,
  });
}

class TextColorSpec {
  final String markKey;
  final String en;
  final String ru;
  final Color? color;

  const TextColorSpec({
    required this.markKey,
    required this.en,
    required this.ru,
    required this.color,
  });
}

class RichTextCatalog {
  /// Five Apple Notes highlight colors required by Stage 3 specification.
  static const List<HighlightColorSpec> highlights = [
    HighlightColorSpec(
      markKey: 'hl:red',
      en: 'Red',
      ru: 'Красный',
      swatch: Color(0xffdc2626),
      fill: Color(0x52ef4444),
    ),
    HighlightColorSpec(
      markKey: 'hl:purple',
      en: 'Purple',
      ru: 'Фиолетовый',
      swatch: Color(0xff8b5cf6),
      fill: Color(0x52a78bfa),
    ),
    HighlightColorSpec(
      markKey: 'hl:blue',
      en: 'Blue',
      ru: 'Голубой',
      swatch: Color(0xff0ea5e9),
      fill: Color(0x5238bdf8),
    ),
    HighlightColorSpec(
      markKey: 'hl:green',
      en: 'Green',
      ru: 'Зелёный',
      swatch: Color(0xff22c55e),
      fill: Color(0x524ade80),
    ),
    HighlightColorSpec(
      markKey: 'hl:orange',
      en: 'Orange',
      ru: 'Оранжевый',
      swatch: Color(0xfff97316),
      fill: Color(0x52fb923c),
    ),
  ];

  static const List<TextColorSpec> textColors = [
    TextColorSpec(markKey: 'color:default', en: 'Default', ru: 'По умолчанию', color: null),
    TextColorSpec(markKey: 'color:red', en: 'Red', ru: 'Красный', color: Color(0xffdc2626)),
    TextColorSpec(markKey: 'color:orange', en: 'Orange', ru: 'Оранжевый', color: Color(0xffea580c)),
    TextColorSpec(markKey: 'color:green', en: 'Green', ru: 'Зелёный', color: Color(0xff16a34a)),
    TextColorSpec(markKey: 'color:blue', en: 'Blue', ru: 'Синий', color: Color(0xff2563eb)),
    TextColorSpec(markKey: 'color:purple', en: 'Purple', ru: 'Фиолетовый', color: Color(0xff7c3aed)),
    TextColorSpec(markKey: 'color:pink', en: 'Pink', ru: 'Розовый', color: Color(0xffdb2777)),
    TextColorSpec(markKey: 'color:gray', en: 'Gray', ru: 'Серый', color: Color(0xff6b7280)),
  ];

  static const List<String> fontFamilies = [
    'default',
    'Segoe UI',
    'Georgia',
    'Consolas',
    'Arial',
    'Times New Roman',
  ];

  static const List<int> fontSizes = [12, 14, 16, 17, 20, 24, 28, 32];

  static Color? resolveHighlight(String mark) {
    if (mark == 'highlight') return const Color(0x66efc558);
    // Legacy saved pink markers retain their exact appearance; not offered in
    // the palette anymore, and never migrated in note/sync/backup data.
    if (mark == 'hl:pink') return const Color(0x52f472b6);
    for (final h in highlights) {
      if (h.markKey == mark) return h.fill;
    }
    return null;
  }

  static Color? resolveTextColor(String mark) {
    for (final c in textColors) {
      if (c.markKey == mark) return c.color;
    }
    return null;
  }
}

/// Deterministic typographic auto-replacements and common typo corrections.
class TextTransforms {
  static const Map<String, String> _typoMap = {
    'teh': 'the',
    'adn': 'and',
    'taht': 'that',
    'recieve': 'receive',
    'seperate': 'separate',
    'occured': 'occurred',
    'definately': 'definitely',
    'wiht': 'with',
    'becuase': 'because',
    'привте': 'привет',
    'спсибо': 'спасибо',
    'пожалуста': 'пожалуйста',
    'сегодян': 'сегодня',
    'заметк': 'заметка',
    'которй': 'который',
  };

  static const List<(String, String)> _immediateTypo = [
    ('...', '…'),
    ('-->', '→'),
    ('->', '→'),
    ('<-', '←'),
    ('=>', '⇒'),
    ('!=', '≠'),
    ('<=', '≤'),
    ('>=', '≥'),
    ('+-', '±'),
    ('(c)', '©'),
    ('(C)', '©'),
    ('(r)', '®'),
    ('(R)', '®'),
    ('(tm)', '™'),
    ('(TM)', '™'),
  ];

  static ({String text, int caret})? apply(
    String text,
    int caret, {
    required bool typography,
    required bool autoCorrect,
    required bool ru,
  }) {
    if (caret <= 0 || caret > text.length) return null;
    final prefix = text.substring(0, caret);
    final suffix = text.substring(caret);

    if (typography) {
      // Trigger "-- " -> "— " on space
      if (prefix.endsWith('-- ')) {
        final nextPrefix = '${prefix.substring(0, prefix.length - 3)}— ';
        return (text: nextPrefix + suffix, caret: nextPrefix.length);
      }
      for (final pair in _immediateTypo) {
        if (prefix.endsWith(pair.$1)) {
          final nextPrefix =
              prefix.substring(0, prefix.length - pair.$1.length) + pair.$2;
          return (text: nextPrefix + suffix, caret: nextPrefix.length);
        }
      }
      // Smart quotes on typing closing "
      if (prefix.endsWith('"') && prefix.length >= 2) {
        final open = ru ? '«' : '“';
        final close = ru ? '»' : '”';
        final beforeQuote = prefix.substring(0, prefix.length - 1);
        final lastOpen = beforeQuote.lastIndexOf(open);
        final lastRaw = beforeQuote.lastIndexOf('"');
        if (lastOpen > lastRaw && !beforeQuote.endsWith(' ')) {
          final nextPrefix = '$beforeQuote$close';
          return (text: nextPrefix + suffix, caret: nextPrefix.length);
        }
        if (beforeQuote.isEmpty ||
            beforeQuote.endsWith(' ') ||
            beforeQuote.endsWith('\n') ||
            beforeQuote.endsWith('(')) {
          final nextPrefix = '$beforeQuote$open';
          return (text: nextPrefix + suffix, caret: nextPrefix.length);
        }
      }
    }

    if (autoCorrect && prefix.endsWith(' ')) {
      final withoutSpace = prefix.substring(0, prefix.length - 1);
      final match = RegExp(r'([\p{L}]+)$', unicode: true).firstMatch(withoutSpace);
      if (match != null) {
        final word = match.group(1)!;
        final lower = word.toLowerCase();
        final replacement = _typoMap[lower];
        if (replacement != null) {
          final cased = word[0] == word[0].toUpperCase() &&
                  word[0] != word[0].toLowerCase()
              ? '${replacement[0].toUpperCase()}${replacement.substring(1)}'
              : replacement;
          final nextPrefix =
              '${withoutSpace.substring(0, match.start)}$cased ';
          return (text: nextPrefix + suffix, caret: nextPrefix.length);
        }
      }
    }
    return null;
  }
}

/// Internal rich clipboard + HTML fragment converter for Paste with Formatting.
class RichClipboard {
  static String? _lastPlain;
  static List<Map<String, dynamic>> _lastMarks = const [];

  static void store(String plain, List<Map<String, dynamic>> marks) {
    _lastPlain = plain;
    _lastMarks = marks.map((m) => Map<String, dynamic>.from(m)).toList();
  }

  static List<Map<String, dynamic>>? matchStored(String plain) {
    if (_lastPlain == plain && _lastMarks.isNotEmpty) {
      return _lastMarks.map((m) => Map<String, dynamic>.from(m)).toList();
    }
    return null;
  }

  static String toHtml(String text, List<Map<String, dynamic>> marks) {
    final cuts = <int>{0, text.length};
    for (final m in marks) {
      cuts.add((m['a'] as int).clamp(0, text.length));
      cuts.add((m['b'] as int).clamp(0, text.length));
    }
    final sorted = cuts.toList()..sort();
    final buf = StringBuffer();
    for (int i = 0; i < sorted.length - 1; i++) {
      final a = sorted[i];
      final b = sorted[i + 1];
      var chunk = text
          .substring(a, b)
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;')
          .replaceAll('\n', '<br>');
      final active = marks
          .where((m) => (m['a'] as int) <= a && a < (m['b'] as int))
          .map((m) => m['s'] as String)
          .toSet();
      if (active.contains('mono')) chunk = '<code>$chunk</code>';
      if (active.contains('bold')) chunk = '<b>$chunk</b>';
      if (active.contains('italic')) chunk = '<i>$chunk</i>';
      if (active.contains('underline')) chunk = '<u>$chunk</u>';
      if (active.contains('strike')) chunk = '<s>$chunk</s>';
      for (final s in active) {
        if (s == 'highlight' || s.startsWith('hl:')) {
          chunk = '<mark data-hl="$s">$chunk</mark>';
          break;
        }
      }
      buf.write(chunk);
    }
    return buf.toString();
  }

  static ({String text, List<Map<String, dynamic>> marks}) parseHtml(
    String rawHtml,
  ) {
    // Strip Windows CF_HTML header if present.
    var html = rawHtml;
    final fragStart = html.indexOf('<!--StartFragment-->');
    final fragEnd = html.indexOf('<!--EndFragment-->');
    if (fragStart >= 0 && fragEnd > fragStart) {
      html = html.substring(fragStart + '<!--StartFragment-->'.length, fragEnd);
    } else {
      final bodyMatch = RegExp(
        r'<body[^>]*>([\s\S]*?)</body>',
        caseSensitive: false,
      ).firstMatch(html);
      if (bodyMatch != null) html = bodyMatch.group(1)!;
    }

    final textBuf = StringBuffer();
    final marks = <Map<String, dynamic>>[];
    final stack = <(String tag, String style, int start)>[];
    final tokenRe = RegExp(r'<[^>]+>|[^<]+');

    for (final m in tokenRe.allMatches(html)) {
      final tok = m.group(0)!;
      if (!tok.startsWith('<')) {
        textBuf.write(
          tok
              .replaceAll('&nbsp;', ' ')
              .replaceAll('&lt;', '<')
              .replaceAll('&gt;', '>')
              .replaceAll('&quot;', '"')
              .replaceAll('&amp;', '&'),
        );
        continue;
      }
      final lower = tok.toLowerCase();
      if (lower.startsWith('<br') || lower == '</p>' || lower == '</div>') {
        if (textBuf.isNotEmpty && !textBuf.toString().endsWith('\n')) {
          textBuf.write('\n');
        }
        continue;
      }
      if (lower.startsWith('</')) {
        final tag = RegExp(r'</([a-z0-9]+)').firstMatch(lower)?.group(1);
        if (tag != null) {
          for (int i = stack.length - 1; i >= 0; i--) {
            if (stack[i].$1 == tag) {
              final popped = stack.removeAt(i);
              if (textBuf.length > popped.$3) {
                marks.add({
                  'a': popped.$3,
                  'b': textBuf.length,
                  's': popped.$2,
                });
              }
              break;
            }
          }
        }
        continue;
      }
      final tag = RegExp(r'<([a-z0-9]+)').firstMatch(lower)?.group(1);
      if (tag == null) continue;
      String? style = switch (tag) {
        'b' || 'strong' => 'bold',
        'i' || 'em' => 'italic',
        'u' => 'underline',
        's' || 'del' || 'strike' => 'strike',
        'code' || 'pre' => 'mono',
        'h1' => 'title',
        'h2' => 'heading',
        'h3' => 'subheading',
        'mark' =>
          RegExp(r'data-hl="([^"]+)"').firstMatch(tok)?.group(1) ?? 'hl:orange',
        _ => null,
      };
      if (style != null) {
        stack.add((tag, style, textBuf.length));
      }
    }
    return (text: textBuf.toString().trimRight(), marks: marks);
  }
}

/// Computes collapsible section hierarchy for headings and subheadings.
class SectionTree {
  /// Returns 0 for Title, 1 for Heading, 2 for Subheading, 99 for content blocks.
  static int levelOf(Map<String, dynamic> block) {
    if (block['type'] != 'text') return 99;
    final marks = block['marks'] as List? ?? const [];
    bool hasHeading = false;
    bool hasSubheading = false;
    bool hasTitle = false;
    for (final m in marks) {
      final s = m['s'];
      if (s == 'title') hasTitle = true;
      if (s == 'heading') hasHeading = true;
      if (s == 'subheading') hasSubheading = true;
    }
    if (hasTitle) return 0;
    if (hasHeading) return 1;
    if (hasSubheading) return 2;
    return 99;
  }

  static bool isCollapsible(Map<String, dynamic> block) {
    final lvl = levelOf(block);
    return lvl == 1 || lvl == 2;
  }

  /// Exclusive index where the section starting at [headerIndex] ends.
  static int sectionEnd(List<Map<String, dynamic>> blocks, int headerIndex) {
    final headerLvl = levelOf(blocks[headerIndex]);
    if (headerLvl != 1 && headerLvl != 2) return headerIndex + 1;
    for (int i = headerIndex + 1; i < blocks.length; i++) {
      final lvl = levelOf(blocks[i]);
      if (lvl <= headerLvl) return i;
    }
    return blocks.length;
  }

  static ({Set<String> hiddenIds, Map<String, int> hiddenCounts}) compute(
    List<Map<String, dynamic>> blocks,
  ) {
    final hiddenIds = <String>{};
    final hiddenCounts = <String, int>{};

    // Track active collapsed ancestor levels.
    int? collapsedAtLevel;
    for (int i = 0; i < blocks.length; i++) {
      final b = blocks[i];
      final id = b['id'] as String;
      final lvl = levelOf(b);

      if (collapsedAtLevel != null && lvl <= collapsedAtLevel) {
        collapsedAtLevel = null;
      }

      if (collapsedAtLevel != null) {
        hiddenIds.add(id);
        continue;
      }

      if ((lvl == 1 || lvl == 2) && b['collapsed'] == true) {
        final end = sectionEnd(blocks, i);
        hiddenCounts[id] = (end - i - 1).clamp(0, blocks.length);
        collapsedAtLevel = lvl;
      }
    }
    return (hiddenIds: hiddenIds, hiddenCounts: hiddenCounts);
  }
}
