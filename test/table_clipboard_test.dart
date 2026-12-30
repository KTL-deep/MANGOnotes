import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/table_clipboard.dart';

void main() {
  test('TSV quoting, multiline, trailing empty, malformed and prose', () {
    expect(
      parseTsvTable(
        'A\tB\tC\r\n"x\ty"\t"line\r\nline"\t"say ""Hi"""\r\nz\t\t\r\n',
      )!.cells,
      [
        ['A', 'B', 'C'],
        ['x\ty', 'line\r\nline', 'say "Hi"'],
        ['z', '', ''],
      ],
    );
    for (final s in [
      'A\tB\nC\tD\tE',
      'A\tB\n"x\tD',
      'A\tB\n"x"tail\tD',
      'plain text\nmore',
      'x\ty',
      'x\t\n\t',
    ]) {
      expect(parseTsvTable(s), isNull, reason: s);
    }
    expect(parseTsvTable('x\ty', requireGrid: false)!.cells, [
      ['x', 'y'],
    ]);
    expect(parseTsvTable('x\nz', requireGrid: false)!.cells, [
      ['x'],
      ['z'],
    ]);
  });
  test('HTML entities, break, styles, mixed style', () {
    final t = parseHtmlTable(
      '<table><tr><th align="center">A&amp;B</th><th>B</th></tr><tr><td style="font-style: italic"><b>α</b><br><b>β</b></td><td> x&nbsp; </td></tr></table>',
    )!;
    expect(t.cells, [
      ['A&B', 'B'],
      ['α\nβ', ' x\u00a0 '],
    ]);
    expect(t.cellStyles['0:0'], {'bold': true, 'align': 'center'});
    expect(t.cellStyles['1:0'], {'bold': true, 'italic': true});
    expect(
      parseHtmlTable(
        '<table><tr><td><b>bold</b> plain</td></tr></table>',
      )!.cellStyles,
      isEmpty,
    );
  });
  test('HTML rejects ambiguous or unsafe structures', () {
    for (final s in [
      '<p>intro</p><table><tr><td>A</td></tr></table>',
      '<table><tr><td>A</td></tr></table><table><tr><td>B</td></tr></table>',
      '<table><tr><td><table><tr><td>A</td></tr></table></td></tr></table>',
      '<table><tr><td rowspan="2">A</td></tr></table>',
      '<table><caption>Caption</caption><tr><td>A</td></tr></table>',
      '<table><tr><td>A<img src="x"></td></tr></table>',
      '<table><tr><td>A</td></tr><tr><td>B</td><td>C</td></tr></table>',
      '<table><tr><td>A',
    ]) {
      expect(parseHtmlTable(s), isNull, reason: s);
    }
  });
  test('HTML and agreeing plain TSV preserve exact source value', () {
    final h = '<table><tr><td>A&nbsp;B</td><td>C<br>D</td></tr></table>';
    expect(parseHtmlTable(h, plainText: 'A B\t"C\r\nD"')!.cells, [
      ['A B', 'C\r\nD'],
    ]);
    expect(parseHtmlTable(h, plainText: 'other\tvalues'), isNull);
  });
  test('Markdown edges, escaping, alignment and dimensions', () {
    final t = parseMarkdownTableAt([
      ' **A** | *B* ',
      ' :---: | ---: ',
      r' x\|y | \\\|z ',
      '',
      'prose',
    ], 0)!;
    expect(t.consumed, 3);
    expect(t.table.cells, [
      ['A', 'B'],
      ['x|y', r'\|z'],
    ]);
    expect(t.table.cellStyles['0:0'], {'bold': true, 'align': 'center'});
    expect(t.table.cellStyles['0:1'], {'italic': true, 'align': 'right'});
    expect(parseMarkdownTableAt(['A|B', '---|---', 'C|D|E'], 0), isNull);
    expect(parseMarkdownTableAt(['A|B', '---|---|---'], 0), isNull);
    expect(parseMarkdownTableAt(['A|B', '---|---', 'C'], 0)!.consumed, 2);
  });
  test('Lossless Markdown cell encoding roundtrip', () {
    final value = '  # [x] _ * | \\ &lt; <br>\r\n\tline  ';
    final enc = encodeMarkdownTableCell(value, bold: true, italic: true);
    final t = parseMarkdownTableAt(['| $enc | X |', '| --- | --- |'], 0)!;
    expect(t.table.cells.first.first, value);
    expect(t.table.cellStyles['0:0'], {'bold': true, 'italic': true});
    expect(
      parseMarkdownTableAt([
        '| &amp;lt; | a<br/>b |',
        '| --- | --- |',
      ], 0)!.table.cells,
      [
        ['&lt;', 'a\nb'],
      ],
    );
  });
  test('bounds', () {
    expect(parseTsvTable(List.filled(201, 'x\ty').join('\n')), isNull);
    expect(
      parseTsvTable(
        List.filled(101, List.filled(30, 'x').join('\t')).join('\n'),
      ),
      isNull,
    );
    expect(parseTsvTable('x' * (maxClipboardTableBytes + 1)), isNull);
  });

  test('Windows CF_HTML uses UTF-8 byte offsets, Excel style and exact TSV', () {
    String cf(
      String fragment, {
      String before = '',
      String after = '',
      bool markers = true,
    }) {
      final prefix =
          '<html><head><meta charset="utf-8"></head><body>$before' +
          (markers ? '<!--StartFragment-->' : '');
      final suffix =
          (markers ? '<!--EndFragment-->' : '') + '$after</body></html>';
      String header(int a, int b, int c, int d) =>
          'Version:1.0\r\nStartHTML:${a.toString().padLeft(10, '0')}\r\nEndHTML:${b.toString().padLeft(10, '0')}\r\nStartFragment:${c.toString().padLeft(10, '0')}\r\nEndFragment:${d.toString().padLeft(10, '0')}\r\nSourceURL:https://example.invalid/\r\n';
      final a = utf8.encode(header(0, 0, 0, 0)).length;
      final c = a + utf8.encode(prefix).length;
      final d = c + utf8.encode(fragment).length;
      final b = d + utf8.encode(suffix).length;
      return header(a, b, c, d) + prefix + fragment + suffix;
    }

    const table =
        '<table><tr><td style="font-weight:bold;text-align:right">Журнал</td><td>Цена</td></tr><tr><td>Строка<br>две</td><td>42</td></tr></table>';
    const plain = 'Журнал\tЦена\r\n"Строка\r\nдве"\t42\r\n';
    for (final wrapped in [
      cf(table, before: 'Контекст'),
      cf(table, markers: false),
    ]) {
      final result = parseHtmlTable(wrapped, plainText: plain)!;
      expect(result.cells, [
        ['Журнал', 'Цена'],
        ['Строка\r\nдве', '42'],
      ]);
      expect(result.cellStyles['0:0'], {'bold': true, 'align': 'right'});
    }
    expect(
      parseHtmlTable(
        cf('<tr><td>Ж</td></tr>', before: '<table>', after: '</table>'),
      ),
      isNull,
    );
    expect(
      parseHtmlTable(
        cf(table).replaceFirst(
          RegExp(r'StartFragment:\d+'),
          'StartFragment:0000000001',
        ),
      ),
      isNull,
    );
    expect(
      parseHtmlTable(cf(table).replaceFirst('EndFragment:', 'BogusFragment:')),
      isNull,
    );
  });
  test('Nonempty malformed plain companion requires exact flattened proof', () {
    const table =
        '<table><tr><td>A<br>B</td><td>C</td></tr><tr><td>D</td><td>E</td></tr></table>';
    expect(parseHtmlTable(table, plainText: 'A\nB\tC\nD\tE')!.cells, [
      ['A\nB', 'C'],
      ['D', 'E'],
    ]);
    expect(parseHtmlTable(table, plainText: 'A\nB\tX\nD\tE'), isNull);
    expect(parseHtmlTable(table, plainText: '"unclosed'), isNull);
    expect(parseHtmlTable(table, plainText: 'unrelated prose'), isNull);
  });
}
