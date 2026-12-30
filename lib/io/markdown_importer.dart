import '../editor/link_utils.dart';
import '../editor/table_clipboard.dart';
import '../models.dart';

/// Result of importing a Markdown document into MANGOnotes' native block model.
class ImportedMarkdownNote {
  final String title;
  final String tags;
  final List<Map<String, dynamic>> blocks;

  const ImportedMarkdownNote({
    required this.title,
    required this.tags,
    required this.blocks,
  });
}

/// Converts standard + GitHub-Flavored Markdown into native MANGOnotes blocks
/// (dividers, headings/subheadings, checklists, nested lists, blockquotes,
/// GFM tables, code blocks, inline styles, links, and frontmatter tags/title).
class MarkdownImporter {
  static final RegExp _hrRe = RegExp(
    r'^\s*(?:(?:\*\s*){3,}|(?:-\s*){3,}|(?:_\s*){3,})\s*$',
  );
  static final RegExp _headingRe = RegExp(r'^(#{1,6})\s+(.+?)\s*#*$');
  static final RegExp _checkRe = RegExp(r'^([ \t]*)[-*+]\s+\[([ xX])\]\s*(.*)$');
  static final RegExp _bulletRe = RegExp(r'^([ \t]*)[*+]\s+(.*)$');
  static final RegExp _dashRe = RegExp(r'^([ \t]*)-\s+(.*)$');
  static final RegExp _numberRe = RegExp(r'^([ \t]*)\d+[.)]\s+(.*)$');
  static final RegExp _quoteRe = RegExp(r'^>\s?(.*)$');
  static final RegExp _fenceRe = RegExp(r'^\s*(`{3,}|~{3,})');
  static final RegExp _possibleTableDivider = RegExp(r'^[-:| \t]+$');

  static bool _looksLikeTableStart(List<String> lines, int i) =>
      i + 1 < lines.length &&
      lines[i].contains('|') &&
      lines[i + 1].contains('|') &&
      lines[i + 1].contains('-') &&
      _possibleTableDivider.hasMatch(lines[i + 1]);

  /// Returns a native fragment only if the clipboard actually contains Markdown.
  /// Unlike file imports, paste never consumes a heading or frontmatter as
  /// metadata for an existing note.
  static List<Map<String, dynamic>>? parseClipboard(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (normalized.trim().isEmpty) return null;
    final tsv = parseTsvTable(raw);
    if (tsv != null) return [tsv.toBlock(id: uid())];
    final lines = normalized.split('\n');
    // Reject a malformed/oversize table as a whole clipboard fragment rather
    // than interpreting selected parts as Markdown and losing cell boundaries.
    // Fenced code is literal and excluded from structural table detection.
    var validTable = false;
    String? fence;
    for (var i = 0; i < lines.length; i++) {
      final match = _fenceRe.firstMatch(lines[i]);
      if (match != null) {
        final marker = match.group(1)![0];
        if (fence == null) {
          fence = marker;
        } else if (fence == marker) {
          fence = null;
        }
        continue;
      }
      if (fence != null || !_looksLikeTableStart(lines, i)) continue;
      final table = parseMarkdownTableAt(lines, i);
      if (table == null) return null;
      validTable = true;
      i += table.consumed - 1;
    }
    final hasBlockSyntax = validTable || lines.any((line) {
      final trimmed = line.trim();
      return _headingRe.hasMatch(trimmed) ||
          _checkRe.hasMatch(line) ||
          _bulletRe.hasMatch(line) ||
          _dashRe.hasMatch(line) ||
          _numberRe.hasMatch(line) ||
          _hrRe.hasMatch(line) ||
          _fenceRe.hasMatch(line) ||
          _quoteRe.hasMatch(trimmed);
    });
    if (!hasBlockSyntax && !_inlineTokenRe.hasMatch(normalized)) return null;
    return parse(normalized, asFragment: true).blocks;
  }

