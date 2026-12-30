import 'dart:typed_data';
import '../editor/list_table_utils.dart';
import '../editor/table_clipboard.dart';
import '../editor/rich_text_utils.dart';
import '../models.dart';
import '../platform.dart';
import 'note_html_export.dart';
import 'note_pdf_export.dart';

enum NoteExportFormat {
  clipboard,
  markdown,
  text,
  html,
  pdf,
}

/// Exports a MANGOnotes [Note] to Clipboard (rich HTML + plain text),
/// Markdown (.md), Plain Text (.txt), standalone HTML (.html), or
/// multi-page A4 PDF (.pdf) with full Cyrillic, formatting, tables, and images.
class NoteExporter {
  static String safeFileStem(Note note) {
    final raw = note.effectiveTitle.trim().isEmpty ? 'Note' : note.effectiveTitle.trim();
    final cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty
        ? 'Note'
        : (cleaned.length > 80 ? cleaned.substring(0, 80).trim() : cleaned);
  }

  /// Copies formatted HTML + clean plain text to the system clipboard.
  static Future<void> copyToClipboard(Note note) async {
    await Native.writeClipboardRich(
      toPlainText(note),
      html: toHtml(note, fragmentOnly: true),
    );
  }

  /// Serializes the note cleanly to GitHub-Flavored Markdown.
  static String toMarkdown(Note note) {
    final buf = StringBuffer();
    if (note.title.trim().isNotEmpty) {
      buf.writeln('# ${note.title.trim()}');
      buf.writeln();
    }
    for (int i = 0; i < note.blocks.length; i++) {
      final b = note.blocks[i];
      switch (b['type']) {
        case 'divider':
          buf.writeln('---');
          buf.writeln();
        case 'check':
          final indent = '  ' * ((b['indent'] as int?) ?? 0);
          final box = b['done'] == true ? '[x]' : '[ ]';
          final text = _inlineToMarkdown(
            (b['text'] as String?) ?? '',
            _marksOf(b),
          );
          buf.writeln('$indent- $box $text');
        case 'table':
          final cells = (b['cells'] as List?) ?? const [];
          if (cells.isNotEmpty) {
            final colCount = (cells.first as List).length;
            final styles = TableUtils.stylesOf(b);
            String delimiter(int c) {
              final alignments = {
                for (int r = 0; r < cells.length; r++)
                  styles[TableUtils.key(r,c)]?['align'] ?? 'left',
              };
              if (alignments.length != 1) return '---';
              return switch (alignments.single) {
                'center' => ':---:',
                'right' => '---:',
                _ => '---',
              };
            }
            for (int r = 0; r < cells.length; r++) {
              final rawRow = cells[r] as List;
              final row = [
                for (int c = 0; c < rawRow.length; c++)
                  encodeMarkdownTableCell(
                    (rawRow[c] ?? '').toString(),
                    bold: styles[TableUtils.key(r,c)]?['bold'] == true,
                    italic: styles[TableUtils.key(r,c)]?['italic'] == true,
                  ),
              ].join(' | ');
              buf.writeln('| $row |');
              if (r == 0) {
                buf.writeln('| ${List.generate(colCount,delimiter).join(' | ')} |');
              }
            }
            buf.writeln();
          }
        case 'link':
          final title = (b['title'] as String?)?.trim();
          final url = (b['url'] as String?)?.trim() ?? '';
          if (url.isNotEmpty) {
            buf.writeln('[${(title != null && title.isNotEmpty) ? title : url}]($url)');
            buf.writeln();
          }
        case 'file':
          final name = (b['name'] as String?) ?? 'attachment';
          final isImg = RegExp(
            r'\.(png|jpe?g|gif|webp|bmp)$',
            caseSensitive: false,
          ).hasMatch(name);
          buf.writeln(isImg ? '![$name]($name)' : '[$name]($name)');
          buf.writeln();
        case 'drawing':
          buf.writeln('_[Drawing]_');
          buf.writeln();
        default:
          final text = (b['text'] as String?) ?? '';
          final marks = _marksOf(b);
          final listType = b['list'] as String?;
          final indent = '  ' * ((b['indent'] as int?) ?? 0);
          final inline = _inlineToMarkdown(text, marks);
          if (b['quote'] == true) {
            for (final line in inline.split('\n')) {
              buf.writeln('> $line');
            }
            buf.writeln();
          } else if (listType != null) {
            final prefix = switch (listType) {
              'number' => '${ListUtils.numberFor(note.blocks, i)}. ',
              'dash' => '- ',
              _ => '* ',
            };
            buf.writeln('$indent$prefix$inline');
          } else {
            final level = SectionTree.levelOf(b);
            if (level == 0) {
              buf.writeln('# $inline');
            } else if (level == 1) {
              buf.writeln('## $inline');
            } else if (level == 2) {
              buf.writeln('### $inline');
            } else if (_isFullBlockStyle(text, marks, 'mono') && text.contains('\n')) {
              buf.writeln('```');
              buf.writeln(text);
              buf.writeln('```');
            } else {
              buf.writeln(inline);
            }
            buf.writeln();
          }
      }
    }
    if (note.tags.trim().isNotEmpty) {
      buf.writeln(note.tags.trim());
    }
    return buf.toString().trimRight();
  }

