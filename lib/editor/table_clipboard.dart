import 'dart:convert';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

const maxClipboardTableBytes = 2 * 1024 * 1024;
const maxClipboardTableRows = 200;
const maxClipboardTableColumns = 30;
const maxClipboardTableCells = 3000;

class ClipboardTable {
  final List<List<String>> cells;
  final Map<String, Map<String, dynamic>> cellStyles;
  ClipboardTable(this.cells, [this.cellStyles = const {}]);
  Map<String, dynamic> toBlock({required String id}) => {
    'id': id,
    'type': 'table',
    'cells': [for (final row in cells) List<String>.of(row)],
    if (cellStyles.isNotEmpty)
      'cellStyles': {
        for (final e in cellStyles.entries)
          e.key: Map<String, dynamic>.of(e.value),
      },
  };
}

bool _bounded(String s) =>
    s.length <= maxClipboardTableBytes &&
    utf8.encode(s).length <= maxClipboardTableBytes &&
    !s.contains('\u0000');
bool _valid(List<List<String>> rows) =>
    rows.isNotEmpty &&
    rows.length <= maxClipboardTableRows &&
    rows.first.isNotEmpty &&
    rows.first.length <= maxClipboardTableColumns &&
    rows.length * rows.first.length <= maxClipboardTableCells &&
    rows.every((r) => r.length == rows.first.length);

/// Quoted Excel TSV fields preserve embedded delimiters and escaped quotes.
ClipboardTable? parseTsvTable(String raw, {bool requireGrid = true}) {
  if (!_bounded(raw)) return null;
  final rows = <List<String>>[];
  var row = <String>[];
  var field = StringBuffer();
  var state = 0; // start, unquoted, quoted, after quote
  var pending = true;
  bool endField() {
    row.add(field.toString());
    field = StringBuffer();
    state = 0;
    return row.length <= maxClipboardTableColumns;
  }

  bool endRow() {
    if (!endField()) return false;
    rows.add(row);
    row = <String>[];
    return _valid(rows);
  }

  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    pending = true;
    if (state == 2) {
      if (ch == '"') {
        if (i + 1 < raw.length && raw[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          state = 3;
        }
      } else {
        field.write(ch);
      }
    } else if (ch == '\t') {
      if (!endField()) return null;
    } else if (ch == '\r' || ch == '\n') {
      if (ch == '\r' && i + 1 < raw.length && raw[i + 1] == '\n') i++;
      if (!endRow()) return null;
      pending = false;
    } else {
      if (state == 3) return null;
      if (state == 0 && ch == '"') {
        state = 2;
      } else {
        field.write(ch);
        state = 1;
      }
    }
  }
  if (state == 2 || (pending && !endRow()) || !_valid(rows)) return null;
  if (requireGrid) {
    final populatedRows = <int>{}, populatedCols = <int>{};
    var populated = 0;
    for (var r = 0; r < rows.length; r++) {
      for (var c = 0; c < rows[r].length; c++) {
        if (rows[r][c].trim().isNotEmpty) {
          populated++;
          populatedRows.add(r);
          populatedCols.add(c);
        }
      }
    }
    if (populated < 3 || populatedRows.length < 2 || populatedCols.length < 2)
      return null;
  }
  return ClipboardTable(rows);
}

Map<String, String> _css(dom.Element e) {
  final result = <String, String>{};
  for (final d in (e.attributes['style'] ?? '').split(';')) {
    final i = d.indexOf(':');
    if (i > 0)
      result[d.substring(0, i).trim().toLowerCase()] = d
          .substring(i + 1)
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'\s*!important$'), '');
  }
  return result;
}

(bool, bool) _style(dom.Element e, bool b, bool i) {
  if (const {'b', 'strong', 'th'}.contains(e.localName)) b = true;
  if (const {'i', 'em'}.contains(e.localName)) i = true;
  final css = _css(e),
      w = css['font-weight'],
      n = int.tryParse(css['font-weight'] ?? '');
  if (w == 'bold' || w == 'bolder' || (n != null && n >= 600))
    b = true;
  else if (w == 'normal' || w == 'lighter' || n != null)
    b = false;
  final s = css['font-style'];
  if (s == 'italic' || s == 'oblique')
    i = true;
  else if (s == 'normal')
    i = false;
  return (b, i);
}