  static ImportedMarkdownNote parse(
    String raw, {
    String fallbackTitle = '',
    bool asFragment = false,
  }) {
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    int i = 0;

    String title = fallbackTitle.trim();
    final tagSet = <String>{};

    // 1. Optional YAML frontmatter (`--- ... ---` at top of file)
    if (!asFragment && lines.length >= 3 && lines.first.trim() == '---') {
      int endFm = -1;
      for (int j = 1; j < lines.length && j <= 40; j++) {
        if (lines[j].trim() == '---' || lines[j].trim() == '...') {
          endFm = j;
          break;
        }
      }
      if (endFm > 0) {
        for (int j = 1; j < endFm; j++) {
          final line = lines[j].trim();
          final titleMatch = RegExp(
            r'^title\s*:\s*(.+)$',
            caseSensitive: false,
          ).firstMatch(line);
          if (titleMatch != null) {
            final v = _stripQuotes(titleMatch.group(1)!.trim());
            if (v.isNotEmpty) title = v;
          }
          final tagsMatch = RegExp(
            r'^tags\s*:\s*(.+)$',
            caseSensitive: false,
          ).firstMatch(line);
          if (tagsMatch != null) {
            final rawTags = tagsMatch
                .group(1)!
                .replaceAll('[', '')
                .replaceAll(']', '');
            for (final tok in rawTags.split(RegExp(r'[,\s]+'))) {
              final clean = _stripQuotes(tok.trim()).replaceFirst(RegExp(r'^#+'), '');
              if (clean.isNotEmpty) tagSet.add('#$clean');
            }
          }
        }
        i = endFm + 1;
      }
    }

    final blocks = <Map<String, dynamic>>[];
    bool consumedFirstH1AsTitle = false;

    while (i < lines.length) {
      final line = lines[i];
      final trimmed = line.trim();

      if (trimmed.isEmpty) {
        i++;
        continue;
      }

      // Fenced code block (``` or ~~~)
      final fence = _fenceRe.firstMatch(line);
      if (fence != null) {
        final marker = fence.group(1)![0];
        final codeLines = <String>[];
        i++;
        while (i < lines.length) {
          if (lines[i].trimLeft().startsWith(marker * 3)) {
            i++;
            break;
          }
          codeLines.add(lines[i]);
          i++;
        }
        final codeText = codeLines.join('\n');
        blocks.add({
          'id': uid(),
          'type': 'text',
          'text': codeText,
          'marks': codeText.isEmpty
              ? <Map<String, dynamic>>[]
              : [
                  {'a': 0, 'b': codeText.length, 's': 'mono'},
                ],
        });
        continue;
      }

      // Horizontal rule (--- / *** / ___) -> native divider block
      if (_hrRe.hasMatch(line)) {
        blocks.add({'id': uid(), 'type': 'divider'});
        i++;
        continue;
      }

      // Standard GFM table with strict rectangular header/separator and
      // lossless escaping, using the same native clipboard parser.
      final table = parseMarkdownTableAt(lines, i);
      if (table != null) {
        blocks.add(table.table.toBlock(id: uid()));
        i += table.consumed;
        continue;
      }

      // Headings (# / ## / ### ...)
      final hMatch = _headingRe.firstMatch(trimmed);
      if (hMatch != null) {
        final level = hMatch.group(1)!.length;
        final inline = _parseInline(hMatch.group(2)!);
        if (!asFragment &&
            level == 1 &&
            !consumedFirstH1AsTitle &&
            blocks.isEmpty &&
            (title.isEmpty || title == fallbackTitle.trim())) {
          title = inline.text;
          consumedFirstH1AsTitle = true;
          i++;
          continue;
        }
        final style = asFragment && level == 1
            ? 'title'
            : level <= 2
            ? 'heading'
            : 'subheading';
        final marks = <Map<String, dynamic>>[
          if (inline.text.isNotEmpty)
            {'a': 0, 'b': inline.text.length, 's': style},
          ...inline.marks,
        ];
        blocks.add({
          'id': uid(),
          'type': 'text',
          'text': inline.text,
          'marks': marks,
        });
        i++;
        continue;
      }

      // Blockquotes (`> ...`, coalesced consecutive lines)
      if (_quoteRe.hasMatch(trimmed)) {
        final quoteLines = <String>[];
        while (i < lines.length && _quoteRe.hasMatch(lines[i].trim())) {
          quoteLines.add(_quoteRe.firstMatch(lines[i].trim())!.group(1)!);
          i++;
        }
        final inline = _parseInline(quoteLines.join('\n'));
        blocks.add({
          'id': uid(),
          'type': 'text',
          'quote': true,
          'text': inline.text,
          'marks': inline.marks,
        });
        continue;
      }

      // Checklist item (`- [ ]` / `- [x]`)
      final checkMatch = _checkRe.firstMatch(line);
      if (checkMatch != null) {
        final indent = _indentLevel(checkMatch.group(1)!);
        final done = checkMatch.group(2)!.toLowerCase() == 'x';
        final inline = _parseInline(checkMatch.group(3)!);
        blocks.add({
          'id': uid(),
          'type': 'check',
          'done': done,
          'indent': indent,
          'text': inline.text,
          'marks': inline.marks,
        });
        i++;
        continue;
      }

      // Bullet list (`* ` / `+ `)
      final bulletMatch = _bulletRe.firstMatch(line);
      if (bulletMatch != null) {
        final indent = _indentLevel(bulletMatch.group(1)!);
        final inline = _parseInline(bulletMatch.group(2)!);
        blocks.add({
          'id': uid(),
          'type': 'text',
          'list': 'bullet',
          'indent': indent,
          'text': inline.text,
          'marks': inline.marks,
        });
        i++;
        continue;
      }

      // Dash list (`- `)
      final dashMatch = _dashRe.firstMatch(line);
      if (dashMatch != null) {
        final indent = _indentLevel(dashMatch.group(1)!);
        final inline = _parseInline(dashMatch.group(2)!);
        blocks.add({
          'id': uid(),
          'type': 'text',
          'list': 'dash',
          'indent': indent,
          'text': inline.text,
          'marks': inline.marks,
        });
        i++;
        continue;
      }

      // Numbered list (`1. `)
      final numMatch = _numberRe.firstMatch(line);
      if (numMatch != null) {
        final indent = _indentLevel(numMatch.group(1)!);
        final inline = _parseInline(numMatch.group(2)!);
        blocks.add({
          'id': uid(),
          'type': 'text',
          'list': 'number',
          'indent': indent,
          'text': inline.text,
          'marks': inline.marks,
        });
        i++;
        continue;
      }

      // Regular paragraph (group contiguous plain lines until blank/structural line)
      final paraLines = <String>[line];
      i++;
      while (i < lines.length) {
        final next = lines[i];
        final nextTrim = next.trim();
        if (nextTrim.isEmpty ||
            _hrRe.hasMatch(next) ||
            _headingRe.hasMatch(nextTrim) ||
            _quoteRe.hasMatch(nextTrim) ||
            _fenceRe.hasMatch(next) ||
            _checkRe.hasMatch(next) ||
            _bulletRe.hasMatch(next) ||
            _dashRe.hasMatch(next) ||
            _numberRe.hasMatch(next) ||
            parseMarkdownTableAt(lines, i) != null) {
          break;
        }
        paraLines.add(next);
        i++;
      }
      final inline = _parseInline(paraLines.join('\n'));
      blocks.add({
        'id': uid(),
        'type': 'text',
        'text': inline.text,
        'marks': inline.marks,
      });
    }

    if (blocks.isEmpty) {
      blocks.add({
        'id': uid(),
        'type': 'text',
        'text': '',
        'marks': <Map<String, dynamic>>[],
      });
    }

    return ImportedMarkdownNote(
      title: title,
      tags: tagSet.join(' '),
      blocks: blocks,
    );
  }

