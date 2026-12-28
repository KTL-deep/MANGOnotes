import 'package:folio/editor.dart';
import 'package:folio/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_quote_input_test.dart' show openQuote;
import 'editor_visual_markdown_test.dart' show plain, type, selectBlock;

Future<void> toolbarCheck(WidgetTester tester) async {
  final f = find.byKey(const ValueKey('focus-checklist'));
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void expectTask(
  Map<String, dynamic> b,
  String text, {
  int indent = 0,
  bool done = false,
}) {
  expect(b['type'], 'check');
  expect(b['text'], text);
  expect(b['list'], isNull);
  expect(b['done'], done);
  expect(b['indent'] ?? 0, indent);
}

void expectCaret(NoteEditorState editor, Map<String, dynamic> b, int position) {
  expect(editor.activeId, b['id']);
  expect(editor.focus(b['id'] as String).hasFocus, true);
  expect(
    editor.controller(b).selection,
    TextSelection.collapsed(offset: position),
  );
}

Future<void> fastType(
  WidgetTester tester,
  MarkController c,
  String value,
) async {
  for (final char in value.split('')) {
    final a = c.selection.isValid ? c.selection.start : c.text.length;
    final z = c.selection.isValid ? c.selection.end : c.text.length;
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: c.text.replaceRange(a, z, char),
        selection: TextSelection.collapsed(offset: a + 1),
      ),
    );
    await tester.idle();
  }
}

