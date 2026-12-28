import 'dart:io';
import 'package:folio/models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_markdown_paste_test.dart' show openEditor, both;
import 'editor_list_selection_test.dart' show ctrl;
import 'editor_visual_markdown_test.dart' show plain;

void main() {
  final richTransport = Platform.isWindows || Platform.isAndroid;
  testWidgets(
    'Raw Markdown wins over flattened rendered HTML flavor',
    (tester) async {
      final note = Note(id: 'rendered-html', title: 'Markdown fixture');
      final editor = await openEditor(
        tester,
        note,
        clipboard: () => '# Heading\n\n- [x] **Done**\n- [ ] Next',
        html: () => '<h1>Heading</h1><p>Done Next</p>',
      );
      await ctrl(tester, LogicalKeyboardKey.keyV);
      expect(note.blocks.map((b) => b['text']), ['Heading', 'Done', 'Next']);
      expect(note.blocks.map((b) => b['type']), ['text', 'check', 'check']);
      expect(note.blocks[1]['done'], true);
      expect(note.blocks[2]['done'], false);
      expect(
        note.blocks[1]['marks'],
        contains(equals({'a': 0, 'b': 4, 's': 'bold'})),
      );
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.single['text'], '');
    },
    variant: both,
    skip: !richTransport,
  );

  testWidgets(
    'Truncated rich HTML never discards plain multiline clipboard',
    (tester) async {
      final note = Note(
        id: 'truncated-html',
        title: 'Plain fixture',
        blocks: [plain('body', 'BeforeDeleteAfter')],
      );
      final editor = await openEditor(
        tester,
        note,
        clipboard: () => 'First line\nSecond line\nThird line',
        html: () => '<p><b>First line</b></p>',
      );
      final c = editor.controller(note.blocks.single);
      c.selection = const TextSelection(baseOffset: 6, extentOffset: 12);
      await tester.pumpAndSettle();
      await ctrl(tester, LogicalKeyboardKey.keyV);
      expect(
        note.blocks.single['text'],
        'BeforeFirst line\nSecond line\nThird lineAfter',
      );
      expect(note.blocks.single['marks'], isEmpty);
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.single['text'], 'BeforeDeleteAfter');
    },
    variant: both,
    skip: !richTransport,
  );

  testWidgets(
    'HTML-only fallback preserves block separation and discards non-content tags',
    (tester) async {
      final note = Note(id: 'html-only', title: 'HTML fixture');
      await openEditor(
        tester,
        note,
        clipboard: () => '',
        html: () =>
            '<h2>One</h2><p><strong>Two</strong></p><script>NO_SCRIPT</script><style>NO_STYLE</style><iframe>NO_FRAME</iframe>',
      );
      await ctrl(tester, LogicalKeyboardKey.keyV);
      final text = note.blocks.map((b) => b['text'] ?? '').join('\n');
      expect(text, contains('One\nTwo'));
      expect(text, isNot(contains('NO_')));
      expect(
        note.blocks.expand((b) => b['marks'] as List),
        contains(predicate((m) => m is Map && m['s'] == 'bold')),
      );
    },
    variant: both,
    skip: !richTransport,
  );

  testWidgets(
    'Empty script-only HTML cannot delete the selected text',
    (tester) async {
      final note = Note(
        id: 'empty-html',
        title: 'Empty fixture',
        blocks: [plain('body', 'Keep me')],
      );
      final editor = await openEditor(
        tester,
        note,
        clipboard: () => '',
        html: () => '<script>NO_SCRIPT</script><style>NO_STYLE</style>',
      );
      editor.controller(note.blocks.single).selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 7,
      );
      await tester.pumpAndSettle();
      await ctrl(tester, LogicalKeyboardKey.keyV);
      expect(note.blocks.single['text'], 'Keep me');
      expect(note.blocks.single['marks'], isEmpty);
    },
    variant: both,
    skip: !richTransport,
  );
}
