import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as dom;
import 'package:folio/io/note_exporter.dart';
import 'package:folio/models.dart';

void main() {
  test('standalone note preserves document blocks and offline presentation', () {
    final note = Note(
      id: 'sample',
      title: 'План & идеи',
      tags: '#дела #дом',
      blocks: [
        {
          'type': 'text',
          'id': 'a',
          'text': 'Заметка\nВторая строка',
          'marks': [
            {'a': 0, 'b': 7, 's': 'bold'},
            {'a': 0, 'b': 7, 's': 'hl:blue'},
          ],
        },
        {'type': 'check', 'id': 'b', 'text': 'Сделано', 'done': true},
        {'type': 'text', 'id': 'c', 'text': 'Пункт', 'list': 'number'},
        {
          'type': 'table',
          'id': 'd',
          'cells': [
            ['Колонка'],
            ['Ячейка'],
          ],
        },
        {
          'type': 'drawing',
          'id': 'e',
          'strokes': [
            {
              'color': 0xfff12a45,
              'width': 2,
              'points': [
                [0, 0],
                [.5, .25],
              ],
            },
          ],
        },
        {
          'type': 'file',
          'id': 'f',
          'name': 'picture.png',
          'data':
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a+ZkAAAAASUVORK5CYII=',
        },
      ],
    );
    final html = NoteExporter.toHtml(note);
    for (final needle in [
      '<!DOCTYPE html>',
      'class="note"',
      'name="viewport"',
      'План &amp; идеи',
      '<strong>Заметка</strong>',
      '<br/>Вторая строка',
      'type="checkbox" id="mango-task-1" checked',
      '<ol class="note-list number">',
      '<thead>',
      '<td style="vertical-align:top;">Ячейка</td>',
      'x2="320.0" y2="55.0"',
      'data:image/png;base64,',
      '<figcaption>picture.png</figcaption>',
      '<span>#дела</span>',
    ]) {
      expect(html, contains(needle));
    }
    expect(html, isNot(contains('<script')));
    final fragment = NoteExporter.toHtml(note, fragmentOnly: true);
    expect(fragment, contains('☑'));
    expect(fragment, contains('<strong>Заметка</strong>'));
    expect(fragment, isNot(contains('<style>')));
    expect(fragment, isNot(contains('<!DOCTYPE html>')));
  });

  test(
    'HTML nests native tasks, mixed lists, and plain descendants safely',
    () {
      final note = Note(
        id: 'nested',
        title: 'Nested',
        blocks: [
          {'type': 'check', 'id': 'a', 'text': 'Top <task>', 'done': true},
          {
            'type': 'text',
            'id': 'b',
            'text': 'Number one',
            'list': 'number',
            'indent': 1,
          },
          {
            'type': 'check',
            'id': 'c',
            'text': 'Child',
            'done': false,
            'indent': 2,
          },
          {'type': 'text', 'id': 'd', 'text': 'Detail', 'indent': 3},
          {
            'type': 'text',
            'id': 'e',
            'text': 'Sibling',
            'list': 'number',
            'indent': 1,
          },
          {'type': 'divider', 'id': 'hr'},
          {'type': 'check', 'id': 'f', 'text': 'Outside', 'done': false},
        ],
      );
      final source = NoteExporter.toHtml(note);
      if (Platform.environment['MANGO_HTML_QA'] == '1') {
        File('build/mango-html-qa.html').writeAsStringSync(source);
      }

      final doc = dom.parse(source);
      final inputs = doc.querySelectorAll('input[type=checkbox]');
      expect(inputs.length, 3);
      expect(inputs[0].attributes.containsKey('checked'), isTrue);
      expect(inputs[1].attributes.containsKey('checked'), isFalse);
      expect(inputs[2].attributes.containsKey('checked'), isFalse);
      expect(
        inputs.every((i) => !i.attributes.containsKey('disabled')),
        isTrue,
      );
      expect(inputs.first.attributes['aria-label'], 'Top <task>');
      expect(
        doc
            .querySelectorAll('li > ol > li > ul > li > .check-line input')
            .length,
        1,
      );
      expect(
        doc.querySelectorAll('li > ol > li > ul > li > p').single.text,
        'Detail',
      );
      expect(doc.querySelectorAll('input + label').length, 3);
      expect(doc.querySelectorAll('hr').length, 1);
      expect(
        doc.querySelector('hr')!.nextElementSibling!.querySelector('input'),
        inputs.last,
      );
      expect(source, contains('input:checked) .item-text'));
      expect(source, isNot(contains('<script')));
      expect(note.blocks[0]['done'], isTrue);
      expect(note.blocks[2]['done'], isFalse);
      final fragment = NoteExporter.toHtml(note, fragmentOnly: true);
      expect(fragment, isNot(contains('<input')));
      expect(NoteExporter.toHtml(note), source);
    },
  );

  test(
    'unsafe HTML, link schemes and image payloads are not made executable',
    () {
      final note = Note(
        id: 'safe',
        title: '<script>✍</script>',
        blocks: [
          {
            'type': 'link',
            'id': 'a',
            'url': 'jAvAsCrIpT:alert(1)',
            'title': 'unsafe',
          },
          {'type': 'link', 'id': 'b', 'url': 'https://example.test/?a=1&b=2'},
          {
            'type': 'text',
            'id': 'c',
            'text': 'Click me',
            'marks': [
              {'a': 0, 'b': 8, 's': 'url:data:text/html,<script>'},
            ],
          },
          {
            'type': 'file',
            'id': 'd',
            'name': 'x.png',
            'data': 'x" onerror="alert(1)',
          },
        ],
      );
      for (final fragment in [false, true]) {
        final html = NoteExporter.toHtml(note, fragmentOnly: fragment);
        expect(html, contains('&lt;script&gt;'));
        expect(html, isNot(contains('<script>')));
        expect(html, contains('href="https://example.test/?a=1&amp;b=2"'));
        expect(html, isNot(contains('href="jAvAsCrIpT')));
        expect(html, isNot(contains('href="data:')));
        expect(html, isNot(contains('onerror')));
      }
    },
  );
}
