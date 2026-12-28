import 'package:folio/models.dart';
import 'package:folio/editor/link_utils.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_quote_input_test.dart' show openQuote;
import 'editor_visual_markdown_test.dart' show plain;

const mixedMarkdown = '''
# Heading
## Section
### Detail
**Bold** _Italic_ ~~Strike~~ `code` [Docs](https://example.test/a)
- Bullet
  + Nested
- [ ] Task
- [x] Done
> Quote
---
```text
literal * code
```
| A | B |
| --- | --- |
| x | y |''';

Future<void> bulkInput(WidgetTester tester, String value, int caret) async {
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: caret),
    ),
  );
  // Native input is delivered as one edit (IME/clipboard transaction);
  // do not simulate per-character typing or call editor.pasteWithMode.
  await tester.pumpAndSettle();
}

void main() {
  for (final phone in [false, true]) {
    final variant = TargetPlatformVariant.only(
      phone ? TargetPlatform.android : TargetPlatform.windows,
    );

    testWidgets(
      'Bulk TextInput paste parses mixed Markdown with suffix and one undo; phone=$phone',
      (tester) async {
        const original = 'BeforeDeleteAfter';
        final note = Note(
          id: 'bulk-md',
          title: 'Existing note',
          blocks: [
            plain('target', original)
              ..['marks'] = [
                {'a': 0, 'b': 6, 's': 'italic'},
                {'a': 12, 'b': 17, 's': 'bold'},
              ],
            plain('unrelated', 'Unrelated'),
          ],
        );
        final editor = await openQuote(tester, note, phone: phone);
        final current = editor.controller(note.blocks.first);
        current.selection = const TextSelection(
          baseOffset: 6,
          extentOffset: 12,
        );
        await tester.pumpAndSettle();
        await bulkInput(
          tester,
          original.replaceRange(6, 12, mixedMarkdown),
          6 + mixedMarkdown.length,
        );

        expect(note.title, 'Existing note');
        expect(note.blocks.map((b) => b['text']), [
          'Before',
          'Heading',
          'Section',
          'Detail',
          'Bold Italic Strike code Docs',
          'Bullet',
          'Nested',
          'Task',
          'Done',
          'Quote',
          null,
          'literal * code',
          null,
          'After',
          'Unrelated',
        ]);
        expect(note.blocks.map((b) => b['type']), [
          'text',
          'text',
          'text',
          'text',
          'text',
          'text',
          'text',
          'check',
          'check',
          'text',
          'divider',
          'text',
          'table',
          'text',
          'text',
        ]);
        expect(note.blocks.first['id'], 'target');
        expect(note.blocks.last['id'], 'unrelated');
        expect(note.blocks.first['marks'], [
          {'a': 0, 'b': 6, 's': 'italic'},
        ]);
        expect(
          note.blocks[1]['marks'],
          contains(equals({'a': 0, 'b': 7, 's': 'title'})),
        );
        expect(
          note.blocks[2]['marks'],
          contains(equals({'a': 0, 'b': 7, 's': 'heading'})),
        );
        expect(
          note.blocks[3]['marks'],
          contains(equals({'a': 0, 'b': 6, 's': 'subheading'})),
        );
        final rich = note.blocks[4];
        for (final mark in [
          {'a': 0, 'b': 4, 's': 'bold'},
          {'a': 5, 'b': 11, 's': 'italic'},
          {'a': 12, 'b': 18, 's': 'strike'},
          {'a': 19, 'b': 23, 's': 'mono'},
        ]) {
          expect(rich['marks'], contains(equals(mark)));
        }
        final link = LinkUtils.extractBlockLinks(rich).single;
        expect(link.displayText, 'Docs');
        expect(link.url, 'https://example.test/a');
        expect(note.blocks[5]['list'], anyOf('dash', 'bullet'));
        expect(note.blocks[6]['list'], 'bullet');
        expect(note.blocks[6]['indent'], 1);
        expect(note.blocks[7]['done'], false);
        expect(note.blocks[8]['done'], true);
        expect(note.blocks[9]['quote'], true);
        expect(note.blocks[11]['marks'], [
          {'a': 0, 'b': 14, 's': 'mono'},
        ]);
        expect(note.blocks[12]['cells'], [
          ['A', 'B'],
          ['x', 'y'],
        ]);
        expect(note.blocks[13]['marks'], [
          {'a': 0, 'b': 5, 's': 'bold'},
        ]);
        expect(editor.activeId, note.blocks[13]['id']);
        expect(
          editor.active?.selection,
          const TextSelection.collapsed(offset: 0),
        );

        editor.undo();
        await tester.pumpAndSettle();
        expect(note.blocks.map((b) => b['id']), ['target', 'unrelated']);
        expect(note.blocks.map((b) => b['text']), [original, 'Unrelated']);
        expect(note.blocks.first['marks'], [
          {'a': 0, 'b': 6, 's': 'italic'},
          {'a': 12, 'b': 17, 's': 'bold'},
        ]);
        editor.redo();
        await tester.pumpAndSettle();
        expect(note.blocks[1]['text'], 'Heading');
        expect(note.blocks[12]['type'], 'table');
        expect(note.blocks[13]['text'], 'After');
      },
      variant: variant,
    );

    testWidgets(
      'Bulk single-line inline paste preserves suffix and is one undo; phone=$phone',
      (tester) async {
        const before = 'Left XX right';
        const raw = '**Bold** _Italic_';
        final note = Note(
          id: 'bulk-inline',
          title: 'Inline fixture',
          blocks: [plain('body', before)],
        );
        final editor = await openQuote(tester, note, phone: phone);
        final c = editor.controller(note.blocks.single);
        c.selection = const TextSelection(baseOffset: 5, extentOffset: 7);
        await tester.pumpAndSettle();
        await bulkInput(tester, before.replaceRange(5, 7, raw), 5 + raw.length);
        expect(note.blocks.single['text'], 'Left Bold Italic right');
        expect(
          note.blocks.single['marks'],
          contains(equals({'a': 5, 'b': 9, 's': 'bold'})),
        );
        expect(
          note.blocks.single['marks'],
          contains(equals({'a': 10, 'b': 16, 's': 'italic'})),
        );
        expect(
          editor.active?.selection,
          const TextSelection.collapsed(offset: 16),
        );
        editor.undo();
        await tester.pumpAndSettle();
        expect(note.blocks.single['text'], before);
        expect(note.blocks.single['marks'], isEmpty);
      },
      variant: variant,
    );

    for (final raw in [
      'First ordinary line\nSecond ordinary line',
      r'C:\work\my_file_name.md',
      'const foo_bar_baz = 1;',
      '-- Literal text',
    ]) {
      testWidgets(
        'Bulk literal text is not reinterpreted as Markdown: $raw; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'bulk-literal',
            title: 'Literal fixture',
            blocks: [plain('body')],
          );
          final editor = await openQuote(tester, note, phone: phone);
          editor.lib.typographicReplacements = false;
          await bulkInput(tester, raw, raw.length);
          expect(note.blocks.single['type'], 'text');
          expect(note.blocks.single['list'], isNull);
          expect(note.blocks.single['text'], raw);
          expect(note.blocks.single['marks'], isEmpty);
        },
        variant: variant,
      );
    }

    testWidgets(
      'Bulk insertion into code-styled content stays literal; phone=$phone',
      (tester) async {
        const before = 'code';
        const raw = '\n# not heading\n**raw**';
        final note = Note(
          id: 'bulk-code',
          title: 'Code fixture',
          blocks: [
            plain('body', before)
              ..['marks'] = [
                {'a': 0, 'b': 4, 's': 'mono'},
              ],
          ],
        );
        final editor = await openQuote(tester, note, phone: phone);
        final c = editor.controller(note.blocks.single);
        c.selection = const TextSelection.collapsed(offset: 4);
        await tester.pumpAndSettle();
        await bulkInput(tester, before + raw, before.length + raw.length);
        expect(note.blocks.single['type'], 'text');
        expect(note.blocks.single['text'], before + raw);
        expect(
          note.blocks.single['marks'],
          everyElement(containsPair('s', 'mono')),
        );
      },
      variant: variant,
    );
  }
}
