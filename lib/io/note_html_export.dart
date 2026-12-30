import '../data/attachment_store.dart';
import '../editor/list_table_utils.dart';
import '../editor/rich_text_utils.dart';
import '../models.dart';

class _HtmlListNode {
  _HtmlListNode(this.block, this.index, this.depth);
  final Map<String, dynamic> block;
  final int index;
  final int depth;
  final List<_HtmlListNode> children = [];
}

/// Self-contained, readable note export, with a stylesheet-free clipboard mode.
abstract final class NoteHtmlExport {
  static String toHtml(Note note, {bool fragmentOnly = false}) {
    final body = StringBuffer();
    final titleText = note.title.trim();
    if (titleText.isNotEmpty) {
      body.writeln(
        '<h1 dir="auto">${_escHtml(titleText.isEmpty ? note.effectiveTitle : titleText)}</h1>',
      );
    }
    for (int i = 0; i < note.blocks.length; i++) {
      final b = note.blocks[i];
      if (!fragmentOnly && _listKind(b) != null) {
        final roots = <_HtmlListNode>[];
        final stack = <_HtmlListNode>[];
        var cursor = i;
        for (; cursor < note.blocks.length; cursor++) {
          final current = note.blocks[cursor];
          final depth = ((current['indent'] as num?)?.toInt() ?? 0).clamp(0, 8);
          final kind = _listKind(current);
          while (stack.isNotEmpty && stack.last.depth >= depth) {
            stack.removeLast();
          }
          final nestedPlain =
              kind == null &&
              stack.isNotEmpty &&
              current['type'] == 'text' &&
              current['quote'] != true;
          if (kind == null && !nestedPlain) break;
          final item = _HtmlListNode(current, cursor, depth);
          (stack.isEmpty ? roots : stack.last.children).add(item);
          stack.add(item);
        }
        _writeList(body, roots, note.blocks);
        i = cursor - 1;
        continue;
      }
      switch (b['type']) {
        case 'divider':
          body.writeln('<hr/>');
        case 'check':
          final done = b['done'] == true;
          final indent = ((b['indent'] as int?) ?? 0).clamp(0, 8) * 16;
          final inner = _inlineToHtml(
            (b['text'] as String?) ?? '',
            _marksOf(b),
          );
          body.writeln(
            '<div class="check${done ? ' done' : ''}" dir="${_direction(b)}" style="margin-inline-start:${indent}px;${_alignment(b)}">'
            '${fragmentOnly ? (done ? '☑ ' : '☐ ') : '<span role="checkbox" aria-label="Task / Задача" aria-checked="$done" class="check-icon">${done ? '✓' : ''}</span>'}<span>$inner</span></div>',
          );
        case 'table':
          final cells = (b['cells'] as List?) ?? const [];
          if (cells.isNotEmpty) {
            body.writeln(
              fragmentOnly
                  ? '<table>'
                  : '<div class="table-scroll" tabindex="0" role="region" aria-label="Table / Таблица"><table>',
            );
            final cellStyles = TableUtils.stylesOf(b);
            for (int r = 0; r < cells.length; r++) {
              if (r == 0) body.writeln('<thead>');
              if (r == 1) body.writeln('<tbody>');
              body.writeln('<tr>');
              final tag = r == 0 ? 'th' : 'td';
              final row = cells[r] as List;
              for (int c = 0; c < row.length; c++) {
                final style =
                    cellStyles[TableUtils.key(r, c)] ??
                    const <String, dynamic>{};
                body.writeln(
                  '<$tag${TableUtils.htmlCellAttributes(style, (row[c] ?? '').toString())}>${TableUtils.htmlCellText((row[c] ?? '').toString(), style)}</$tag>',
                );
              }
              body.writeln('</tr>');
              if (r == 0) body.writeln('</thead>');
            }
            if (cells.length > 1) body.writeln('</tbody>');
            body.writeln(fragmentOnly ? '</table>' : '</table></div>');
          }
        case 'link':
          final url = (b['url'] as String?) ?? '';
          final title = (b['title'] as String?)?.trim();
          final desc = (b['description'] as String?)?.trim() ?? '';
          body.writeln(
            '<div class="link-card">${_link(url, _escHtml((title != null && title.isNotEmpty) ? title : url))}'
            '${desc.isNotEmpty ? '<div class="desc">${_escHtml(desc)}</div>' : ''}</div>',
          );
        case 'file':
          final name = (b['name'] as String?) ?? 'attachment';
          final data = b['data'] as String?;
          final isImg = RegExp(
            r'\.(png|jpe?g|gif|webp|bmp)$',
            caseSensitive: false,
          ).hasMatch(name);
          if (isImg && data != null && _validBase64(data)) {
            final mime = AttachmentStore.guessMime(name);
            body.writeln(
              fragmentOnly
                  ? '<p><img src="data:$mime;base64,$data" alt="${_escHtml(name)}"/></p>'
                  : '<figure><img src="data:$mime;base64,$data" alt="${_escHtml(name)}"/>'
                        '<figcaption>${_escHtml(name)}</figcaption></figure>',
            );
          } else {
            body.writeln('<p class="file-chip">📎 ${_escHtml(name)}</p>');
          }
        case 'drawing':
          body.writeln(
            fragmentOnly ? '<p class="muted">[Drawing]</p>' : _drawing(b),
          );
        default:
          final text = (b['text'] as String?) ?? '';
          final marks = _marksOf(b);
          final inner = _inlineToHtml(text, marks);
          final listType = b['list'] as String?;
          final indent = ((b['indent'] as int?) ?? 0).clamp(0, 8) * 16;
          if (b['quote'] == true) {
            body.writeln('<blockquote${_attributes(b)}>$inner</blockquote>');
          } else if (listType != null) {
            final marker = switch (listType) {
              'number' => '${ListUtils.numberFor(note.blocks, i)}.',
              'dash' => '—',
              _ => '•',
            };
            body.writeln(
              '<div class="list-item" dir="${_direction(b)}" style="margin-inline-start:${indent}px;${_alignment(b)}"><span class="marker">$marker</span> <span class="item-text">$inner</span></div>',
            );
          } else {
            final level = SectionTree.levelOf(b);
            if (level == 0 || level == 1) {
              body.writeln('<h2${_attributes(b)}>$inner</h2>');
            } else if (level == 2) {
              body.writeln('<h3${_attributes(b)}>$inner</h3>');
            } else {
              body.writeln(
                '<p${_attributes(b)}>${inner.isEmpty && !fragmentOnly ? '<br>' : inner}</p>',
              );
            }
          }
      }
    }
    if (note.tags.trim().isNotEmpty) {
      body.writeln(
        fragmentOnly
            ? '<div class="tags">${_escHtml(note.tags.trim())}</div>'
            : '<footer class="tags">${note.tags.trim().split(RegExp(r'\s+')).map((tag) => '<span>${_escHtml(tag)}</span>').join()}</footer>',
      );
    }
    if (fragmentOnly) return body.toString();

    final title = _escHtml(
      note.effectiveTitle.isEmpty ? 'Note' : note.effectiveTitle,
    );
    return '''<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>$title</title>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"/>
<style>
$_css
</style>
</head>
<body>
<main><article class="note">
${body.toString()}
</article></main>
</body>
</html>''';
  }