typedef _Cell = ({String text, Map<String, dynamic> style});
_Cell? _htmlCell(dom.Element cell) {
  var bold = false, italic = false;
  String? align;
  String? verticalAlign;
  final ancestors = <dom.Element>[];
  for (dom.Element? e = cell; e != null; e = e.parent) {
    ancestors.add(e);
    if (e.localName == 'table') break;
  }
  for (final e in ancestors.reversed) {
    (bold, italic) = _style(e, bold, italic);
    final a = _css(e)['text-align'] ?? e.attributes['align']?.toLowerCase();
    if (const {'left', 'center', 'right'}.contains(a)) align = a;
    final v = _css(e)['vertical-align'] ?? e.attributes['valign']?.toLowerCase();
    if (const {'top', 'middle', 'bottom'}.contains(v)) verticalAlign = v;
  }
  final buf = StringBuffer();
  var allBold = true, allItalic = true, any = false, boundary = false;
  bool append(String value, bool b, bool i) {
    if (value.isEmpty) return true;
    if (boundary &&
        buf.isNotEmpty &&
        !buf.toString().endsWith('\n') &&
        !value.startsWith('\n'))
      buf.write('\n');
    boundary = false;
    buf.write(value);
    if (value.trim().isNotEmpty) {
      any = true;
      allBold &= b;
      allItalic &= i;
    }
    return buf.length <= maxClipboardTableBytes;
  }

  bool visit(dom.Node n, bool b, bool i, int depth) {
    if (depth > 64) return false;
    if (n is dom.Text) return append(n.data, b, i);
    if (n is dom.Comment) return true;
    if (n is! dom.Element) return false;
    if (n.localName == 'br') return append('\n', b, i);
    final block = const {'p', 'div', 'pre'}.contains(n.localName);
    if (!block &&
        !const {
          'span',
          'b',
          'strong',
          'i',
          'em',
          'font',
          'a',
          'u',
          's',
          'strike',
          'del',
          'small',
          'big',
          'sub',
          'sup',
          'code',
          'tt',
          'mark',
          'o:p',
          'nobr',
        }.contains(n.localName))
      return false;
    (b, i) = _style(n, b, i);
    if (block && buf.isNotEmpty) boundary = true;
    for (final c in n.nodes) {
      if (!visit(c, b, i, depth + 1)) return false;
    }
    if (block) boundary = true;
    return true;
  }

  for (final n in cell.nodes) {
    if (!visit(n, bold, italic, 0)) return null;
  }
  return (
    text: buf.toString(),
    style: {
      if (any ? allBold : bold) 'bold': true,
      if (any ? allItalic : italic) 'italic': true,
      if (align != null) 'align': align,
      if (verticalAlign == 'middle' || verticalAlign == 'bottom')
        'verticalAlign': verticalAlign,
    },
  );
}

// CF_HTML starts with a text header whose offsets are byte positions in
// UTF-8, not Dart UTF-16 indices. We parse and validate that header separately
// from the inert DOM. Never expand a selected fragment to its surrounding table.
const _startMarker = '<!--StartFragment-->';
const _endMarker = '<!--EndFragment-->';

({int start, int end})? _fragmentMarkers(String document) {
  final start = document.indexOf(_startMarker),
      end = document.indexOf(_endMarker);
  if (start < 0 ||
      end < 0 ||
      end < start + _startMarker.length ||
      document.indexOf(_startMarker, start + 1) >= 0 ||
      document.indexOf(_endMarker, end + 1) >= 0)
    return null;
  return (start: start + _startMarker.length, end: end);
}

