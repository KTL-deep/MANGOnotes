import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/visual_inline.dart';

void main() {
  TextEditingValue atEnd(String text) => TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  test('completed visible shortcuts use native marks without delimiters', () {
    for (final (source, styles) in [
      ('*word*', {'italic'}),
      ('_word_', {'italic'}),
      ('**word**', {'bold'}),
      ('__word__', {'bold'}),
      ('***word***', {'bold', 'italic'}),
      ('~~word~~', {'strike'}),
      ('==word==', {'hl:orange'}),
      ('\x60word\x60', {'mono'}),
    ]) {
      final r = VisualInline.tryComplete(atEnd(source), [])!;
      expect(r.value.text, 'word', reason: source);
      expect(r.value.selection.end, 4);
      expect(r.marks.map((m) => m['s']).toSet(), styles);
      expect(r.marks.every((m) => m['a'] == 0 && m['b'] == 4), isTrue);
      expect(r.continuationStyles, isEmpty);
    }
  });

  test(
    'incomplete delimiter runs and literals are not prematurely transformed',
    () {
      for (final text in [
        '*word',
        '**word*',
        '***word**',
        '__word_',
        '**',
        '* *',
        '~~word~',
        '==word=',
        'foo_bar_',
        r'\*word*',
        r'*word\*',
        '\x60*word*',
        '*word\n*',
        '*word *',
      ]) {
        expect(VisualInline.tryComplete(atEnd(text), []), isNull, reason: text);
      }
    },
  );

  test('active composing range and a selected range are left unchanged', () {
    final text = '**word**';
    expect(
      VisualInline.tryComplete(
        atEnd(text).copyWith(composing: const TextRange(start: 2, end: 6)),
        [],
      ),
      isNull,
    );
    expect(
      VisualInline.tryComplete(
        atEnd(text).copyWith(
          selection: const TextSelection(baseOffset: 2, extentOffset: 6),
        ),
        [],
      ),
      isNull,
    );
  });

  test(
    'translates UTF-16 positions and preserves native marks and trailing text',
    () {
      const source = 'A **😀** Z';
      final r = VisualInline.tryComplete(
        const TextEditingValue(
          text: source,
          selection: TextSelection.collapsed(offset: 8),
        ),
        [
          {'a': 0, 'b': 10, 's': 'italic', 'test': 42},
          {'a': 9, 'b': 10, 's': 'color:red'},
        ],
      )!;
      expect(r.value.text, 'A 😀 Z');
      expect(r.value.selection.end, 4);
      expect(r.marks, [
        {'a': 0, 'b': 6, 's': 'italic', 'test': 42},
        {'a': 5, 'b': 6, 's': 'color:red'},
        {'a': 2, 'b': 4, 's': 'bold'},
      ]);
      expect(r.continuationStyles, {'italic'});
    },
  );

  test('keeps already-styled runs and treats existing code as literal', () {
    expect(
      VisualInline.tryComplete(atEnd('*word*'), [
        {'a': 0, 'b': 6, 's': 'mono'},
      ]),
      isNull,
    );
    expect(
      VisualInline.tryComplete(atEnd('*word*'), [
        {'a': 0, 'b': 6, 's': 'url:https://example.com'},
      ]),
      isNull,
    );
    final r = VisualInline.tryComplete(atEnd('==word=='), [
      {'a': 0, 'b': 8, 's': 'hl:red'},
    ])!;
    expect(r.marks, [
      {'a': 0, 'b': 4, 's': 'hl:orange'},
    ]);
  });
}