  static String? _listKind(Map<String, dynamic> block) {
    if (block['type'] == 'check') return 'check';
    if (block['type'] != 'text' || block['quote'] == true) return null;
    return switch (block['list']) {
      'number' => 'number',
      'dash' => 'dash',
      'bullet' => 'bullet',
      _ => null,
    };
  }

  /// Serialize native block nesting into actual list structures; a malformed
  /// indent jump becomes one valid nested level, never an empty filler item.
  static void _writeList(
    StringBuffer body,
    List<_HtmlListNode> nodes,
    List<Map<String, dynamic>> blocks,
  ) {
    String? openKind;
    void close() {
      if (openKind != null)
        body.writeln(openKind == 'number' ? '</ol>' : '</ul>');
      openKind = null;
    }

    for (final node in nodes) {
      final b = node.block;
      final kind = _listKind(b);
      final inner = _inlineToHtml((b['text'] as String?) ?? '', _marksOf(b));
      if (kind == null) {
        close();
        body.writeln('<p class="item-text"${_attributes(b)}>$inner</p>');
        _writeList(body, node.children, blocks);
        continue;
      }
      if (kind != openKind) {
        close();
        final tag = kind == 'number' ? 'ol' : 'ul';
        body.writeln('<$tag class="note-list $kind">');
        openKind = kind;
      }
      final value = kind == 'number'
          ? ' value="${ListUtils.numberFor(blocks, node.index)}"'
          : '';
      body.writeln('<li$value${_attributes(b)}>');
      if (kind == 'check') {
        final id = 'mango-task-${node.index}';
        final checked = b['done'] == true ? ' checked' : '';
        final raw = ((b['text'] as String?) ?? '').trim();
        final label = raw.isEmpty ? 'Task / Задача' : raw;
        body.writeln(
          '<div class="check-line"><input type="checkbox" id="$id"$checked aria-label="${_escHtml(label)}"/><label for="$id" class="item-text">$inner</label></div>',
        );
      } else {
        body.writeln('<span class="item-text">$inner</span>');
      }
      _writeList(body, node.children, blocks);
      body.writeln('</li>');
    }
    close();
  }