String? _clipboardHtmlFragment(String source) {
  final markerPresent =
      source.contains(_startMarker) || source.contains(_endMarker);
  if (!source.startsWith('Version:')) {
    if (!markerPresent) return source;
    final markers = _fragmentMarkers(source);
    return markers == null
        ? null
        : source.substring(markers.start, markers.end);
  }

  final bytes = utf8.encode(source);
  // Discover the ASCII header only before the first HTML markup. The real
  // StartHTML then defines the exact byte-bounded header and document.
  final firstTag = source.indexOf('<');
  if (firstTag < 0 || firstTag > 32768) return null;
  final hint = source.substring(0, firstTag);
  Map<String, int>? offsets(String header) {
    final lines = header.trimRight().split(RegExp(r'\r?\n'));
    if (lines.isEmpty ||
        !RegExp(r'^Version:\s*\d+(?:\.\d+)?$').hasMatch(lines.first))
      return null;
    final result = <String, int>{};
    for (final line in lines.skip(1)) {
      if (line.trim().isEmpty) continue;
      if (line.startsWith('SourceURL:')) continue; // never fetched
      final m = RegExp(
        r'^(StartHTML|EndHTML|StartFragment|EndFragment|StartSelection|EndSelection):\s*(-?\d{1,10})\s*$',
      ).firstMatch(line);
      if (m == null || result.containsKey(m[1])) return null;
      final n = int.tryParse(m[2]!);
      if (n == null || n < -1) return null;
      result[m[1]!] = n;
    }
    if (!const [
      'StartHTML',
      'EndHTML',
      'StartFragment',
      'EndFragment',
    ].every(result.containsKey))
      return null;
    return result;
  }

  final initial = offsets(hint);
  if (initial == null) return null;
  final startHtml = initial['StartHTML']!, endHtml = initial['EndHTML']!;
  // Some producers indicate no context (-1/-1). A complete marker pair
  // plus explicit valid fragment offsets is still sufficient; otherwise reject.
  final noContext = startHtml == -1 && endHtml == -1;
  if (!noContext &&
      (startHtml < 0 ||
          endHtml <= startHtml ||
          endHtml > bytes.length ||
          startHtml > 32768))
    return null;
  final docStart = noContext ? utf8.encode(hint).length : startHtml;
  final docEnd = noContext ? bytes.length : endHtml;
  if (docStart < 0 || docStart >= docEnd) return null;
  final header = utf8.decode(bytes.sublist(0, docStart), allowMalformed: false);
  final parsed = offsets(header);
  if (parsed == null || initial.entries.any((e) => parsed[e.key] != e.value))
    return null;
  if (utf8
      .decode(bytes.sublist(docEnd), allowMalformed: false)
      .trim()
      .isNotEmpty)
    return null;
  final document = utf8.decode(
    bytes.sublist(docStart, docEnd),
    allowMalformed: false,
  );
  final sf = parsed['StartFragment']!, ef = parsed['EndFragment']!;
  if (sf < docStart || ef <= sf || ef > docEnd) return null;
  final result = utf8.decode(bytes.sublist(sf, ef), allowMalformed: false);

  if (document.contains(_startMarker) ||
      document.contains(_endMarker) ||
      noContext) {
    final markers = _fragmentMarkers(document);
    if (markers == null) return null;
    final markerStart =
        docStart + utf8.encode(document.substring(0, markers.start)).length;
    final markerEnd =
        docStart + utf8.encode(document.substring(0, markers.end)).length;
    if (markerStart != sf || markerEnd != ef) return null;
  }
  return result;
}

