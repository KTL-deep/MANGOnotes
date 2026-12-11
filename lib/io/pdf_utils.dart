import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Result of searching extracted PDF text for a query.
class PdfSearchHit {
  final int pageIndex;
  final String snippet;
  final int matchCount;

  const PdfSearchHit({
    required this.pageIndex,
    required this.snippet,
    required this.matchCount,
  });
}

/// Pure-Dart lightweight PDF text-layer extractor (supports FlateDecode streams,
/// literal/hex strings, TJ arrays, and ToUnicode CMaps for Cyrillic/Unicode).
class PdfTextExtractor {
  static List<String> extractPages(Uint8List bytes) {
    try {
      final raw = latin1.decode(bytes, allowInvalid: true);
      final objects = _parseObjects(raw, bytes);
      if (objects.isEmpty) return const [];

      final globalCmap = _parseAllCmaps(objects);
      final pageObjNums = _collectPageOrder(objects);
      if (pageObjNums.isEmpty) {
        // Fallback: extract text from all stream objects sequentially.
        final all = <String>[];
        for (final obj in objects.values) {
          final streamBytes = obj.streamBytes;
          if (streamBytes == null) continue;
          final txt = _extractFromContentStream(streamBytes, globalCmap);
          if (txt.isNotEmpty) all.add(txt);
        }
        return all.isEmpty ? const [''] : [all.join('\n')];
      }

      final pages = <String>[];
      for (final pageNum in pageObjNums) {
        final pageObj = objects[pageNum];
        if (pageObj == null) {
          pages.add('');
          continue;
        }
        final contentRefs = _extractContentRefs(pageObj.dict);
        final buf = StringBuffer();
        for (final refNum in contentRefs) {
          final streamObj = objects[refNum];
          final sb = streamObj?.streamBytes;
          if (sb == null) continue;
          final txt = _extractFromContentStream(sb, globalCmap);
          if (txt.isNotEmpty) {
            if (buf.isNotEmpty) buf.write('\n');
            buf.write(txt);
          }
        }
        pages.add(buf.toString().trim());
      }
      return pages;
    } catch (_) {
      return const [];
    }
  }

  static List<PdfSearchHit> search(List<String> pages, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final hits = <PdfSearchHit>[];
    for (int i = 0; i < pages.length; i++) {
      final text = pages[i];
      if (text.isEmpty) continue;
      final lower = text.toLowerCase();
      int count = 0;
      int firstPos = -1;
      int pos = 0;
      while (true) {
        final idx = lower.indexOf(q, pos);
        if (idx < 0) break;
        if (firstPos < 0) firstPos = idx;
        count++;
        pos = idx + q.length;
      }
      if (count > 0) {
        final start = (firstPos - 36).clamp(0, text.length);
        final end = (firstPos + q.length + 56).clamp(0, text.length);
        final rawSnippet = text
            .substring(start, end)
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        final snippet =
            '${start > 0 ? '…' : ''}$rawSnippet${end < text.length ? '…' : ''}';
        hits.add(
          PdfSearchHit(pageIndex: i, snippet: snippet, matchCount: count),
        );
      }
    }
    return hits;
  }

  static Map<int, _PdfObj> _parseObjects(String raw, Uint8List bytes) {
    final map = <int, _PdfObj>{};
    final objRe = RegExp(r'(\d+)\s+\d+\s+obj\b');
    final matches = objRe.allMatches(raw).toList();
    for (int i = 0; i < matches.length; i++) {
      final m = matches[i];
      final num = int.tryParse(m.group(1)!);
      if (num == null) continue;
      final start = m.end;
      final nextBoundary = i + 1 < matches.length ? matches[i + 1].start : raw.length;
      final endObjIdx = raw.indexOf('endobj', start);
      final end = (endObjIdx >= 0 && endObjIdx < nextBoundary)
          ? endObjIdx
          : nextBoundary;
      final body = raw.substring(start, end);
      final streamIdx = body.indexOf('stream');
      if (streamIdx >= 0) {
        final dict = body.substring(0, streamIdx);
        var dataStart = start + streamIdx + 6;
        if (dataStart < bytes.length && bytes[dataStart] == 0x0D) dataStart++;
        if (dataStart < bytes.length && bytes[dataStart] == 0x0A) dataStart++;
        final endStreamIdx = body.indexOf('endstream', streamIdx + 6);
        final dataEnd = endStreamIdx >= 0 ? start + endStreamIdx : end;
        Uint8List? decoded;
        if (dataEnd > dataStart && dataEnd <= bytes.length) {
          var slice = bytes.sublist(dataStart, dataEnd);
          // Trim trailing CR/LF before endstream.
          int trimEnd = slice.length;
          while (trimEnd > 0 &&
              (slice[trimEnd - 1] == 0x0A || slice[trimEnd - 1] == 0x0D)) {
            trimEnd--;
          }
          if (trimEnd < slice.length) slice = slice.sublist(0, trimEnd);
          if (dict.contains('/FlateDecode')) {
            try {
              decoded = Uint8List.fromList(ZLibDecoder().convert(slice));
            } catch (_) {
              try {
                decoded = Uint8List.fromList(
                  ZLibDecoder(raw: true).convert(slice),
                );
              } catch (_) {
                decoded = null;
              }
            }
          } else {
            decoded = slice;
          }
        }
        map[num] = _PdfObj(dict: dict, streamBytes: decoded);
      } else {
        map[num] = _PdfObj(dict: body, streamBytes: null);
      }
    }
    return map;
  }

