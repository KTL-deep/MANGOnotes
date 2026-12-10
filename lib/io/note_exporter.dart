import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../data/attachment_store.dart';
import '../editor/link_utils.dart';
import '../editor/list_table_utils.dart';
import '../editor/rich_text_utils.dart';
import '../models.dart';
import '../platform.dart';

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
            for (int r = 0; r < cells.length; r++) {
              final row = (cells[r] as List)
                  .map((c) => c.toString().replaceAll('|', '\\|').replaceAll('\n', '<br>'))
                  .join(' | ');
              buf.writeln('| $row |');
              if (r == 0) {
                buf.writeln('| ${List.filled(colCount, '---').join(' | ')} |');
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
          for (final row in cells) {
            buf.writeln((row as List).map((c) => c.toString()).join('\t'));
          }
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
  static String toHtml(Note note, {bool fragmentOnly = false}) {
    final body = StringBuffer();
    if (note.title.trim().isNotEmpty) {
      body.writeln('<h1>${_escHtml(note.title.trim())}</h1>');
    }
    for (int i = 0; i < note.blocks.length; i++) {
      final b = note.blocks[i];
      switch (b['type']) {
        case 'divider':
          body.writeln('<hr/>');
        case 'check':
          final done = b['done'] == true;
          final indent = ((b['indent'] as int?) ?? 0) * 20;
          final inner = _inlineToHtml((b['text'] as String?) ?? '', _marksOf(b));
          body.writeln(
            '<div class="check${done ? ' done' : ''}" style="margin-left:${indent}px">'
            '${done ? '☑' : '☐'} $inner</div>',
          );
        case 'table':
          final cells = (b['cells'] as List?) ?? const [];
          if (cells.isNotEmpty) {
            body.writeln('<table>');
            for (int r = 0; r < cells.length; r++) {
              body.writeln('<tr>');
              final tag = r == 0 ? 'th' : 'td';
              for (final cell in cells[r] as List) {
                body.writeln(
                  '<$tag>${_escHtml(cell.toString()).replaceAll('\n', '<br/>')}</$tag>',
                );
              }
              body.writeln('</tr>');
            }
            body.writeln('</table>');
          }
        case 'link':
          final url = (b['url'] as String?) ?? '';
          final title = (b['title'] as String?)?.trim();
          final desc = (b['description'] as String?)?.trim() ?? '';
          body.writeln(
            '<div class="link-card"><a href="${_escHtml(url)}">${_escHtml((title != null && title.isNotEmpty) ? title : url)}</a>'
            '${desc.isNotEmpty ? '<div class="desc">${_escHtml(desc)}</div>' : ''}</div>',
          );
        case 'file':
          final name = (b['name'] as String?) ?? 'attachment';
          final data = b['data'] as String?;
          final isImg = RegExp(
            r'\.(png|jpe?g|gif|webp|bmp)$',
            caseSensitive: false,
          ).hasMatch(name);
          if (isImg && data != null && data.isNotEmpty) {
            final mime = AttachmentStore.guessMime(name);
            body.writeln(
              '<p><img src="data:$mime;base64,$data" alt="${_escHtml(name)}"/></p>',
            );
          } else {
            body.writeln('<p class="file-chip">📎 ${_escHtml(name)}</p>');
          }
        case 'drawing':
          body.writeln('<p class="muted">[Drawing]</p>');
        default:
          final text = (b['text'] as String?) ?? '';
          final marks = _marksOf(b);
          final inner = _inlineToHtml(text, marks);
          final listType = b['list'] as String?;
          final indent = ((b['indent'] as int?) ?? 0) * 20;
          if (b['quote'] == true) {
            body.writeln('<blockquote>$inner</blockquote>');
          } else if (listType != null) {
            final marker = switch (listType) {
              'number' => '${ListUtils.numberFor(note.blocks, i)}.',
              'dash' => '—',
              _ => '•',
            };
            body.writeln(
              '<div class="list-item" style="margin-left:${indent}px"><span class="marker">$marker</span> $inner</div>',
            );
          } else {
            final level = SectionTree.levelOf(b);
            if (level == 0 || level == 1) {
              body.writeln('<h2>$inner</h2>');
            } else if (level == 2) {
              body.writeln('<h3>$inner</h3>');
            } else {
              body.writeln('<p>$inner</p>');
            }
          }
      }
    }
    if (note.tags.trim().isNotEmpty) {
      body.writeln('<div class="tags">${_escHtml(note.tags.trim())}</div>');
    }
    if (fragmentOnly) return body.toString();

    final title = _escHtml(note.effectiveTitle.isEmpty ? 'Note' : note.effectiveTitle);
    return '''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>$title</title>
<style>
  body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; max-width: 760px; margin: 40px auto; padding: 0 24px; color: #18181b; background: #ffffff; line-height: 1.6; font-size: 16px; }
  h1 { font-size: 28px; margin: 0 0 18px; letter-spacing: -0.02em; }
  h2 { font-size: 22px; margin: 22px 0 10px; }
  h3 { font-size: 18px; margin: 18px 0 8px; }
  p { margin: 8px 0; }
  blockquote { margin: 12px 0; padding: 10px 16px; border-left: 3.5px solid #c79600; background: #f5f5f7; border-radius: 10px; font-style: italic; }
  hr { border: 0; border-top: 1px solid #dcdce2; margin: 18px 0; }
  table { border-collapse: collapse; width: 100%; margin: 14px 0; border-radius: 10px; overflow: hidden; }
  th, td { border: 1px solid #dcdce2; padding: 8px 12px; text-align: left; }
  th { background: #f5f5f7; font-weight: 600; }
  img { max-width: 100%; border-radius: 12px; display: block; margin: 12px 0; }
  code { font-family: Consolas, ui-monospace, monospace; background: #f1f1f5; padding: 2px 6px; border-radius: 6px; font-size: 0.92em; }
  mark { background: #fde68a; padding: 1px 4px; border-radius: 4px; }
  .check { margin: 5px 0; }
  .check.done { color: #6b6b72; text-decoration: line-through; }
  .list-item { margin: 4px 0; }
  .marker { color: #6b6b72; margin-right: 6px; }
  .link-card { border: 1px solid #dcdce2; border-radius: 12px; padding: 10px 14px; margin: 10px 0; }
  .link-card .desc { font-size: 13px; color: #6b6b72; margin-top: 4px; }
  .tags { margin-top: 24px; color: #0284c7; font-size: 13px; font-weight: 600; }
  .muted { color: #6b6b72; font-style: italic; }
</style>
</head>
<body>
${body.toString()}
</body>
</html>''';
  }

  /// Renders the note into crisp multi-page A4 PDF bytes (PDF 1.4 with FlateDecode RGB pages).
  /// Uses Flutter's native text shaper so Cyrillic, emoji, formatting, tables,
  /// checklists, highlights, and images render identically on Windows and Android.
  static Future<Uint8List> toPdfBytes(Note note) async {
    // A4 points: 595.28 x 841.89. Render at 1.6x (~115 DPI) for sharp text & compact file size.
    const double pagePtW = 595.28;
    const double pagePtH = 841.89;
    const double scale = 1.6;
    final int pxW = (pagePtW * scale).round();
    final int pxH = (pagePtH * scale).round();
    const double margin = 44.0;
    final double contentW = pagePtW - margin * 2;
    final double maxY = pagePtH - margin;

    // Pre-decode any image blocks so we can paint them cleanly onto PDF pages.
    final decodedImages = <String, ui.Image>{};
    for (final b in note.blocks) {
      if (b['type'] == 'file' &&
          b['data'] is String &&
          (b['data'] as String).isNotEmpty &&
          RegExp(
            r'\.(png|jpe?g|gif|webp|bmp)$',
            caseSensitive: false,
          ).hasMatch((b['name'] as String?) ?? '')) {
        try {
          final bytes = base64Decode(b['data'] as String);
          final codec = await ui.instantiateImageCodec(bytes);
          final frame = await codec.getNextFrame();
          decodedImages[b['id'] as String] = frame.image;
        } catch (_) {}
      }
    }

    final pageImages = <Uint8List>[];
    ui.PictureRecorder? recorder;
    Canvas? canvas;
    double cursorY = margin;

    void startPage() {
      recorder = ui.PictureRecorder();
      canvas = Canvas(recorder!, Rect.fromLTWH(0, 0, pxW.toDouble(), pxH.toDouble()));
      canvas!.scale(scale, scale);
      canvas!.drawRect(
        const Rect.fromLTWH(0, 0, pagePtW, pagePtH),
        Paint()..color = const Color(0xffffffff),
      );
      cursorY = margin;
    }

    Future<void> finishPage() async {
      if (recorder == null) return;
      final picture = recorder!.endRecording();
      final img = await picture.toImage(pxW, pxH);
      final rgba = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      picture.dispose();
      if (rgba != null) {
        final raw = rgba.buffer.asUint8List();
        final rgb = Uint8List(pxW * pxH * 3);
        int o = 0;
        for (int i = 0; i < raw.length; i += 4) {
          rgb[o++] = raw[i];
          rgb[o++] = raw[i + 1];
          rgb[o++] = raw[i + 2];
        }
        pageImages.add(Uint8List.fromList(zlib.encode(rgb)));
      }
      recorder = null;
      canvas = null;
    }

    Future<void> ensureSpace(double needed) async {
      if (cursorY + needed > maxY && cursorY > margin + 2) {
        await finishPage();
        startPage();
      }
    }

    startPage();

    // Title
    if (note.title.trim().isNotEmpty) {
      final tp = TextPainter(
        text: TextSpan(
          text: note.title.trim(),
          style: const TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: Color(0xff18181b),
            height: 1.25,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: contentW);
      tp.paint(canvas!, Offset(margin, cursorY));
      cursorY += tp.height + 14;
    }

    for (int bi = 0; bi < note.blocks.length; bi++) {
      final b = note.blocks[bi];
      switch (b['type']) {
        case 'divider':
          await ensureSpace(16);
          canvas!.drawLine(
            Offset(margin, cursorY + 7),
            Offset(margin + contentW, cursorY + 7),
            Paint()
              ..color = const Color(0xffd4d4dc)
              ..strokeWidth = 1.0,
          );
          cursorY += 16;
        case 'table':
          final cells = (b['cells'] as List?) ?? const [];
          if (cells.isNotEmpty) {
            final cols = (cells.first as List).length.clamp(1, 12);
            final colW = contentW / cols;
            for (int r = 0; r < cells.length; r++) {
              final row = cells[r] as List;
              final painters = <TextPainter>[];
              double rowH = 22;
              for (int c = 0; c < cols; c++) {
                final txt = c < row.length ? row[c].toString() : '';
                final tp = TextPainter(
                  text: TextSpan(
                    text: txt,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: r == 0 ? FontWeight.w600 : FontWeight.w400,
                      color: const Color(0xff18181b),
                      height: 1.35,
                    ),
                  ),
                  textDirection: TextDirection.ltr,
                )..layout(maxWidth: (colW - 10).clamp(20, contentW));
                painters.add(tp);
                if (tp.height + 10 > rowH) rowH = tp.height + 10;
              }
              await ensureSpace(rowH + 4);
              for (int c = 0; c < cols; c++) {
                final rect = Rect.fromLTWH(margin + c * colW, cursorY, colW, rowH);
                if (r == 0) {
                  canvas!.drawRect(rect, Paint()..color = const Color(0xfff4f4f7));
                }
                canvas!.drawRect(
                  rect,
                  Paint()
                    ..color = const Color(0xffd4d4dc)
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = 0.7,
                );
                painters[c].paint(canvas!, Offset(rect.left + 5, rect.top + 5));
              }
              cursorY += rowH;
            }
            cursorY += 10;
          }
        case 'file':
          final img = decodedImages[b['id']];
          if (img != null) {
            final aspect = img.width / img.height.clamp(1, 100000);
            double drawW = contentW;
            double drawH = drawW / aspect;
            if (drawH > 280) {
              drawH = 280;
              drawW = drawH * aspect;
            }
            await ensureSpace(drawH + 12);
            final dst = Rect.fromLTWH(margin, cursorY, drawW, drawH);
            canvas!.save();
            canvas!.clipRRect(RRect.fromRectAndRadius(dst, const Radius.circular(8)));
            canvas!.drawImageRect(
              img,
              Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
              dst,
              Paint()..filterQuality = FilterQuality.medium,
            );
            canvas!.restore();
            cursorY += drawH + 10;
          } else {
            final tp = TextPainter(
              text: TextSpan(
                text: 'Attachment: ${b['name'] ?? 'file'}',
                style: const TextStyle(fontSize: 11, color: Color(0xff52525b)),
              ),
              textDirection: TextDirection.ltr,
            )..layout(maxWidth: contentW);
            await ensureSpace(tp.height + 8);
            tp.paint(canvas!, Offset(margin, cursorY));
            cursorY += tp.height + 8;
          }
        case 'link':
          final label = (b['title'] as String?)?.trim().isNotEmpty == true
              ? b['title'] as String
              : (b['url'] as String? ?? '');
          final url = (b['url'] as String?) ?? '';
          final tp = TextPainter(
            text: TextSpan(
              children: [
                TextSpan(
                  text: label,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: Color(0xff1d5fd6),
                  ),
                ),
                if (url.isNotEmpty && url != label)
                  TextSpan(
                    text: '\n$url',
                    style: const TextStyle(fontSize: 9.5, color: Color(0xff6b6b72)),
                  ),
              ],
            ),
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: contentW - 18);
          await ensureSpace(tp.height + 16);
          final cardRect = Rect.fromLTWH(margin, cursorY, contentW, tp.height + 12);
          canvas!.drawRRect(
            RRect.fromRectAndRadius(cardRect, const Radius.circular(8)),
            Paint()
              ..color = const Color(0xffd4d4dc)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.8,
          );
          tp.paint(canvas!, Offset(margin + 9, cursorY + 6));
          cursorY += tp.height + 20;
        case 'drawing':
          final strokes = (b['strokes'] as List?) ?? const [];
          if (strokes.isNotEmpty) {
            const drawH = 140.0;
            await ensureSpace(drawH + 12);
            final rect = Rect.fromLTWH(margin, cursorY, contentW, drawH);
            canvas!.drawRRect(
              RRect.fromRectAndRadius(rect, const Radius.circular(8)),
              Paint()
                ..color = const Color(0xffe4e4ea)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 0.8,
            );
            canvas!.save();
            canvas!.clipRRect(RRect.fromRectAndRadius(rect, const Radius.circular(8)));
            canvas!.translate(margin, cursorY);
            for (final s in strokes) {
              final pts = (s['points'] as List?) ?? const [];
              if (pts.length < 2) continue;
              final p = Path()..moveTo((pts[0][0] as num).toDouble(), (pts[0][1] as num).toDouble());
              for (int k = 1; k < pts.length; k++) {
                p.lineTo((pts[k][0] as num).toDouble(), (pts[k][1] as num).toDouble());
              }
              canvas!.drawPath(
                p,
                Paint()
                  ..color = Color((s['color'] as num?)?.toInt() ?? 0xff18181b)
                  ..strokeWidth = ((s['width'] as num?)?.toDouble() ?? 2.0)
                  ..style = PaintingStyle.stroke
                  ..strokeCap = StrokeCap.round
                  ..strokeJoin = StrokeJoin.round,
              );
            }
            canvas!.restore();
            cursorY += drawH + 10;
          }
        default:
          final text = (b['text'] as String?) ?? '';
          final marks = _marksOf(b);
          final isCheck = b['type'] == 'check';
          final isDone = b['done'] == true;
          final isQuote = b['quote'] == true;
          final listType = b['list'] as String?;
          final indentPx = ((b['indent'] as int?) ?? 0) * 16.0;
          final prefix = isCheck
              ? (isDone ? '☑ ' : '☐ ')
              : listType == 'number'
              ? '${ListUtils.numberFor(note.blocks, bi)}. '
              : listType == 'dash'
              ? '— '
              : listType == 'bullet'
              ? '• '
              : '';
          final leftPad = indentPx + (isQuote ? 14.0 : 0.0);
          final span = _buildPdfTextSpan(
            text: text,
            marks: marks,
            prefix: prefix,
            done: isDone,
            quote: isQuote,
          );
          final tp = TextPainter(
            text: span,
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: (contentW - leftPad).clamp(80, contentW));
          await ensureSpace(tp.height + 10);
          if (isQuote) {
            final qRect = Rect.fromLTWH(
              margin,
              cursorY - 2,
              contentW,
              tp.height + 8,
            );
            canvas!.drawRRect(
              RRect.fromRectAndRadius(qRect, const Radius.circular(6)),
              Paint()..color = const Color(0xfff5f5f7),
            );
            canvas!.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(margin, cursorY - 2, 3, tp.height + 8),
                const Radius.circular(2),
              ),
              Paint()..color = const Color(0xffc79600),
            );
          }
          tp.paint(canvas!, Offset(margin + leftPad, cursorY + (isQuote ? 2 : 0)));
          cursorY += tp.height + (isQuote ? 14 : (isCheck || listType != null ? 4 : 8));
      }
    }

    if (note.tags.trim().isNotEmpty) {
      final tp = TextPainter(
        text: TextSpan(
          text: note.tags.trim(),
          style: const TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: Color(0xff0284c7),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: contentW);
      await ensureSpace(tp.height + 14);
      tp.paint(canvas!, Offset(margin, cursorY + 8));
    }

    await finishPage();
    for (final img in decodedImages.values) {
      img.dispose();
    }

    return _assemblePdf14(
      compressedRgbPages: pageImages,
      pixelWidth: pxW,
      pixelHeight: pxH,
      pagePtWidth: pagePtW,
      pagePtHeight: pagePtH,
    );
  }

  static TextSpan _buildPdfTextSpan({
    required String text,
    required List<Map<String, dynamic>> marks,
    required String prefix,
    required bool done,
    required bool quote,
  }) {
    final baseStyle = TextStyle(
      fontSize: 11.5,
      height: 1.45,
      color: done ? const Color(0xff6b6b72) : const Color(0xff18181b),
      fontStyle: quote ? FontStyle.italic : FontStyle.normal,
      decoration: done ? TextDecoration.lineThrough : TextDecoration.none,
    );
    final children = <InlineSpan>[
      if (prefix.isNotEmpty)
        TextSpan(
          text: prefix,
          style: baseStyle.copyWith(color: const Color(0xff6b6b72)),
        ),
    ];
    if (text.isEmpty) {
      return TextSpan(style: baseStyle, children: children);
    }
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
    for (int i = 0; i < sorted.length - 1; i++) {
      final a = sorted[i];
      final b = sorted[i + 1];
      final chunk = text.substring(a, b);
      TextStyle s = baseStyle;
      final decs = <TextDecoration>[if (done) TextDecoration.lineThrough];
      for (final m in marks) {
        final ma = (m['a'] as num?)?.toInt() ?? 0;
        final mb = (m['b'] as num?)?.toInt() ?? 0;
        if (ma <= a && b <= mb) {
          final k = m['s'] as String? ?? '';
          if (k == 'title') {
            s = s.copyWith(fontSize: 19, fontWeight: FontWeight.w700);
          } else if (k == 'heading') {
            s = s.copyWith(fontSize: 16.5, fontWeight: FontWeight.w700);
          } else if (k == 'subheading') {
            s = s.copyWith(fontSize: 13.5, fontWeight: FontWeight.w700);
          } else if (k == 'bold') {
            s = s.copyWith(fontWeight: FontWeight.w700);
          } else if (k == 'italic') {
            s = s.copyWith(fontStyle: FontStyle.italic);
          } else if (k == 'underline') {
            decs.add(TextDecoration.underline);
          } else if (k == 'strike') {
            decs.add(TextDecoration.lineThrough);
          } else if (k == 'mono') {
            s = s.copyWith(fontFamily: 'Consolas', fontSize: 10.5);
          } else if (k == 'highlight' || k.startsWith('hl:')) {
            final fill = RichTextCatalog.resolveHighlight(k);
            if (fill != null) s = s.copyWith(backgroundColor: fill);
          } else if (k.startsWith('color:')) {
            final c = RichTextCatalog.resolveTextColor(k);
            if (c != null) s = s.copyWith(color: c);
          } else if (LinkUtils.isLinkStyle(k)) {
            s = s.copyWith(color: const Color(0xff1d5fd6));
            decs.add(TextDecoration.underline);
          }
        }
      }
      if (decs.isNotEmpty) {
        s = s.copyWith(decoration: TextDecoration.combine(decs));
      }
      children.add(TextSpan(text: chunk, style: s));
    }
    return TextSpan(style: baseStyle, children: children);
  }

  /// Assembles a standard PDF 1.4 binary document with one FlateDecode RGB image per page.
  static Uint8List _assemblePdf14({
    required List<Uint8List> compressedRgbPages,
    required int pixelWidth,
    required int pixelHeight,
    required double pagePtWidth,
    required double pagePtHeight,
  }) {
    final out = BytesBuilder(copy: false);
    final offsets = <int>[0]; // 1-indexed object offsets

    void writeStr(String s) => out.add(latin1.encode(s));

    int addObj(List<int> bodyBytes) {
      final id = offsets.length;
      offsets.add(out.length);
      writeStr('$id 0 obj\n');
      out.add(bodyBytes);
      writeStr('\nendobj\n');
      return id;
    }

    writeStr('%PDF-1.4\n%\xE2\xE3\xCF\xD3\n');

    // Reserve object 1 (Catalog) and 2 (Pages) after writing page objects?
    // Even simpler: compute deterministic IDs upfront!
    // Obj 1: Catalog, Obj 2: Pages
    // For each page p (0..N-1):
    //   imgObj = 3 + p*3
    //   contentObj = 4 + p*3
    //   pageObj = 5 + p*3
    final n = compressedRgbPages.length;
    final pageIds = [for (int p = 0; p < n; p++) 5 + p * 3];

    addObj(latin1.encode('<< /Type /Catalog /Pages 2 0 R >>'));
    addObj(
      latin1.encode(
        '<< /Type /Pages /Count $n /Kids [${pageIds.map((id) => '$id 0 R').join(' ')}] >>',
      ),
    );

    final wStr = pagePtWidth.toStringAsFixed(2);
    final hStr = pagePtHeight.toStringAsFixed(2);

    for (int p = 0; p < n; p++) {
      final imgBytes = compressedRgbPages[p];
      final imgId = 3 + p * 3;
      final contentId = 4 + p * 3;

      final imgObj = BytesBuilder(copy: false)
        ..add(
          latin1.encode(
            '<< /Type /XObject /Subtype /Image /Width $pixelWidth /Height $pixelHeight '
            '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode '
            '/Length ${imgBytes.length} >>\nstream\n',
          ),
        )
        ..add(imgBytes)
        ..add(latin1.encode('\nendstream'));
      addObj(imgObj.takeBytes());

      final cmd = 'q $wStr 0 0 $hStr 0 0 cm /Im0 Do Q';
      final contentBytes = latin1.encode(cmd);
      addObj(
        latin1.encode(
          '<< /Length ${contentBytes.length} >>\nstream\n$cmd\nendstream',
        ),
      );

      addObj(
        latin1.encode(
          '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $wStr $hStr] '
          '/Resources << /XObject << /Im0 $imgId 0 R >> >> '
          '/Contents $contentId 0 R >>',
        ),
      );
    }

    final xrefPos = out.length;
    writeStr('xref\n0 ${offsets.length}\n');
    writeStr('0000000000 65535 f \n');
    for (int i = 1; i < offsets.length; i++) {
      writeStr('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
    }
    writeStr(
      'trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\n'
      'startxref\n$xrefPos\n%%EOF\n',
    );
    return out.takeBytes();
  }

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

  static String _inlineToHtml(
    String text,
    List<Map<String, dynamic>> marks,
  ) {
    if (text.isEmpty) return '';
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
      var chunk = _escHtml(text.substring(a, b)).replaceAll('\n', '<br/>');
      final active = marks
          .where(
            (m) =>
                ((m['a'] as num?)?.toInt() ?? 0) <= a &&
                b <= ((m['b'] as num?)?.toInt() ?? 0),
          )
          .map((m) => m['s'] as String? ?? '')
          .toSet();
      final urlMark = active.where((s) => s.startsWith('url:')).firstOrNull;
      if (active.contains('mono')) chunk = '<code>$chunk</code>';
      if (active.contains('bold')) chunk = '<strong>$chunk</strong>';
      if (active.contains('italic')) chunk = '<em>$chunk</em>';
      if (active.contains('underline')) chunk = '<u>$chunk</u>';
      if (active.contains('strike')) chunk = '<s>$chunk</s>';
      if (active.any((s) => s == 'highlight' || s.startsWith('hl:'))) {
        chunk = '<mark>$chunk</mark>';
      }
      if (urlMark != null) {
        final url = _escHtml(urlMark.substring(4));
        chunk = '<a href="$url">$chunk</a>';
      }
      buf.write(chunk);
    }
    return buf.toString();
  }

  static String _escHtml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}
