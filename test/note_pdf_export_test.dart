import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/io/note_exporter.dart';
import 'package:folio/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Selectable Cyrillic, multipage, tables and safe URI links', () async {
    const phrase = 'Кликабельная ссылка.';
    final note = Note(
      id: 'pdf-export-fixture',
      title: 'Выделяемый кириллический текст',
      tags: '#архитектура',
      blocks: [
        {
          'type': 'text',
          'text': phrase,
          'marks': [
            {
              'a': 0,
              'b': phrase.length - 1,
              's': 'url:https://example.org/inline',
            },
            {'a': 0, 'b': 12, 's': 'bold'},
          ],
        },
        {
          'type': 'link',
          'title': 'Карточка ссылки',
          'description': 'Описание карточки',
          'url': 'https://example.org/card',
        },
        {
          'type': 'link',
          'title': 'Запрещённая ссылка',
          'url': 'file:///dangerous.txt',
        },
        {
          'type': 'text',
          'text': 'Section heading',
          'marks': [
            {'a': 0, 'b': 15, 's': 'heading'},
          ],
        },
        {
          'type': 'text',
          'text': 'Bold italic underlined highlight',
          'marks': [
            {'a': 0, 'b': 33, 's': 'bold'},
            {'a': 0, 'b': 33, 's': 'italic'},
            {'a': 0, 'b': 33, 's': 'underline'},
            {'a': 0, 'b': 33, 's': 'hl:green'},
          ],
        },
        {
          'type': 'text',
          'text': 'A long quotation with visual formatting and preserved text',
          'quote': true,
        },
        {'type': 'check', 'text': 'Unchecked task', 'done': false},
        {
          'type': 'text',
          'text': 'Bullet level one',
          'list': 'bullet',
          'indent': 1,
        },
        {'type': 'divider'},
        {'type': 'check', 'text': 'Задача выполнена', 'done': true},
        {
          'type': 'text',
          'text': 'Completed nested child',
          'list': 'number',
          'indent': 1,
        },
        {'type': 'text', 'text': 'Sibling not completed', 'list': 'bullet'},
        {
          'type': 'table',
          'cells': [
            ['Имя', 'Число'],
            ['Ячейка', '42'],
          ],
        },
        {
          'type': 'text',
          'text': List.generate(130, (i) => 'Строка ${i + 1}').join('\n'),
        },
        {
          'type': 'drawing',
          'strokes': [
            {
              'color': 0xff18181b,
              'width': 6,
              'points': [
                [0.1, 0.1, 0.3],
                [0.4, 0.8, 0.6],
                [0.9, 0.2, 1.0],
              ],
            },
          ],
        },
        {'type': 'text', 'text': 'Последний абзац. https://example.org/auto.'},
      ],
    );
    final Uint8List bytes = await NoteExporter.toPdfBytes(note);
    final raw = String.fromCharCodes(bytes);
    expect(raw, startsWith('%PDF-1.'));
    expect(raw, contains('/ToUnicode'));
    expect(raw, contains('Inter'));
    expect(raw, contains('InterItalic-BoldItalic'));
    expect(raw, matches(RegExp(r'/Subtype\s*/Link\b')));
    expect(raw, contains('https://example.org/inline'));
    expect(raw, contains('https://example.org/card'));
    expect(raw, contains('https://example.org/auto'));
    expect(raw, isNot(matches(RegExp(r'/URI\s*\(file:'))));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(raw).length, greaterThan(1));
    final sample = Platform.environment['MANGO_SAMPLE_PDF'];
    if (sample != null) File(sample).writeAsBytesSync(bytes);
  });
  test('Long tables with cell styles remain selectable across pages', () async {
    final note = Note(
      id: 'long-table',
      title: 'Long table',
      blocks: [
        {
          'type': 'table',
          'cells': [
            ['Index', 'Description'],
            ...List.generate(180, (i) => ['${i + 1}', 'Source row ${i + 1}']),
          ],
          'cellStyles': {
            '1:1': {'bold': true, 'italic': true, 'align': 'right'},
          },
        },
      ],
    );
    final bytes = await NoteExporter.toPdfBytes(note);
    final raw = String.fromCharCodes(bytes);
    expect(raw, contains('/ToUnicode'));
    expect(raw, contains('InterItalic-BoldItalic'));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(raw).length, greaterThan(1));
    final sample = Platform.environment['MANGO_SAMPLE_TABLE_PDF'];
    if (sample != null) File(sample).writeAsBytesSync(bytes);
  });
}