  static int _indentLevel(String ws) {
    int spaces = 0;
    for (final code in ws.codeUnits) {
      spaces += code == 9 ? 2 : 1;
    }
    return (spaces ~/ 2).clamp(0, 6);
  }

  static String _stripQuotes(String s) {
    if (s.length >= 2 &&
        ((s.startsWith('"') && s.endsWith('"')) ||
            (s.startsWith("'") && s.endsWith("'")))) {
      return s.substring(1, s.length - 1);
    }
    return s;
  }

  static final RegExp _inlineTokenRe = RegExp(
    r'(?<!\\)\[([^\]]+)\]\(([^)\s]+)\)|(?<!\\)`([^`]+)`|(?<!\\)\*\*([^*]+)\*\*|(?<![\\\p{L}\p{N}_])__([^_]+)__(?![\p{L}\p{N}_])|(?<!\\)~~([^~]+)~~|(?<!\\)==([^=]+)==|(?<!\\)\*([^*\n]+)\*|(?<![\\\p{L}\p{N}_])_([^_\n]+)_(?![\p{L}\p{N}_])',
    unicode: true,
  );

  /// Parses inline Markdown syntax into plain text + MANGOnotes mark ranges.
  static ({String text, List<Map<String, dynamic>> marks}) _parseInline(
    String input,
  ) {
    final buf = StringBuffer();
    final marks = <Map<String, dynamic>>[];
    int pos = 0;

    for (final m in _inlineTokenRe.allMatches(input)) {
      if (m.start > pos) {
        buf.write(input.substring(pos, m.start));
      }
      final start = buf.length;
      if (m.group(1) != null && m.group(2) != null) {
        // [label](url)
        final label = m.group(1)!;
        final url = LinkUtils.normalizeExternalUrl(m.group(2)!);
        buf.write(label);
        if (label.isNotEmpty && url.isNotEmpty) {
          marks.add({
            'a': start,
            'b': buf.length,
            's': 'url:$url',
          });
        }
      } else if (m.group(3) != null) {
        // `code`
        buf.write(m.group(3)!);
        marks.add({'a': start, 'b': buf.length, 's': 'mono'});
      } else if (m.group(4) != null || m.group(5) != null) {
        // **bold** or __bold__
        final inner = _parseInline(m.group(4) ?? m.group(5)!);
        buf.write(inner.text);
        if (inner.text.isNotEmpty) {
          marks.add({'a': start, 'b': buf.length, 's': 'bold'});
          for (final im in inner.marks) {
            marks.add({
              'a': start + (im['a'] as int),
              'b': start + (im['b'] as int),
              's': im['s'],
            });
          }
        }
      } else if (m.group(6) != null) {
        // ~~strike~~
        final inner = _parseInline(m.group(6)!);
        buf.write(inner.text);
        if (inner.text.isNotEmpty) {
          marks.add({'a': start, 'b': buf.length, 's': 'strike'});
          for (final im in inner.marks) {
            marks.add({
              'a': start + (im['a'] as int),
              'b': start + (im['b'] as int),
              's': im['s'],
            });
          }
        }
      } else if (m.group(7) != null) {
        // ==highlight==
        final inner = _parseInline(m.group(7)!);
        buf.write(inner.text);
        if (inner.text.isNotEmpty) {
          marks.add({'a': start, 'b': buf.length, 's': 'hl:orange'});
        }
      } else if (m.group(8) != null || m.group(9) != null) {
        // *italic* or _italic_
        final inner = _parseInline(m.group(8) ?? m.group(9)!);
        buf.write(inner.text);
        if (inner.text.isNotEmpty) {
          marks.add({'a': start, 'b': buf.length, 's': 'italic'});
          for (final im in inner.marks) {
            marks.add({
              'a': start + (im['a'] as int),
              'b': start + (im['b'] as int),
              's': im['s'],
            });
          }
        }
      }
      pos = m.end;
    }
    if (pos < input.length) {
      buf.write(input.substring(pos));
    }
    return (text: buf.toString(), marks: marks);
  }
}