/// Inert DOM only; ambiguous structures or non-table content fail closed.
ClipboardTable? parseHtmlTable(String source, {String? plainText}) {
  if (!_bounded(source)) return null;
  try {
    final fragment = _clipboardHtmlFragment(source);
    if (fragment == null) return null;
    final parser = html.HtmlParser(fragment, parseMeta: false);
    final doc = parser.parse();
    if (parser.errors.any(
      (e) => !const {
        'expected-doctype-but-got-start-tag',
        'unknown-doctype',
      }.contains(e.errorCode),
    ))
      return null;
    final tables = doc.querySelectorAll('table');
    if (tables.length != 1 || doc.body == null) return null;
    final table = tables.single;
    final stack = <dom.Node>[...doc.body!.nodes];
    var nodes = 0;
    while (stack.isNotEmpty) {
      if (++nodes > 50000) return null;
      final n = stack.removeLast();
      if (identical(n, table) ||
          n is dom.Comment ||
          (n is dom.Text && n.data.trim().isEmpty))
        continue;
      if (n is dom.Element &&
          const {
            'div',
            'span',
            'p',
            'center',
            'section',
            'main',
          }.contains(n.localName)) {
        stack.addAll(n.nodes);
        continue;
      }
      return null;
    }
    final rowNodes = <dom.Element>[];
    bool collect(dom.Element e, int depth) {
      if (depth > 8) return false;
      for (final n in e.nodes) {
        if (n is dom.Comment || (n is dom.Text && n.data.trim().isEmpty))
          continue;
        if (n is! dom.Element) return false;
        if (n.localName == 'tr') {
          rowNodes.add(n);
          if (rowNodes.length > maxClipboardTableRows) return false;
        } else if (!const {
              'thead',
              'tbody',
              'tfoot',
              'colgroup',
              'col',
            }.contains(n.localName) ||
            !collect(n, depth + 1))
          return false;
      }
      return true;
    }

    if (!collect(table, 0)) return null;
    final rows = <List<String>>[];
    final styles = <String, Map<String, dynamic>>{};
    var total = 0;
    for (final tr in rowNodes) {
      final row = <String>[];
      for (final n in tr.nodes) {
        if (n is dom.Comment || (n is dom.Text && n.data.trim().isEmpty))
          continue;
        if (n is! dom.Element || !const {'td', 'th'}.contains(n.localName))
          return null;
        for (final key in ['rowspan', 'colspan']) {
          if (n.attributes.containsKey(key) && n.attributes[key] != '1')
            return null;
        }
        final cell = _htmlCell(n);
        if (cell == null) return null;
        total += cell.text.length;
        if (total > maxClipboardTableBytes ||
            row.length >= maxClipboardTableColumns)
          return null;
        if (cell.style.isNotEmpty)
          styles['${rows.length}:${row.length}'] = cell.style;
        row.add(cell.text);
      }
      rows.add(row);
      if (!_valid(rows)) return null;
    }
    if (!_valid(rows)) return null;
    // Prefer exact rectangular TSV where values agree. Some browsers expose
    // unquoted flattened cells instead: accept their HTML only when *every*
    // flattened value/delimiter can be proven equal, never merely because TSV
    // parsing failed. A mismatched or malformed companion remains ordinary paste.
    if (plainText != null && plainText.isNotEmpty) {
      if (!_bounded(plainText)) return null;
      String comparable(String s) => s
          .replaceAll('\r\n', '\n')
          .replaceAll('\r', '\n')
          .replaceAll('\u00a0', ' ');
      final plain = parseTsvTable(plainText, requireGrid: false);
      if (plain != null &&
          plain.cells.length == rows.length &&
          plain.cells.first.length == rows.first.length) {
        var same = true;
        for (var r = 0; r < rows.length; r++) {
          for (var c = 0; c < rows[r].length; c++) {
            if (comparable(rows[r][c]) != comparable(plain.cells[r][c]))
              same = false;
          }
        }
        if (same) return ClipboardTable(plain.cells, styles);
      }
      final flattened = comparable(rows.map((r) => r.join('\t')).join('\n'));
      final companion = comparable(plainText);
      if (companion != flattened && companion != '$flattened\n') return null;
    }
    return ClipboardTable(rows, styles);
  } on Object {
    return null;
  }
}

String encodeMarkdownTableCell(
  String text, {
  bool bold = false,
  bool italic = false,
}) {
  final out = StringBuffer();
  final start = text.indexOf(RegExp(r'[^ \t]')),
      end = text.lastIndexOf(RegExp(r'[^ \t]'));
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (c == '\n') {
      out.write('<br>');
    } else if (c == '\r') {
      out.write('&#13;');
    } else if (c == '\t') {
      out.write('&#9;');
    } else if (c == ' ' && (start < 0 || i < start || i > end)) {
      out.write('&#32;');
    } else if (c == '&') {
      out.write('&amp;');
    } else if (c == '<') {
      out.write('&lt;');
    } else if (c == '>') {
      out.write('&gt;');
    } else if (RegExp(r'[!-/:-@\[-\x60{-~]').hasMatch(c)) {
      out.write('\\$c');
    } else {
      out.write(c);
    }
  }
  final marker = '${bold ? '**' : ''}${italic ? '*' : ''}';
  return marker.isEmpty ? out.toString() : '$marker$out$marker';
}

List<String>? _splitMarkdownRow(String line) {
  if (line.startsWith('\t') || line.startsWith('    ')) return null;
  final text = line.trim();
  if (text.isEmpty) return null;
  final cells = <String>[];
  var field = StringBuffer(), separators = 0;
  var firstEdge = false, lastEdge = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (c == '\\' && i + 1 < text.length) {
      field.write(c);
      field.write(text[++i]);
      lastEdge = false;
    } else if (c == '|') {
      separators++;
      if (i == 0) firstEdge = true;
      cells.add(field.toString().trim());
      field = StringBuffer();
      lastEdge = i == text.length - 1;
      if (cells.length > maxClipboardTableColumns + 1) return null;
    } else {
      field.write(c);
      lastEdge = false;
    }
  }
  cells.add(field.toString().trim());
  if (separators == 0) return null;
  if (firstEdge) cells.removeAt(0);
  if (lastEdge) cells.removeLast();
  return cells.isNotEmpty && cells.length <= maxClipboardTableColumns
      ? cells
      : null;
}