  static List<int> _collectPageOrder(Map<int, _PdfObj> objects) {
    int? catalogPagesRef;
    for (final obj in objects.values) {
      if (RegExp(r'/Type\s*/Catalog\b').hasMatch(obj.dict)) {
        final m = RegExp(r'/Pages\s+(\d+)\s+\d+\s+R').firstMatch(obj.dict);
        if (m != null) {
          catalogPagesRef = int.tryParse(m.group(1)!);
          break;
        }
      }
    }
    final ordered = <int>[];
    final visited = <int>{};
    void visit(int objNum) {
      if (!visited.add(objNum)) return;
      final obj = objects[objNum];
      if (obj == null) return;
      if (RegExp(r'/Type\s*/Pages\b').hasMatch(obj.dict)) {
        final kidsMatch = RegExp(r'/Kids\s*\[([^\]]*)\]').firstMatch(obj.dict);
        if (kidsMatch != null) {
          for (final km in RegExp(r'(\d+)\s+\d+\s+R')
              .allMatches(kidsMatch.group(1)!)) {
            final kid = int.tryParse(km.group(1)!);
            if (kid != null) visit(kid);
          }
        }
      } else if (RegExp(r'/Type\s*/Page\b').hasMatch(obj.dict)) {
        ordered.add(objNum);
      }
    }

    if (catalogPagesRef != null) visit(catalogPagesRef);
    if (ordered.isEmpty) {
      final keys = objects.keys.toList()..sort();
      for (final k in keys) {
        final d = objects[k]!.dict;
        if (RegExp(r'/Type\s*/Page\b').hasMatch(d) &&
            !RegExp(r'/Type\s*/Pages\b').hasMatch(d)) {
          ordered.add(k);
        }
      }
    }
    return ordered;
  }

  static List<int> _extractContentRefs(String pageDict) {
    final arrMatch = RegExp(r'/Contents\s*\[([^\]]*)\]').firstMatch(pageDict);
    if (arrMatch != null) {
      return RegExp(r'(\d+)\s+\d+\s+R')
          .allMatches(arrMatch.group(1)!)
          .map((m) => int.parse(m.group(1)!))
          .toList();
    }
    final single = RegExp(r'/Contents\s+(\d+)\s+\d+\s+R').firstMatch(pageDict);
    if (single != null) return [int.parse(single.group(1)!)];
    return const [];
  }

  static Map<int, String> _parseAllCmaps(Map<int, _PdfObj> objects) {
    final cmap = <int, String>{};
    for (final obj in objects.values) {
      final sb = obj.streamBytes;
      if (sb == null) continue;
      final s = latin1.decode(sb, allowInvalid: true);
      if (!s.contains('beginbfchar') && !s.contains('beginbfrange')) continue;
      for (final block in RegExp(
        r'beginbfchar([\s\S]*?)endbfchar',
      ).allMatches(s)) {
        for (final entry in RegExp(
          r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>',
        ).allMatches(block.group(1)!)) {
          final src = int.tryParse(entry.group(1)!, radix: 16);
          final dst = _decodeUtf16BeHex(entry.group(2)!);
          if (src != null && dst.isNotEmpty) cmap[src] = dst;
        }
      }
      for (final block in RegExp(
        r'beginbfrange([\s\S]*?)endbfrange',
      ).allMatches(s)) {
        for (final entry in RegExp(
          r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>',
        ).allMatches(block.group(1)!)) {
          final lo = int.tryParse(entry.group(1)!, radix: 16);
          final hi = int.tryParse(entry.group(2)!, radix: 16);
          final base = int.tryParse(entry.group(3)!, radix: 16);
          if (lo != null && hi != null && base != null && hi - lo < 4096) {
            for (int c = lo; c <= hi; c++) {
              cmap[c] = String.fromCharCode(base + (c - lo));
            }
          }
        }
      }
    }
    return cmap;
  }