void main() {
  for (final phone in [false, true]) {
    final variant = TargetPlatformVariant.only(
      phone ? TargetPlatform.android : TargetPlatform.windows,
    );
    Future<NoteEditorState> open(WidgetTester tester, Note note) =>
        openQuote(tester, note, phone: phone);

    for (final text in ['', 'Task body']) {
      testWidgets(
        'Checklist toolbar converts current single line in place: "$text"; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'toolbar-inplace',
            title: 'Toolbar in-place fixture',
            blocks: [
              plain('before', 'Before'),
              plain('body', text),
              plain('after', 'After'),
            ],
          );
          if (text.isNotEmpty) {
            note.blocks[1]['marks'] = [
              {'a': 0, 'b': 4, 's': 'bold'},
            ];
          }
          final editor = await open(tester, note);
          final pos = text.isEmpty ? 0 : 4;
          await selectBlock(tester, editor, note.blocks[1], caret: pos);
          await toolbarCheck(tester);
          expect(note.blocks.length, 3);
          expect(note.blocks.map((b) => b['id']), ['before', 'body', 'after']);
          expectTask(note.blocks[1], text);
          expect(
            note.blocks[1]['marks'],
            text.isEmpty
                ? []
                : [
                    {'a': 0, 'b': 4, 's': 'bold'},
                  ],
          );
          expectCaret(editor, note.blocks[1], pos);
          editor.undo();
          await tester.pumpAndSettle();
          expect(note.blocks[1]['type'], 'text');
          expect(note.blocks[1]['text'], text);
          expect(note.blocks.map((b) => b['id']), ['before', 'body', 'after']);
          editor.redo();
          await tester.pumpAndSettle();
          expectTask(note.blocks[1], text);
          expect(note.blocks.map((b) => b['id']), ['before', 'body', 'after']);
        },
        variant: variant,
      );
    }

    testWidgets(
      'Checklist toolbar selects current logical line only, preserves all marks; phone=$phone',
      (tester) async {
        const body = 'Lead\nTarget\nTail';
        final note = Note(
          id: 'toolbar-split',
          title: 'Toolbar split fixture',
          blocks: [
            plain('before', 'Before'),
            plain('body', body)
              ..['marks'] = [
                {'a': 0, 'b': 4, 's': 'bold'},
                {'a': 5, 'b': 11, 's': 'italic'},
                {'a': 12, 'b': 16, 's': 'underline'},
              ],
            plain('after', 'After'),
          ],
        );
        final editor = await open(tester, note);
        await selectBlock(tester, editor, note.blocks[1], caret: 8);
        await toolbarCheck(tester);
        expect(note.blocks.map((b) => b['text']), [
          'Before',
          'Lead',
          'Target',
          'Tail',
          'After',
        ]);
        expect(note.blocks.map((b) => b['type']), [
          'text',
          'text',
          'check',
          'text',
          'text',
        ]);
        expectTask(note.blocks[2], 'Target');
        expect(note.blocks.first['id'], 'before');
        expect(note.blocks.last['id'], 'after');
        expect(note.blocks[1]['marks'], [
          {'a': 0, 'b': 4, 's': 'bold'},
        ]);
        expect(note.blocks[2]['marks'], [
          {'a': 0, 'b': 6, 's': 'italic'},
        ]);
        expect(note.blocks[3]['marks'], [
          {'a': 0, 'b': 4, 's': 'underline'},
        ]);
        expectCaret(editor, note.blocks[2], 3);
        editor.undo();
        await tester.pumpAndSettle();
        expect(note.blocks.map((b) => b['text']), ['Before', body, 'After']);
        expect(note.blocks[1]['marks'], [
          {'a': 0, 'b': 4, 's': 'bold'},
          {'a': 5, 'b': 11, 's': 'italic'},
          {'a': 12, 'b': 16, 's': 'underline'},
        ]);
        editor.redo();
        await tester.pumpAndSettle();
        expect(note.blocks.map((b) => b['text']), [
          'Before',
          'Lead',
          'Target',
          'Tail',
          'After',
        ]);
        expectTask(note.blocks[2], 'Target');
      },
      variant: variant,
    );

    testWidgets(
      'Checklist toolbar converts blank logical line and retains surrounding paragraphs; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'blank-line',
          title: 'Blank line fixture',
          blocks: [plain('body', 'Lead\n\nTail')],
        );
        final editor = await open(tester, note);
        await selectBlock(tester, editor, note.blocks.first, caret: 5);
        await toolbarCheck(tester);
        expect(note.blocks.map((b) => b['text']), ['Lead', '', 'Tail']);
        expect(note.blocks.map((b) => b['type']), ['text', 'check', 'text']);
        expectCaret(editor, note.blocks[1], 0);
        final c = editor.controller(note.blocks[1]);
        await type(tester, c, 'Task');
        expectTask(note.blocks[1], 'Task');
        expect(note.blocks.last['text'], 'Tail');
      },
      variant: variant,
    );

    for (final kind in ['bullet', 'number']) {
      testWidgets(
        'Toolbar converts existing indented $kind without insertion; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'nested-list',
            title: 'Existing list fixture',
            blocks: [
              plain('first', 'First'),
              plain('item', 'Existing')..addAll({
                'list': kind,
                'indent': 2,
                'marks': [
                  {'a': 0, 'b': 3, 's': 'italic'},
                ],
              }),
              plain('last', 'Last'),
            ],
          );
          final editor = await open(tester, note);
          await selectBlock(tester, editor, note.blocks[1], caret: 3);
          await toolbarCheck(tester);
          expect(note.blocks.map((b) => b['id']), ['first', 'item', 'last']);
          expectTask(note.blocks[1], 'Existing', indent: 2);
          expect(note.blocks[1]['marks'], [
            {'a': 0, 'b': 3, 's': 'italic'},
          ]);
          expectCaret(editor, note.blocks[1], 3);
        },
        variant: variant,
      );
    }

    testWidgets(
      'Toolbar turns selected logical lines into tasks independent of others; phone=$phone',
      (tester) async {
        const text = 'Before\nTask one\nTask two\nAfter';
        final note = Note(
          id: 'selected-lines',
          title: 'Selected lines fixture',
          blocks: [
            plain('body', text)
              ..['marks'] = [
                {'a': 7, 'b': 15, 's': 'bold'},
                {'a': 16, 'b': 24, 's': 'italic'},
              ],
            plain('other', 'Other'),
          ],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.first);
        c.selection = const TextSelection(baseOffset: 9, extentOffset: 25);
        await tester.pumpAndSettle();
        await toolbarCheck(tester);
        expect(note.blocks.map((b) => b['text']), [
          'Before',
          'Task one',
          'Task two',
          'After',
          'Other',
        ]);
        expect(note.blocks.map((b) => b['type']), [
          'text',
          'check',
          'check',
          'text',
          'text',
        ]);
        expect(note.blocks[1]['marks'], [
          {'a': 0, 'b': 8, 's': 'bold'},
        ]);
        expect(note.blocks[2]['marks'], [
          {'a': 0, 'b': 8, 's': 'italic'},
        ]);
        editor.undo();
        await tester.pumpAndSettle();
        expect(note.blocks.map((b) => b['text']), [text, 'Other']);
        editor.redo();
        await tester.pumpAndSettle();
        expect(note.blocks.map((b) => b['type']), [
          'text',
          'check',
          'check',
          'text',
          'text',
        ]);
      },
      variant: variant,
    );

    for (final entry in {
      '- ': 'bullet',
      '* ': 'bullet',
      '+ ': 'bullet',
      '- [ ] ': 'check',
      '- [x] ': 'checked',
      '* [ ] ': 'check',
      '* [x] ': 'checked',
      '+ [ ] ': 'check',
      '+ [x] ': 'checked',
    }.entries) {
      testWidgets(
        'Shortcut "${entry.key}" renders native block and removes marker; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'check-marker',
            title: 'Shortcut fixture',
            blocks: [plain('body')],
          );
          final editor = await open(tester, note);
          final c = editor.controller(note.blocks.single);
          await type(tester, c, entry.key);
          expect(c.text, '');
          await type(tester, c, 'Text');
          if (entry.value == 'bullet') {
            expect(note.blocks.single['type'], 'text');
            expect(note.blocks.single['list'], 'bullet');
            expect(note.blocks.single['text'], 'Text');
          } else {
            expectTask(
              note.blocks.single,
              'Text',
              done: entry.value == 'checked',
            );
          }
          expectCaret(editor, note.blocks.single, 4);
        },
        variant: variant,
      );
    }

    testWidgets(
      'Fast IME standard task shortcut keeps every subsequent character; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'rapid-marker',
          title: 'Rapid task fixture',
          blocks: [plain('body')],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.single);
        await fastType(tester, c, '- [ ] FastTask');
        await tester.pumpAndSettle();
        expectTask(note.blocks.single, 'FastTask');
      },
      variant: variant,
    );

    testWidgets(
      'Fast IME after preceding line preserves bold lead and entire task; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'rapid-multi-marker',
          title: 'Rapid multiline task fixture',
          blocks: [
            plain('body', 'plain')
              ..['marks'] = [
                {'a': 0, 'b': 5, 's': 'bold'},
              ],
          ],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.single);
        c.selection = const TextSelection.collapsed(offset: 5);
        await tester.pumpAndSettle();
        await fastType(tester, c, '\n- [ ] FastTask');
        if (phone) {
          expect(c.text, 'plain\n- [ ] FastTask');
          expect(note.blocks.single['text'], 'plain\n- [ ] FastTask');
          await tester.pump(const Duration(milliseconds: 180));
        }
        await tester.pumpAndSettle();
        expect(note.blocks.length, 2);
        expect(note.blocks.first['text'], 'plain');
        expect(note.blocks.first['marks'], [
          {'a': 0, 'b': 5, 's': 'bold'},
        ]);
        expectTask(note.blocks.last, 'FastTask');
      },
      variant: variant,
    );

    testWidgets(
      'Nonstandard double hyphen prefix remains literal without typography; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'literal-double-prefix',
          title: 'Literal double prefix fixture',
          blocks: [plain('body')],
        );
        final editor = await open(tester, note);
        editor.lib.typographicReplacements = false;
        final controller = editor.controller(note.blocks.single);
        await fastType(tester, controller, '-- Literal text');
        await tester.pumpAndSettle();
        expect(note.blocks.single['type'], 'text');
        expect(note.blocks.single['list'], isNull);
        expect(note.blocks.single['text'], '-- Literal text');
      },
      variant: variant,
    );
    testWidgets(
      'Nonstandard double hyphen does not create a task with default typography; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'literal-default-typography',
          title: 'Default typography fixture',
          blocks: [plain('body')],
        );
        final editor = await open(tester, note);
        final controller = editor.controller(note.blocks.single);
        await type(tester, controller, '-- Literal text');
        expect(note.blocks.single['type'], 'text');
        expect(note.blocks.single['list'], isNull);
        expect(note.blocks.single['text'].toString(), endsWith('Literal text'));
      },
      variant: variant,
    );
    testWidgets(
      'Two hyphens in ordinary middle of paragraph never create checkbox; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'literal-hyphen',
          title: 'Literal text fixture',
          blocks: [plain('body')],
        );
        final editor = await open(tester, note);
        editor.lib.typographicReplacements = false;
        final c = editor.controller(note.blocks.single);
        await type(tester, c, 'Word -- description');
        expect(note.blocks.single['type'], 'text');
        expect(note.blocks.single['list'], isNull);
        expect(note.blocks.single['text'], 'Word -- description');
      },
      variant: variant,
    );
  }
  testWidgets(
    'Existing Ctrl+Shift+U checks and unchecks current task without adding blocks',
    (tester) async {
      final note = Note(
        id: 'toggle-hotkey',
        title: 'Task hotkey fixture',
        blocks: [
          plain('task', 'Todo')..addAll({'type': 'check', 'done': false}),
        ],
      );
      final editor = await openQuote(tester, note);
      await selectBlock(tester, editor, note.blocks.single, caret: 2);
      for (final done in [true, false]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyU);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expectTask(note.blocks.single, 'Todo', done: done);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