  static List<Map<String, dynamic>> _marksOf(Map<String, dynamic> b) =>
      (b['marks'] as List? ?? const [])
          .map((m) => Map<String, dynamic>.from(m as Map))
          .toList();

  // Only base64 alphabet is allowed in literal HTML attributes, and only
  // allowlisted raster types enter the data URL (never user-provided SVG/HTML).
  static bool _validBase64(String data) {
    if (data.isEmpty || data.length % 4 != 0) return false;
    var padding = 0;
    for (final c in data.codeUnits) {
      if (c == 61) {
        if (++padding > 2) return false;
      } else if (padding != 0 ||
          !(c >= 65 && c <= 90 ||
              c >= 97 && c <= 122 ||
              c >= 48 && c <= 57 ||
              c == 43 ||
              c == 47)) {
        return false;
      }
    }
    return true;
  }

  static String _direction(Map block) => switch (block['dir']) {
    'rtl' => 'rtl',
    'ltr' => 'ltr',
    _ => 'auto',
  };

  static String _alignment(Map block) => switch (block['align']) {
    'left' => 'text-align:left;',
    'center' => 'text-align:center;',
    'right' => 'text-align:right;',
    'justify' => 'text-align:justify;',
    _ => '',
  };

  static String _attributes(Map block) =>
      ' dir="${_direction(block)}" style="${_alignment(block)}"';

  static String _link(String url, String label) {
    final cleaned = url.trim();
    if (RegExp(r'[\x00-\x20\x7f\\]').hasMatch(cleaned)) return label;
    final parsed = Uri.tryParse(cleaned);
    final safe =
        parsed != null &&
        ((const {'http', 'https'}.contains(parsed.scheme.toLowerCase()) &&
                parsed.host.isNotEmpty) ||
            (parsed.scheme.toLowerCase() == 'mailto' &&
                parsed.path.isNotEmpty));
    return safe
        ? '<a href="${_escHtml(cleaned)}" rel="noreferrer noopener">$label</a>'
        : label;
  }