  static String _decodeUtf16BeHex(String hex) {
    if (hex.isEmpty) return '';
    final padded = hex.length.isOdd ? '0$hex' : hex;
    if (padded.length <= 2) {
      final code = int.tryParse(padded, radix: 16);
      return code == null ? '' : String.fromCharCode(code);
    }
    final units = <int>[];
    for (int i = 0; i + 3 < padded.length; i += 4) {
      final u = int.tryParse(padded.substring(i, i + 4), radix: 16);
      if (u != null) units.add(u);
    }
    return String.fromCharCodes(units);
  }

  static String _extractFromContentStream(
    Uint8List streamBytes,
    Map<int, String> cmap,
  ) {
    final s = latin1.decode(streamBytes, allowInvalid: true);
    if (!s.contains('Tj') && !s.contains('TJ') && !s.contains('BT')) {
      return '';
    }
    final out = StringBuffer();
    final btRe = RegExp(r'\bBT\b([\s\S]*?)\bET\b');
    final blocks = btRe.allMatches(s).toList();
    final regions = blocks.isEmpty ? [s] : blocks.map((m) => m.group(1)!);
    for (final region in regions) {
      int i = 0;
      while (i < region.length) {
        final ch = region.codeUnitAt(i);
        if (ch == 0x28) {
          // Literal string (...)
          final lit = _readLiteral(region, i);
          i = lit.$2;
          out.write(lit.$1);
        } else if (ch == 0x3C &&
            i + 1 < region.length &&
            region.codeUnitAt(i + 1) != 0x3C) {
          // Hex string <...>
          final close = region.indexOf('>', i + 1);
          if (close < 0) break;
          final hex = region.substring(i + 1, close).replaceAll(RegExp(r'\s+'), '');
          out.write(_decodeHexToken(hex, cmap));
          i = close + 1;
        } else if (ch == 0x5B) {
          // Array [...] TJ
          final close = _findArrayEnd(region, i);
          if (close < 0) break;
          final inner = region.substring(i + 1, close);
          _extractArray(inner, cmap, out);
          i = close + 1;
        } else if (ch == 0x54 && i + 1 < region.length) {
          final next = region.codeUnitAt(i + 1);
          if (next == 0x2A || next == 0x64 || next == 0x44 || next == 0x6D) {
            // T*, Td, TD, Tm -> separator
            if (out.isNotEmpty) out.write(' ');
            i += 2;
          } else {
            i++;
          }
        } else {
          i++;
        }
      }
      if (out.isNotEmpty) out.write('\n');
    }
    return out
        .toString()
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  static (String, int) _readLiteral(String s, int start) {
    final buf = StringBuffer();
    int depth = 1;
    int i = start + 1;
    while (i < s.length && depth > 0) {
      final c = s.codeUnitAt(i);
      if (c == 0x5C && i + 1 < s.length) {
        final n = s.codeUnitAt(i + 1);
        switch (n) {
          case 0x6E:
            buf.write('\n');
            i += 2;
          case 0x72:
            buf.write('\r');
            i += 2;
          case 0x74:
            buf.write('\t');
            i += 2;
          case 0x28:
          case 0x29:
          case 0x5C:
            buf.writeCharCode(n);
            i += 2;
          default:
            // Octal escape \ddd
            if (n >= 0x30 && n <= 0x37) {
              var end = i + 2;
              while (end < s.length &&
                  end < i + 4 &&
                  s.codeUnitAt(end) >= 0x30 &&
                  s.codeUnitAt(end) <= 0x37) {
                end++;
              }
              final oct = int.tryParse(s.substring(i + 1, end), radix: 8);
              if (oct != null) buf.writeCharCode(oct);
              i = end;
            } else {
              buf.writeCharCode(n);
              i += 2;
            }
        }
      } else if (c == 0x28) {
        depth++;
        buf.write('(');
        i++;
      } else if (c == 0x29) {
        depth--;
        if (depth > 0) buf.write(')');
        i++;
      } else {
        buf.writeCharCode(c);
        i++;
      }
    }
    return (buf.toString(), i);
  }

  static int _findArrayEnd(String s, int start) {
    int i = start + 1;
    int paren = 0;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x5C) {
        i += 2;
        continue;
      }
      if (c == 0x28) {
        paren++;
      } else if (c == 0x29 && paren > 0) {
        paren--;
      } else if (c == 0x5D && paren == 0) {
        return i;
      }
      i++;
    }
    return -1;
  }

  static void _extractArray(
    String inner,
    Map<int, String> cmap,
    StringBuffer out,
  ) {
    int i = 0;
    while (i < inner.length) {
      final c = inner.codeUnitAt(i);
      if (c == 0x28) {
        final lit = _readLiteral(inner, i);
        out.write(lit.$1);
        i = lit.$2;
      } else if (c == 0x3C) {
        final close = inner.indexOf('>', i + 1);
        if (close < 0) break;
        final hex =
            inner.substring(i + 1, close).replaceAll(RegExp(r'\s+'), '');
        out.write(_decodeHexToken(hex, cmap));
        i = close + 1;
      } else if (c == 0x2D) {
        // Large negative kerning (-150 or more) usually indicates a word space.
        final m = RegExp(r'^-(\d+(?:\.\d+)?)').firstMatch(inner.substring(i));
        if (m != null) {
          final val = double.tryParse(m.group(1)!) ?? 0;
          if (val >= 140) out.write(' ');
          i += m.end;
        } else {
          i++;
        }
      } else {
        i++;
      }
    }
  }

  static String _decodeHexToken(String hex, Map<int, String> cmap) {
    if (hex.isEmpty) return '';
    if (cmap.isNotEmpty) {
      final buf = StringBuffer();
      if (hex.length % 4 == 0) {
        bool allMapped = true;
        for (int i = 0; i < hex.length; i += 4) {
          final code = int.tryParse(hex.substring(i, i + 4), radix: 16);
          final mapped = code == null ? null : cmap[code];
          if (mapped != null) {
            buf.write(mapped);
          } else {
            allMapped = false;
            break;
          }
        }
        if (allMapped && buf.isNotEmpty) return buf.toString();
      }
      buf.clear();
      if (hex.length % 2 == 0) {
        bool anyMapped = false;
        for (int i = 0; i < hex.length; i += 2) {
          final code = int.tryParse(hex.substring(i, i + 2), radix: 16);
          if (code != null && cmap.containsKey(code)) {
            buf.write(cmap[code]);
            anyMapped = true;
          } else if (code != null && code >= 32 && code <= 126) {
            buf.writeCharCode(code);
          }
        }
        if (anyMapped && buf.isNotEmpty) return buf.toString();
      }
    }
    // Check UTF-16BE (common in Cyrillic PDFs) or ASCII/Latin1.
    if (hex.length >= 4 && hex.length % 4 == 0) {
      final units = <int>[];
      bool looksUtf16 = false;
      for (int i = 0; i < hex.length; i += 4) {
        final u = int.tryParse(hex.substring(i, i + 4), radix: 16) ?? 0;
        if (u >= 0x0400 && u <= 0x04FF || u == 0x0020) looksUtf16 = true;
        units.add(u);
      }
      if (looksUtf16) return String.fromCharCodes(units);
    }
    final buf = StringBuffer();
    for (int i = 0; i + 1 < hex.length; i += 2) {
      final b = int.tryParse(hex.substring(i, i + 2), radix: 16);
      if (b != null && b >= 32 && b <= 255) buf.writeCharCode(b);
    }
    return buf.toString();
  }
}