  /// Serializes the note to readable formatted plain text.
  static String toPlainText(Note note) {
    final buf = StringBuffer();
    if (note.title.trim().isNotEmpty) {
      buf.writeln(note.title.trim());
      buf.writeln('=' * note.title.trim().length.clamp(4, 48));
      buf.writeln();
    }
    for (int i = 0; i < note.blocks.length; i++) {
      final b = note.blocks[i];
      switch (b['type']) {
        case 'divider':
          buf.writeln('----------------------------------------');
        case 'check':
          final indent = '  ' * ((b['indent'] as int?) ?? 0);
          final box = b['done'] == true ? '[x]' : '[ ]';
          buf.writeln('$indent$box ${b['text'] ?? ''}');
        case 'table':
          final cells = (b['cells'] as List?) ?? const [];
          if (cells.isNotEmpty) buf.writeln(TableUtils.exportTsv(TableUtils.cellsOf(b)));
          buf.writeln();
        case 'link':
          final title = (b['title'] as String?)?.trim() ?? '';
          final url = (b['url'] as String?)?.trim() ?? '';
          buf.writeln(title.isNotEmpty && title != url ? '$title ($url)' : url);
        case 'file':
          buf.writeln('[File: ${b['name'] ?? 'attachment'}]');
        case 'drawing':
          buf.writeln('[Drawing]');
        default:
          final text = (b['text'] as String?) ?? '';
          final listType = b['list'] as String?;
          final indent = '  ' * ((b['indent'] as int?) ?? 0);
          if (b['quote'] == true) {
            for (final line in text.split('\n')) {
              buf.writeln('  | $line');
            }
          } else if (listType != null) {
            final prefix = switch (listType) {
              'number' => '${ListUtils.numberFor(note.blocks, i)}. ',
              'dash' => '— ',
              _ => '• ',
            };
            buf.writeln('$indent$prefix$text');
          } else {
            buf.writeln(text);
          }
      }
    }
    if (note.tags.trim().isNotEmpty) {
      buf.writeln();
      buf.writeln(note.tags.trim());
    }
    return buf.toString().trimRight();
  }

  /// Serializes the note to a standalone styled HTML5 document (or fragment for clipboard).
  static String toHtml(Note note, {bool fragmentOnly = false}) =>
      NoteHtmlExport.toHtml(note, fragmentOnly: fragmentOnly);

  /// Creates a multi-page A4 PDF with real Unicode text and URI annotations.
  static Future<Uint8List> toPdfBytes(Note note) =>
      NotePdfExport.toPdfBytes(note);

  static List<Map<String, dynamic>> _marksOf(Map<String, dynamic> b) =>
      (b['marks'] as List? ?? const [])
          .map((m) => Map<String, dynamic>.from(m as Map))
          .toList();

  static bool _isFullBlockStyle(
    String text,
    List<Map<String, dynamic>> marks,
    String style,
  ) =>
      text.isNotEmpty &&
      marks.any(
        (m) =>
            m['s'] == style &&
            ((m['a'] as num?)?.toInt() ?? 0) <= 0 &&
            ((m['b'] as num?)?.toInt() ?? 0) >= text.length,
      );

  static String _inlineToMarkdown(
    String text,
    List<Map<String, dynamic>> marks,
  ) {
    if (text.isEmpty || marks.isEmpty) return text;
    final cuts = <int>{0, text.length};
    for (final m in marks) {
      final a = ((m['a'] as num?)?.toInt() ?? 0).clamp(0, text.length);
      final b = ((m['b'] as num?)?.toInt() ?? 0).clamp(0, text.length);
      if (b > a) {
        cuts.add(a);
        cuts.add(b);
      }
    }
    final sorted = cuts.toList()..sort();
    final buf = StringBuffer();
    for (int i = 0; i < sorted.length - 1; i++) {
      final a = sorted[i];
      final b = sorted[i + 1];
      var chunk = text.substring(a, b);
      final active = marks
          .where(
            (m) =>
                ((m['a'] as num?)?.toInt() ?? 0) <= a &&
                b <= ((m['b'] as num?)?.toInt() ?? 0),
          )
          .map((m) => m['s'] as String? ?? '')
          .toSet();
      final urlMark = active.where((s) => s.startsWith('url:')).firstOrNull;
      if (active.contains('mono') && !_isFullBlockStyle(text, marks, 'mono')) {
        chunk = '`$chunk`';
      }
      if (active.contains('bold')) chunk = '**$chunk**';
      if (active.contains('italic')) chunk = '*$chunk*';
      if (active.contains('strike')) chunk = '~~$chunk~~';
      if (urlMark != null) {
        final url = urlMark.substring(4);
        chunk = '[$chunk]($url)';
      }
      buf.write(chunk);
    }
    return buf.toString();
  }

}
