import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../editor/link_utils.dart';
import '../editor/list_table_utils.dart';
import '../editor/rich_text_utils.dart';
import '../models.dart';

/// Offline PDF layout. Text remains PDF text; only image attachments are raster.
abstract final class NotePdfExport {
  static const _fontDir = 'assets/pdf_fonts';

  static Future<Uint8List> toPdfBytes(Note note) async {
    final fonts = <pw.Font>[
      for (final name in ['Regular', 'Bold', 'Italic', 'BoldItalic'])
        pw.Font.ttf(await rootBundle.load('$_fontDir/Inter-$name.ttf')),
    ];
    final fallback = pw.Font.ttf(
      await rootBundle.load('$_fontDir/NotoSans-Regular.ttf'),
    );
    final doc = pw.Document(title: note.title, creator: 'MANGOnotes');
    final content = <pw.Widget>[
      if (note.title.trim().isNotEmpty)
        pw.Text(
          note.title.trim(),
          style: pw.TextStyle(font: fonts[1], fontSize: 24),
        ),
    ];
    final completedDepth = <int>[];
    for (var index = 0; index < note.blocks.length; index++) {
      final block = note.blocks[index];
      final depth = ((block['indent'] as num?)?.toInt() ?? 0).clamp(0, 16);
      while (completedDepth.isNotEmpty && completedDepth.last >= depth) {
        completedDepth.removeLast();
      }
      final done = block['type'] == 'check' && block['done'] == true;
      final inheritedDone = completedDepth.isNotEmpty || done;
      if (done) completedDepth.add(depth);
      content.add(
        pw.SizedBox(
          height: block['list'] != null || block['type'] == 'check' ? 2 : 5,
        ),
      );
      switch (block['type']) {
        case 'divider':
          content.add(pw.Divider(color: PdfColors.grey400, thickness: .7));
        case 'table':
          final rows = (block['cells'] as List? ?? const [])
              .whereType<List>()
              .toList();
          if (rows.isEmpty) continue;
          final cols = rows
              .map((row) => row.length)
              .fold(0, (a, b) => a > b ? a : b);
          if (cols == 0) continue;
          content.add(
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.6),
              children: [
                for (var ri = 0; ri < rows.length; ri++)
                  pw.TableRow(
                    repeat: ri == 0 && rows.length > 1,
                    verticalAlignment: pw.TableCellVerticalAlignment.full,
                    decoration: ri == 0
                        ? const pw.BoxDecoration(color: PdfColors.grey200)
                        : null,
                    children: [
                      for (var ci = 0; ci < cols; ci++)
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(4),
                          child: pw.Align(
                            alignment: pw.Alignment(
                              switch (TableUtils.cellStyle(block,ri,ci)['align']) {
                                'center' => 0, 'right' => 1, _ => -1,
                              },
                              switch (TableUtils.cellStyle(block,ri,ci)['verticalAlign']) {
                                'middle' => 0, 'bottom' => -1, _ => 1,
                              },
                            ),
                            child: pw.Text(
                            ci < rows[ri].length
                                ? (rows[ri][ci] ?? '').toString()
                                : '',
                            textAlign: switch (TableUtils.cellStyle(
                              block,
                              ri,
                              ci,
                            )['align']) {
                              'center' => pw.TextAlign.center,
                              'right' => pw.TextAlign.right,
                              _ => pw.TextAlign.left,
                            },
                            style: pw.TextStyle(
                              font:
                                  fonts[(ri == 0 ||
                                              TableUtils.cellStyle(
                                                    block,
                                                    ri,
                                                    ci,
                                                  )['bold'] ==
                                                  true
                                          ? 1
                                          : 0) +
                                      (TableUtils.cellStyle(
                                                block,
                                                ri,
                                                ci,
                                              )['italic'] ==
                                              true
                                          ? 2
                                          : 0)],
                              fontSize: cols > 6 ? 8 : 10,
                            ),
                          )),
                        ),
                    ],
                  ),
              ],
            ),
          );
        case 'link':
          final url = (block['url'] as String? ?? '').trim();
          final title = (block['title'] as String? ?? '').trim();
          final description = (block['description'] as String? ?? '').trim();
          final target = _safeUri(url);
          content.add(
            pw.RichText(
              overflow: pw.TextOverflow.span,
              text: pw.TextSpan(
                children: [
                  pw.TextSpan(
                    text: title.isEmpty ? url : title,
                    style: pw.TextStyle(
                      font: fonts[1],
                      color: target == null
                          ? PdfColors.grey900
                          : PdfColors.blue800,
                      decoration: target == null
                          ? null
                          : pw.TextDecoration.underline,
                    ),
                    annotation: target == null
                        ? null
                        : pw.AnnotationUrl(target),
                  ),
                  if (title.isNotEmpty && url.isNotEmpty && title != url)
                    pw.TextSpan(
                      text: '\n$url',
                      style: pw.TextStyle(
                        font: fonts[0],
                        fontSize: 9,
                        color: PdfColors.grey700,
                      ),
                      annotation: target == null
                          ? null
                          : pw.AnnotationUrl(target),
                    ),
                  if (description.isNotEmpty)
                    pw.TextSpan(
                      text: '\n$description',
                      style: pw.TextStyle(font: fonts[0], fontSize: 10),
                    ),
                ],
              ),
            ),
          );
        case 'file':
          final name = (block['name'] as String?) ?? 'Attachment';
          final data = (block['data'] as String?) ?? '';
          final isImage = RegExp(
            r'\.(png|jpe?g|gif|webp|bmp)$',
            caseSensitive: false,
          ).hasMatch(name);
          pw.MemoryImage? image;
          if (isImage && data.isNotEmpty) {
            try {
              image = pw.MemoryImage(base64Decode(data));
            } catch (_) {
              // Unsupported or corrupt attachment: keep its label in the PDF.
            }
          }
          if (image != null) {
            content.add(pw.Image(image, height: 240, fit: pw.BoxFit.contain));
          } else {
            content.add(pw.Text(name, style: pw.TextStyle(font: fonts[2])));
          }
        case 'drawing':
          final strokes = (block['strokes'] as List? ?? const [])
              .whereType<Map>()
              .toList();
          if (strokes.isEmpty) continue;
          content.add(
            pw.CustomPaint(
              size: const PdfPoint(490, 140),
              painter: (canvas, size) {
                canvas
                  ..saveContext()
                  ..drawRect(0, 0, size.x, size.y)
                  ..clipPath();
                for (final stroke in strokes) {
                  final points = (stroke['points'] as List? ?? const [])
                      .whereType<List>()
                      .where(
                        (point) =>
                            point.length >= 2 &&
                            point[0] is num &&
                            point[1] is num,
                      )
                      .where(
                        (point) =>
                            (point[0] as num).isFinite &&
                            (point[1] as num).isFinite,
                      )
                      .toList();
                  if (points.isEmpty) continue;
                  canvas
                    ..setLineCap(PdfLineCap.round)
                    ..setStrokeColor(
                      PdfColor.fromInt(
                        (stroke['color'] as num?)?.toInt() ?? 0xff18181b,
                      ),
                    );
                  double x(List point) =>
                      (point[0] as num).toDouble().clamp(0, 1) * size.x;
                  double y(List point) =>
                      (1 - (point[1] as num).toDouble().clamp(0, 1)) * size.y;
                  final width = (stroke['width'] as num?)?.toDouble() ?? 2;
                  for (var i = 0; i < points.length; i++) {
                    final point = points[i];
                    final previous = points[i == 0 ? 0 : i - 1];
                    final pressure = point.length > 2 && point[2] is num
                        ? (point[2] as num).toDouble().clamp(0, 1)
                        : 1.0;
                    canvas
                      ..setLineWidth((width * (0.5 + pressure)).clamp(0.25, 30))
                      ..moveTo(x(previous), y(previous))
                      ..lineTo(x(point), y(point))
                      ..strokePath();
                  }
                }
                canvas.restoreContext();
              },
            ),
          );
        default:
          final isCheck = block['type'] == 'check';
          final level = depth;
          final quote = block['quote'] == true;
          final prefix = switch (block['list']) {
            'number' => '${ListUtils.numberFor(note.blocks, index)}. ',
            'dash' => '- ',
            'bullet' => '${ListUtils.bulletGlyph(level)} ',
            _ => '',
          };
          final align = switch (block['align']) {
            'center' => pw.TextAlign.center,
            'right' => pw.TextAlign.right,
            'justify' => pw.TextAlign.justify,
            _ => pw.TextAlign.left,
          };
          // RichText must be a direct child of MultiPage to split long blocks.
          content.add(
            pw.RichText(
              overflow: pw.TextOverflow.span,
              textAlign: align,
              text: pw.TextSpan(
                children: [
                  if (level > 0)
                    pw.WidgetSpan(
                      child: pw.SizedBox(width: level.clamp(0, 8) * 14.0),
                    ),
                  if (quote)
                    pw.WidgetSpan(
                      child: pw.Container(
                        width: 3,
                        height: 13,
                        margin: const pw.EdgeInsets.only(right: 8),
                        decoration: pw.BoxDecoration(
                          color: _accent,
                          borderRadius: pw.BorderRadius.circular(1.5),
                        ),
                      ),
                    ),
                  if (isCheck) pw.WidgetSpan(child: _checkbox(done)),
                  if (prefix.isNotEmpty && !isCheck) pw.TextSpan(text: prefix),
                  ..._inline(block, fonts, done: inheritedDone, quote: quote),
                ],
              ),
            ),
          );
      }
    }
    if (note.tags.trim().isNotEmpty) {
      content.add(pw.SizedBox(height: 12));
      content.add(
        pw.Text(
          note.tags.trim(),
          style: pw.TextStyle(
            font: fonts[2],
            fontSize: 10,
            color: PdfColors.grey700,
          ),
        ),
      );
    }
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(42),
        maxPages: 10000,
        theme: pw.ThemeData.withFont(
          base: fonts[0],
          bold: fonts[1],
          italic: fonts[2],
          boldItalic: fonts[3],
          fontFallback: [fallback],
        ),
        build: (_) => content.isEmpty ? [pw.SizedBox()] : content,
      ),
    );
    return doc.save();
  }

  static const _accent = PdfColor.fromInt(0xff7d6036);

  static pw.Widget _checkbox(bool checked) => pw.Padding(
    padding: const pw.EdgeInsets.only(right: 6),
    child: pw.CustomPaint(
      size: const PdfPoint(12, 12),
      painter: (canvas, size) {
        canvas
          ..setLineWidth(.9)
          ..setStrokeColor(checked ? _accent : PdfColors.grey700)
          ..drawRRect(.5, .5, 11, 11, 2.7, 2.7);
        if (checked) {
          canvas
            ..setFillColor(_accent)
            ..fillPath()
            ..setStrokeColor(PdfColors.white)
            ..setLineCap(PdfLineCap.round)
            ..setLineWidth(1.3)
            ..moveTo(3, 6)
            ..lineTo(5.1, 3.8)
            ..lineTo(9, 8.5)
            ..strokePath();
        } else {
          canvas.strokePath();
        }
      },
    ),
  );

  static String? _safeUri(String raw) {
    final value = raw.trim();
    if (value.isEmpty || RegExp(r'[\x00-\x20\x7f]').hasMatch(value))
      return null;
    final uri = Uri.tryParse(value);
    if (uri == null) return null;
    switch (uri.scheme.toLowerCase()) {
      case 'http':
      case 'https':
        if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
      case 'mailto':
        if (uri.path.isEmpty || uri.hasAuthority) return null;
      default:
        return null;
    }
    return uri.toString();
  }

  static Iterable<pw.TextSpan> _inline(
    Map<String, dynamic> block,
    List<pw.Font> fonts, {
    required bool done,
    required bool quote,
  }) sync* {
    final text = (block['text'] as String?) ?? '';
    if (text.isEmpty) return;
    final marks = (block['marks'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    int offset(Object? x) {
      final i = ((x as num?)?.toInt() ?? 0).clamp(0, text.length);
      // Avoid cutting a surrogate pair at a stale or malformed mark boundary.
      return i < text.length && text.codeUnitAt(i) & 0xfc00 == 0xdc00
          ? (i - 1).clamp(0, text.length)
          : i;
    }

    final autoLinks = LinkUtils.extractBlockLinks(block)
        .where(
          (link) => link.isAutoDetected && _safeUri(link.url ?? '') != null,
        )
        .toList();
    final cuts = <int>{0, text.length};
    for (final link in autoLinks) {
      cuts.addAll([offset(link.start), offset(link.end)]);
    }
    for (final mark in marks) {
      final a = offset(mark['a']);
      final b = offset(mark['b']);
      if (b > a) cuts.addAll([a, b]);
    }
    final sorted = cuts.toList()..sort();
    for (var i = 1; i < sorted.length; i++) {
      final a = sorted[i - 1], b = sorted[i];
      final styles = marks
          .where((m) => offset(m['a']) <= a && b <= offset(m['b']))
          .map((m) => m['s'])
          .whereType<String>()
          .toSet();
      final link =
          styles
              .where((s) => s.startsWith('url:'))
              .map((s) => _safeUri(s.substring(4)))
              .whereType<String>()
              .firstOrNull ??
          autoLinks
              .where((link) => link.start <= a && b <= link.end)
              .map((link) => _safeUri(link.url ?? ''))
              .firstOrNull;
      final size = styles.contains('title')
          ? 19.0
          : styles.contains('heading')
          ? 16.0
          : styles.contains('subheading')
          ? 13.5
          : 11.0;
      final customSize = styles
          .where((s) => s.startsWith('size:'))
          .map((s) => double.tryParse(s.substring(5)))
          .whereType<double>()
          .where((s) => s.isFinite && s > 0)
          .map((s) => (s * .65).clamp(7.0, 48.0))
          .firstOrNull;
      final bold = size > 11 || styles.contains('bold');
      final italic = quote || styles.contains('italic');
      PdfColor? color, highlight;
      for (final style in styles) {
        final c = RichTextCatalog.resolveTextColor(style);
        final h = RichTextCatalog.resolveHighlight(style);
        if (c != null) color = PdfColor.fromInt(c.toARGB32());
        if (h != null) highlight = PdfColor.fromInt(h.toARGB32());
      }
      yield pw.TextSpan(
        text: text.substring(a, b),
        annotation: link == null ? null : pw.AnnotationUrl(link),
        style: pw.TextStyle(
          font: styles.contains('mono') || styles.contains('font:Consolas')
              ? (bold
                    ? (italic
                          ? pw.Font.courierBoldOblique()
                          : pw.Font.courierBold())
                    : (italic ? pw.Font.courierOblique() : pw.Font.courier()))
              : fonts[(bold ? 1 : 0) + (italic ? 2 : 0)],
          fontSize: customSize ?? size,
          lineSpacing: 1.7,
          color: link != null
              ? PdfColors.blue800
              : color ?? (done ? PdfColors.grey700 : PdfColors.grey900),
          background: highlight == null
              ? null
              : pw.BoxDecoration(color: highlight),
          decoration: pw.TextDecoration.combine([
            if (link != null || styles.contains('underline'))
              pw.TextDecoration.underline,
            if (done || styles.contains('strike'))
              pw.TextDecoration.lineThrough,
          ]),
        ),
      );
    }
  }
}