  static String _color(int argb) =>
      '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  static String _drawing(Map<String, dynamic> block) {
    final strokes = block['strokes'];
    if (strokes is! List) return '';
    final shapes = StringBuffer();
    const width = 640, height = 220;
    for (final stroke in strokes.whereType<Map>()) {
      final points = stroke['points'];
      if (points is! List) continue;
      final size = stroke['width'];
      final sw = size is num && size.isFinite ? size.clamp(0.5, 96) : 2;
      final color = stroke['color'];
      final ink = _color(
        color is num && color.isFinite ? color.toInt() : 0x292721,
      );
      (double, double)? previous;
      for (final point in points.whereType<List>()) {
        if (point.length < 2) continue;
        final x = point[0], y = point[1];
        if (x is! num ||
            y is! num ||
            !x.isFinite ||
            !y.isFinite ||
            x.abs() > 5 ||
            y.abs() > 5)
          continue;
        final px = x.toDouble() * width, py = y.toDouble() * height;
        final pressure = point.length > 2 ? point[2] : null;
        final weight =
            sw *
            (0.5 +
                (pressure is num && pressure.isFinite
                    ? pressure.clamp(0, 1)
                    : 1));
        final old = previous;
        if (old == null) {
          shapes.write(
            '<circle cx="$px" cy="$py" r="${weight / 2}" fill="$ink"/>',
          );
        } else {
          shapes.write(
            '<line x1="${old.$1}" y1="${old.$2}" x2="$px" y2="$py" '
            'stroke="$ink" stroke-width="$weight" stroke-linecap="round"/>',
          );
        }
        previous = (px, py);
      }
    }
    return '<figure class="drawing"><svg role="img" aria-label="Drawing / Рисунок" '
        'viewBox="0 0 $width $height" width="$width" height="$height" '
        'xmlns="http://www.w3.org/2000/svg">$shapes</svg></figure>';
  }

  static const _css = r'''
:root { color-scheme: light; --paper:#fffefa; --canvas:#f3f1ea; --ink:#27251f; --sub:#615e53; --line:#e6e1d5; --accent:#8a5900; }
* { box-sizing:border-box; }
body { margin:0; color:var(--ink); background:var(--canvas); font: 16px/1.65 system-ui,-apple-system,"Segoe UI",sans-serif; overflow-wrap:anywhere; }
main { max-inline-size: 880px; padding: clamp(0px,4vw,36px); margin-inline:auto; }
.note { background:var(--paper); min-block-size: min(75vh, 550px); padding:clamp(24px,6vw,64px); border:1px solid var(--line); border-radius:24px; box-shadow:0 12px 40px #3128150d; }
h1,h2,h3 { line-height:1.22; text-wrap:pretty; }
h1 { margin:0 0 1.15em; font-size:clamp(1.9rem,5vw,2.7rem); letter-spacing:-.04em; }
h2 { font-size:1.42rem; margin:1.45em 0 .45em; }
h3 { font-size:1.17rem; margin:1.3em 0 .45em; }
p { margin:.6em 0; white-space:pre-wrap; }
a { color:var(--accent); text-underline-offset:.2em; }
blockquote { margin: .9em 0; padding:.65em 1em; background:#f7f4e9; border-inline-start:3px solid #d5a840; border-radius:4px 10px 10px 4px; white-space:pre-wrap; }
hr { border:0; height:1.2px; background:var(--line); margin:6px 0; inline-size:100%; }
code { font: .9em ui-monospace,Consolas,monospace; background:#f3f0e8; border-radius:.25em; padding:.1em .25em; }
mark { color:inherit; background:#ffeb9c; border-radius:.15em; }
.check,.list-item { display:flex; gap:.6em; align-items:baseline; margin:.25em 0; white-space:pre-wrap; }
.item-text,.check > span:last-child { flex:1; min-inline-size:0; }
.check.done > span:last-child { color:var(--sub); text-decoration:line-through; }
.check-icon { flex:none; width:1em; height:1em; border:1px solid #ab8126; border-radius:50%; font-size:.96em; line-height:.9; text-align:center; }
.done .check-icon { background:#ebca68; border-color:#ebca68; color:#43310c; }
.marker { flex:none; color:var(--sub); min-inline-size:1em; }
.note-list { margin:.25em 0; padding-inline-start:1.45em; white-space:normal; }
.note-list > li { margin:.2em 0; }
.note-list ul,.note-list ol { margin-block:.15em; }
.note-list.dash { list-style-type:'–  '; }
.note-list.check { display:block; list-style:none; padding-inline-start:0; white-space:normal; }
.note-list .note-list.check { padding-inline-start:1.45em; }
.note-list .item-text { white-space:pre-wrap; overflow-wrap:anywhere; }
.check-line { display:flex; align-items:baseline; gap:.55em; }
.check-line input { flex:none; appearance:auto; accent-color:var(--accent); inline-size:1.05em; block-size:1.05em; margin:0; cursor:pointer; }
.check-line label { flex:1; min-inline-size:0; cursor:pointer; }
.check-line input:focus-visible { outline:2px solid var(--accent); outline-offset:3px; }
li:has(> .check-line > input:checked) .item-text { text-decoration:line-through; color:var(--sub); }

.table-scroll { max-inline-size:100%; overflow-x:auto; margin:1em 0; border:1px solid var(--line); border-radius:12px; }
table { border-collapse:collapse; min-inline-size:100%; }
th,td { min-inline-size:8.5em; overflow-wrap:normal; padding:.55em .75em; text-align:start; border-inline-end:1px solid var(--line); border-block-end:1px solid var(--line); }
th { background:#f7f4e9; }
tr>:last-child { border-inline-end:0; }
tbody tr:last-child>* { border-block-end:0; }
figure { margin:1.1em 0; }
img,svg { display:block; max-inline-size:100%; height:auto; border-radius:12px; }
.drawing svg { background:#fffdf7; border:1px solid var(--line); }
figcaption,.desc { margin-block-start:.4em; color:var(--sub); font-size:.85em; }
.link-card,.file-chip { border:1px solid var(--line); border-radius:12px; padding:.75em .95em; margin:.7em 0; }
.tags { display:flex; flex-wrap:wrap; gap:.5em; border-block-start:1px solid var(--line); padding-block-start:1.15em; margin-block-start:2em; }
.tags span { background:#f7eed1; color:#684701; border-radius:999px; padding:.15em .65em; font-size:.84em; }
@media (max-width:520px) { main { padding:0; } .note { border:0; border-radius:0; min-block-size:100vh; box-shadow:none; } th,td { min-inline-size:0; padding:.45em .55em; } }
@media print { body,.note { background:#fff; } main,.note { padding:0; margin:0; border:0; box-shadow:none; } figure,.link-card,.file-chip,tr { break-inside:avoid; } .table-scroll { overflow:visible; } }
''';

  static String _inlineToHtml(String text, List<Map<String, dynamic>> marks) {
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
        final style = active
            .where((s) => s == 'highlight' || s.startsWith('hl:'))
            .first;
        final color = RichTextCatalog.resolveHighlight(style)?.toARGB32();
        chunk = color == null
            ? '<mark>$chunk</mark>'
            : '<mark style="background:${_color(color)}">$chunk</mark>';
      }
      final colorMark = active.where((s) => s.startsWith('color:')).firstOrNull;
      if (colorMark != null) {
        final color = RichTextCatalog.resolveTextColor(colorMark)?.toARGB32();
        if (color != null)
          chunk = '<span style="color:${_color(color)}">$chunk</span>';
      }
      final fontMark = active.where((s) => s.startsWith('font:')).firstOrNull;
      final sizeMark = active.where((s) => s.startsWith('size:')).firstOrNull;
      final font = fontMark?.substring(5);
      final size = int.tryParse(sizeMark?.substring(5) ?? '');
      final css = [
        if (font != null &&
            font != 'default' &&
            RichTextCatalog.fontFamilies.contains(font))
          'font-family:&#39;$font&#39;,sans-serif',
        if (RichTextCatalog.fontSizes.contains(size)) 'font-size:${size}px',
      ];
      if (css.isNotEmpty)
        chunk = '<span style="${css.join(';')}">$chunk</span>';
      if (urlMark != null) {
        chunk = _link(urlMark.substring(4), chunk);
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
