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
        {'type': 'check', 'text': 'Задача выполнена', 'done': true},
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
    expect(raw, matches(RegExp(r'/Subtype\s*/Link\b')));
    expect(raw, contains('https://example.org/inline'));
    expect(raw, contains('https://example.org/card'));
    expect(raw, contains('https://example.org/auto'));
    expect(raw, isNot(matches(RegExp(r'/URI\s*\(file:'))));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(raw).length, greaterThan(1));
    final sample = Platform.environment['MANGO_SAMPLE_PDF'];
    if (sample != null) File(sample).writeAsBytesSync(bytes);
  });
}