class _PdfObj {
  final String dict;
  final Uint8List? streamBytes;
  const _PdfObj({required this.dict, required this.streamBytes});
}

/// Page bitmap descriptor for building multi-page PDF documents in pure Dart.
class PdfImagePage {
  final int width;
  final int height;
  final Uint8List? rgbBytes;
  final Uint8List? jpegBytes;

  const PdfImagePage.rgb({
    required this.width,
    required this.height,
    required Uint8List this.rgbBytes,
  }) : jpegBytes = null;

  const PdfImagePage.jpeg({
    required this.width,
    required this.height,
    required Uint8List this.jpegBytes,
  }) : rgbBytes = null;
}

/// Builds a valid multi-page PDF 1.4 document from rasterized pages
/// (used for Document Scanner multi-page PDFs and PDF rotate/reorder/crop saves).
class PdfImageBuilder {
  static Uint8List build(List<PdfImagePage> pages) {
    if (pages.isEmpty) {
      throw ArgumentError('At least one page is required to build a PDF.');
    }
    final objects = <List<int>>[];
    int addObj(List<int> body) {
      objects.add(body);
      return objects.length;
    }

    // Reserve object 1 (Catalog) and 2 (Pages) placeholders.
    addObj(const []);
    addObj(const []);

    final pageIds = <int>[];
    for (int i = 0; i < pages.length; i++) {
      final p = pages[i];
      final Uint8List imgStream;
      final String filter;
      if (p.jpegBytes != null) {
        imgStream = p.jpegBytes!;
        filter = '/DCTDecode';
      } else {
        imgStream = Uint8List.fromList(ZLibEncoder().convert(p.rgbBytes!));
        filter = '/FlateDecode';
      }

      final imgObjBytes = BytesBuilder()
        ..add(
          latin1.encode(
            '<< /Type /XObject /Subtype /Image '
            '/Width ${p.width} /Height ${p.height} '
            '/ColorSpace /DeviceRGB /BitsPerComponent 8 '
            '/Filter $filter /Length ${imgStream.length} >>\nstream\n',
          ),
        )
        ..add(imgStream)
        ..add(latin1.encode('\nendstream'));
      final imgId = addObj(imgObjBytes.toBytes());

      // Fit page proportionally to A4 width (595 pt) preserving image aspect ratio.
      const double pageW = 595.0;
      final double aspect = p.width > 0 ? p.height / p.width : 1.414;
      final double pageH = (pageW * aspect).clamp(180.0, 1680.0);

      final content = 'q\n'
          '${pageW.toStringAsFixed(2)} 0 0 ${pageH.toStringAsFixed(2)} 0 0 cm\n'
          '/Im0 Do\n'
          'Q\n';
      final contentBytes = latin1.encode(content);
      final contentObj = BytesBuilder()
        ..add(latin1.encode('<< /Length ${contentBytes.length} >>\nstream\n'))
        ..add(contentBytes)
        ..add(latin1.encode('endstream'));
      final contentId = addObj(contentObj.toBytes());

      final pageDict = latin1.encode(
        '<< /Type /Page /Parent 2 0 R '
        '/MediaBox [0 0 ${pageW.toStringAsFixed(2)} ${pageH.toStringAsFixed(2)}] '
        '/Resources << /XObject << /Im0 $imgId 0 R >> >> '
        '/Contents $contentId 0 R >>',
      );
      pageIds.add(addObj(pageDict));
    }

    objects[0] = latin1.encode('<< /Type /Catalog /Pages 2 0 R >>');
    objects[1] = latin1.encode(
      '<< /Type /Pages /Kids [${pageIds.map((id) => '$id 0 R').join(' ')}] '
      '/Count ${pageIds.length} >>',
    );

    final out = BytesBuilder();
    out.add(latin1.encode('%PDF-1.4\n%\xE2\xE3\xCF\xD3\n'));
    final offsets = <int>[0];
    for (int i = 0; i < objects.length; i++) {
      offsets.add(out.length);
      out.add(latin1.encode('${i + 1} 0 obj\n'));
      out.add(objects[i]);
      out.add(latin1.encode('\nendobj\n'));
    }
    final xrefPos = out.length;
    out.add(latin1.encode('xref\n0 ${objects.length + 1}\n'));
    out.add(latin1.encode('0000000000 65535 f \n'));
    for (int i = 1; i < offsets.length; i++) {
      out.add(latin1.encode('${offsets[i].toString().padLeft(10, '0')} 00000 n \n'));
    }
    out.add(
      latin1.encode(
        'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
        'startxref\n$xrefPos\n%%EOF\n',
      ),
    );
    return out.toBytes();
  }
}

/// Converts raw RGBA bytes from [ui.Image.toByteData] into 24-bit RGB bytes
/// composited onto a solid white background for lossless PDF embedding.
Uint8List rgbaToRgbOnWhite(Uint8List rgba) {
  final pixelCount = rgba.length ~/ 4;
  final rgb = Uint8List(pixelCount * 3);
  int si = 0;
  int di = 0;
  for (int p = 0; p < pixelCount; p++) {
    final r = rgba[si++];
    final g = rgba[si++];
    final b = rgba[si++];
    final a = rgba[si++];
    if (a == 255) {
      rgb[di++] = r;
      rgb[di++] = g;
      rgb[di++] = b;
    } else if (a == 0) {
      rgb[di++] = 255;
      rgb[di++] = 255;
      rgb[di++] = 255;
    } else {
      final inv = 255 - a;
      rgb[di++] = (r * a + 255 * inv) ~/ 255;
      rgb[di++] = (g * a + 255 * inv) ~/ 255;
      rgb[di++] = (b * a + 255 * inv) ~/ 255;
    }
  }
  return rgb;
}