bool _escaped(String s, int at) {
  var n = 0;
  for (var i = at - 1; i >= 0 && s[i] == '\\'; i--) {
    n++;
  }
  return n.isOdd;
}

_Cell _markdownCell(String input) {
  var text = input;
  var bold = false, italic = false;
  for (final marker in ['***', '___', '**', '__', '*', '_']) {
    if (text.length <= marker.length * 2 ||
        !text.startsWith(marker) ||
        !text.endsWith(marker) ||
        _escaped(text, text.length - marker.length))
      continue;
    final inner = text.substring(marker.length, text.length - marker.length);
    var nested = false;
    for (var i = 0; i <= inner.length - marker.length; i++) {
      if (inner.startsWith(marker, i) && !_escaped(inner, i)) {
        nested = true;
        break;
      }
    }
    if (nested) continue;
    bold = marker.length >= 2;
    italic = marker.length.isOdd;
    text = inner;
    break;
  }
  final out = StringBuffer();
  // Decode escapes and entities in source order so an encoded literal
  // "&lt;br&gt;" or "&amp;lt;" never becomes a second markup layer.
  final entity = RegExp(
    r'&(?:#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{0,31});',
  );
  final br = RegExp(r'<br\s*/?>', caseSensitive: false);
  for (var i = 0; i < text.length; i++) {
    if (text[i] == '\\' &&
        i + 1 < text.length &&
        RegExp(r'[!-/:-@\[-\x60{-~]').hasMatch(text[i + 1])) {
      out.write(text[++i]);
      continue;
    }
    if (text[i] == '&') {
      final m = entity.matchAsPrefix(text, i);
      if (m != null) {
        out.write(html.parseFragment(m[0]!).text ?? m[0]!);
        i = m.end - 1;
        continue;
      }
    }
    if (text[i] == '<') {
      final m = br.matchAsPrefix(text, i);
      if (m != null) {
        out.write('\n');
        i = m.end - 1;
        continue;
      }
    }
    out.write(text[i]);
  }
  return (
    text: out.toString(),
    style: {if (bold) 'bold': true, if (italic) 'italic': true},
  );
}

({ClipboardTable table, int consumed})? parseMarkdownTableAt(
  List<String> lines,
  int start,
) {
  if (start < 0 ||
      start + 1 >= lines.length ||
      !_bounded(lines[start]) ||
      !_bounded(lines[start + 1]))
    return null;
  final header = _splitMarkdownRow(lines[start]),
      sep = _splitMarkdownRow(lines[start + 1]);
  if (header == null || sep == null || header.length != sep.length) return null;
  final align = <String?>[];
  for (final c in sep) {
    if (!RegExp(r'^:?-{3,}:?$').hasMatch(c)) return null;
    align.add(
      c.endsWith(':')
          ? (c.startsWith(':') ? 'center' : 'right')
          : (c.startsWith(':') ? 'left' : null),
    );
  }
  final rows = <List<String>>[];
  final styles = <String, Map<String, dynamic>>{};
  bool append(List<String> cells) {
    if (cells.length != header.length ||
        rows.length >= maxClipboardTableRows ||
        (rows.length + 1) * cells.length > maxClipboardTableCells)
      return false;
    final row = <String>[];
    for (var c = 0; c < cells.length; c++) {
      final cell = _markdownCell(cells[c]);
      final style = {...cell.style, if (align[c] != null) 'align': align[c]};
      if (style.isNotEmpty) styles['${rows.length}:$c'] = style;
      row.add(cell.text);
    }
    rows.add(row);
    return true;
  }

  if (!append(header)) return null;
  var i = start + 2,
      size =
          utf8.encode(lines[start]).length +
          utf8.encode(lines[start + 1]).length;
  if (size > maxClipboardTableBytes) return null;
  while (i < lines.length &&
      lines[i].trim().isNotEmpty &&
      lines[i].contains('|')) {
    if (!_bounded(lines[i])) return null;
    final row = _splitMarkdownRow(lines[i]);
    if (row == null) return null;
    size += utf8.encode(lines[i]).length;
    if (size > maxClipboardTableBytes || !append(row)) return null;
    i++;
  }
  return _valid(rows)
      ? (table: ClipboardTable(rows, styles), consumed: i - start)
      : null;
}
