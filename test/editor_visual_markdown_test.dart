import 'package:folio/models.dart';
import 'package:folio/editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_quote_input_test.dart' show openQuote, enter;

Map<String, dynamic> plain(String id, [String text = '']) => {
  'id': id,
  'type': 'text',
  'text': text,
  'marks': <dynamic>[],
};

Future<void> input(
  WidgetTester tester,
  String value, {
  int? caret,
  TextRange composing = TextRange.empty,
}) async {
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: caret ?? value.length),
      composing: composing,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> type(WidgetTester tester, MarkController c, String text) async {
  for (final char in text.split('')) {
    final s = c.selection;
    final a = s.isValid ? s.start : c.text.length;
    final b = s.isValid ? s.end : c.text.length;
    await input(tester, c.text.replaceRange(a, b, char), caret: a + 1);
  }
}

Future<void> selectBlock(
  WidgetTester tester,
  NoteEditorState editor,
  Map<String, dynamic> b, {
  int? caret,
}) async {
  editor.focus(b['id'] as String).requestFocus();
  await tester.pumpAndSettle();
  final c = editor.controller(b);
  c.selection = TextSelection.collapsed(offset: caret ?? c.text.length);
  await tester.pumpAndSettle();
}

void main() {
  for (final phone in [false, true]) {
    final variant = TargetPlatformVariant.only(
      phone ? TargetPlatform.android : TargetPlatform.windows,
    );
    Future<NoteEditorState> open(WidgetTester tester, Note note) =>
        openQuote(tester, note, phone: phone);

    for (final marker in ['- ', '* ', '+ ', '1. ', '1) ']) {
      testWidgets('Typed "$marker" becomes a visible list; phone=$phone', (
        tester,
      ) async {
        final note = Note(
          id: 'list-test',
          title: 'List fixture',
          blocks: [plain('body')],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.first);
        await type(tester, c, marker);
        expect(note.blocks.single['type'], 'text');
        expect(
          note.blocks.single['list'],
          marker.startsWith('1') ? 'number' : 'bullet',
        );
        expect(c.text, '');
        await type(tester, c, 'first');
        expect(note.blocks.single['text'], 'first');
        await input(tester, 'first\n');
        expect(note.blocks.length, 2);
        expect(note.blocks.last['list'], note.blocks.first['list']);
        expect(note.blocks.last['text'], '');
        await selectBlock(tester, editor, note.blocks.last);
        await input(tester, '\n');
        expect(note.blocks.last['list'], isNull);
        expect(note.blocks.last['text'], '');
        expect(tester.takeException(), isNull);
      }, variant: variant);
    }

    for (final checked in [false, true]) {
      testWidgets(
        'Bullet upgrades to ${checked ? "checked" : "unchecked"} task; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'task-test',
            title: 'Task fixture',
            blocks: [plain('body')],
          );
          final editor = await open(tester, note);
          final c = editor.controller(note.blocks.first);
          await type(tester, c, checked ? '- [x] ' : '- [ ] ');
          expect(note.blocks.single['type'], 'check');
          expect(note.blocks.single['done'], checked);
          expect(note.blocks.single['text'], '');
          await type(tester, c, 'task');
          expect(note.blocks.single['text'], 'task');
          await input(tester, 'task\n');
          expect(note.blocks.last['type'], 'check');
          expect(note.blocks.last['done'], false);
          expect(note.blocks.last['text'], '');
        },
        variant: variant,
      );
    }

    for (final entry in {
      '# ': 'title',
      '## ': 'heading',
      '### ': 'subheading',
    }.entries) {
      testWidgets(
        'Heading ${entry.key} persists only text and native mark; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'heading-test',
            title: 'Heading fixture',
            blocks: [plain('body')],
          );
          final editor = await open(tester, note);
          final c = editor.controller(note.blocks.first);
          await type(tester, c, entry.key);
          expect(note.blocks.single['text'], '');
          await type(tester, c, 'head');
          expect(note.blocks.single['text'], 'head');
          expect(
            note.blocks.single['marks'],
            contains(equals({'a': 0, 'b': 4, 's': entry.value})),
          );
          await input(tester, 'head\n');
          expect(note.blocks.length, 2);
          expect(note.blocks.first['text'], 'head');
          expect(
            note.blocks.first['marks'],
            contains(equals({'a': 0, 'b': 4, 's': entry.value})),
          );
          expect(note.blocks.last['text'], '');
          expect(note.blocks.last['marks'], isEmpty);
        },
        variant: variant,
      );
    }

    testWidgets(
      'Quote prefix removes only marker, exit follows existing rule; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'quote-test',
          title: 'Quote fixture',
          blocks: [plain('body')],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.first);
        await type(tester, c, '> ');
        expect(note.blocks.single['text'], '');
        expect(note.blocks.single['quote'], true);
        await type(tester, c, 'quote');
        expect(note.blocks.single['text'], 'quote');
        await input(tester, 'quote\n');
        expect(note.blocks.single['quote'], true);
        await input(tester, 'quote\n\n');
        expect(note.blocks.single['quote'], true);
        await input(tester, 'quote\n\n\n');
        expect(note.blocks.last['quote'], isNull);
        expect(note.blocks.first['text'], 'quote');
      },
      variant: variant,
    );

    testWidgets(
      'Selection style stays markup-free and undo/redo preserves model; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'format-test',
          title: 'Format fixture',
          blocks: [plain('body', 'alpha beta')],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.first);
        c.selection = const TextSelection(baseOffset: 6, extentOffset: 10);
        await tester.pumpAndSettle();
        editor.format('bold');
        await tester.pumpAndSettle();
        expect(note.blocks.single['text'], 'alpha beta');
        expect(
          note.blocks.single['marks'],
          contains(equals({'a': 6, 'b': 10, 's': 'bold'})),
        );
        editor.undo();
        await tester.pumpAndSettle();
        expect(note.blocks.single['text'], 'alpha beta');
        expect(note.blocks.single['marks'], isEmpty);
        editor.redo();
        await tester.pumpAndSettle();
        expect(note.blocks.single['text'], 'alpha beta');
        expect(
          note.blocks.single['marks'],
          contains(equals({'a': 6, 'b': 10, 's': 'bold'})),
        );
      },
      variant: variant,
    );

    testWidgets(
      'Enter in a formatted list splits marks without changing text; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'split-test',
          title: 'Split fixture',
          blocks: [
            plain('body', 'firstsecond')..addAll({
              'list': 'bullet',
              'marks': [
                {'a': 0, 'b': 5, 's': 'bold'},
                {'a': 5, 'b': 11, 's': 'italic'},
              ],
            }),
          ],
        );
        final editor = await open(tester, note);
        await selectBlock(tester, editor, note.blocks.single, caret: 5);
        await input(tester, 'first\nsecond', caret: 6);
        expect(note.blocks.map((b) => b['text']), ['first', 'second']);
        expect(
          note.blocks.first['marks'],
          contains(equals({'a': 0, 'b': 5, 's': 'bold'})),
        );
        expect(
          note.blocks.last['marks'],
          contains(equals({'a': 0, 'b': 6, 's': 'italic'})),
        );
        expect(note.blocks.last['list'], 'bullet');
      },
      variant: variant,
    );

    testWidgets(
      'IME composing prefix stays literal until commit; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'ime-test',
          title: 'IME fixture',
          blocks: [plain('body')],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.first);
        await input(tester, '- ', composing: const TextRange(start: 0, end: 2));
        expect(note.blocks.single['list'], isNull);
        expect(c.text, '- ');
        expect(c.value.composing, const TextRange(start: 0, end: 2));
        await input(tester, '- ');
        expect(note.blocks.single['list'], 'bullet');
        expect(c.text, '');
      },
      variant: variant,
    );

    for (final entry in {
      '**word**': 'bold',
      '*word*': 'italic',
      '~~word~~': 'strike',
      '==word==': 'hl:orange',
      '\x60word\x60': 'mono',
    }.entries) {
      testWidgets(
        'Typed inline marker ${entry.key} persists only native style; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'inline-test',
            title: 'Inline fixture',
            blocks: [plain('body')],
          );
          final editor = await open(tester, note);
          final c = editor.controller(note.blocks.first);
          await type(tester, c, entry.key.substring(0, entry.key.length - 1));
          expect(
            note.blocks.single['text'],
            entry.key.substring(0, entry.key.length - 1),
          );
          await type(tester, c, entry.key.substring(entry.key.length - 1));
          expect(note.blocks.single['text'], 'word');
          expect(
            note.blocks.single['marks'],
            contains(equals({'a': 0, 'b': 4, 's': entry.value})),
          );
          await type(tester, c, ' after');
          expect(note.blocks.single['text'], 'word after');
          expect(
            note.blocks.single['marks'],
            contains(equals({'a': 0, 'b': 4, 's': entry.value})),
          );
        },
        variant: variant,
      );
    }

    testWidgets(
      'Cyrillic selection keeps native styling when caret goes inside; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'russian-test',
          title: 'Russian fixture',
          blocks: [plain('body')],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.first);
        await input(tester, 'Это важно');
        c.selection = const TextSelection(baseOffset: 4, extentOffset: 9);
        await tester.pumpAndSettle();
        editor.format('bold');
        await tester.pumpAndSettle();
        expect(c.text, 'Это важно');
        expect(
          note.blocks.single['marks'],
          contains(equals({'a': 4, 'b': 9, 's': 'bold'})),
        );
        c.selection = const TextSelection.collapsed(offset: 6);
        await tester.pumpAndSettle();
        expect(c.text, 'Это важно');
        expect(
          note.blocks.single['marks'],
          contains(equals({'a': 4, 'b': 9, 's': 'bold'})),
        );
      },
      variant: variant,
    );

    testWidgets(
      'Nested task inherits depth, then empty Enter unnests/exits; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'nested-task-test',
          title: 'Nested fixture',
          blocks: [
            plain('body', 'parent')..addAll({'type': 'check', 'done': false}),
          ],
        );
        final editor = await open(tester, note);
        final c = editor.controller(note.blocks.first);
        c.selection = const TextSelection.collapsed(offset: 6);
        await input(tester, 'parent\n');
        expect(note.blocks.length, 2);
        await selectBlock(tester, editor, note.blocks.last);
        editor.indent(1);
        await tester.pumpAndSettle();
        expect(note.blocks.last['indent'], 1);
        await input(tester, 'child');
        await input(tester, 'child\n');
        expect(note.blocks.length, 3);
        expect(note.blocks.last['type'], 'check');
        expect(note.blocks.last['indent'], 1);
        await selectBlock(tester, editor, note.blocks.last);
        await input(tester, '\n');
        expect(note.blocks.last['indent'], 0);
        expect(note.blocks.last['type'], 'check');
        await input(tester, '\n');
        expect(note.blocks.last['type'], 'text');
        expect(note.blocks.last['list'], isNull);
        expect(note.blocks.map((b) => b['text']), ['parent', 'child', '']);
      },
      variant: variant,
    );

    for (final marker in ['- ', '# ', '- [ ] ']) {
      testWidgets(
        'Rapid unpumped IME updates preserve first content after "$marker"; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'rapid-test',
            title: 'Rapid fixture',
            blocks: [plain('body')],
          );
          final editor = await open(tester, note);
          final c = editor.controller(note.blocks.first);
          for (final char in (marker + 'word').split('')) {
            final a = c.selection.isValid ? c.selection.start : c.text.length;
            final z = c.selection.isValid ? c.selection.end : c.text.length;
            tester.testTextInput.updateEditingValue(
              TextEditingValue(
                text: c.text.replaceRange(a, z, char),
                selection: TextSelection.collapsed(offset: a + 1),
              ),
            );
            // Allow platform messages/microtasks, but do not wait for a frame.
            await tester.idle();
          }
          await tester.pumpAndSettle();
          expect(note.blocks.single['text'], 'word');
          if (marker == '# ') {
            expect(
              note.blocks.single['marks'],
              contains(equals({'a': 0, 'b': 4, 's': 'title'})),
            );
          } else if (marker == '- [ ] ') {
            expect(note.blocks.single['type'], 'check');
            expect(note.blocks.single['done'], false);
          } else {
            expect(note.blocks.single['list'], 'bullet');
          }
        },
        variant: variant,
      );
    }

    for (final entry in {
      '- ABC': 'bullet',
      '- [ ] FastTask': 'check',
    }.entries) {
      testWidgets(
        'Rapid unpumped multiline conversion preserves preceding bold and content: ${entry.key}; phone=$phone',
        (tester) async {
          final note = Note(
            id: 'rapid-multiline-test',
            title: 'Rapid multiline fixture',
            blocks: [
              plain('body', 'plain')
                ..['marks'] = [
                  {'a': 0, 'b': 5, 's': 'bold'},
                ],
            ],
          );
          final editor = await open(tester, note);
          final c = editor.controller(note.blocks.first);
          c.selection = const TextSelection.collapsed(offset: 5);
          await tester.pumpAndSettle();
          for (final char in ('\n' + entry.key).split('')) {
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
          if (phone) {
            // Android coalesces rapid hardware updates on a new paragraph
            // so no raw keystrokes are discarded before conversion.
            expect(c.text, 'plain\n${entry.key}');
            expect(note.blocks.length, 1);
            expect(note.blocks.single['text'], 'plain\n${entry.key}');
            await tester.pump(const Duration(milliseconds: 180));
          }
          await tester.pumpAndSettle();
          expect(note.blocks.length, 2);
          expect(note.blocks.first['text'], 'plain');
          expect(
            note.blocks.first['marks'],
            contains(equals({'a': 0, 'b': 5, 's': 'bold'})),
          );
          expect(note.blocks.first['list'], isNull);
          expect(
            note.blocks.last['text'],
            entry.value == 'check' ? 'FastTask' : 'ABC',
          );
          if (entry.value == 'check') {
            expect(note.blocks.last['type'], 'check');
            expect(note.blocks.last['done'], false);
          } else {
            expect(note.blocks.last['list'], 'bullet');
          }
        },
        variant: variant,
      );
    }

    testWidgets('Ordinary mid-line syntax stays literal; phone=$phone', (
      tester,
    ) async {
      final note = Note(
        id: 'plain-test',
        title: 'Body fixture',
        blocks: [plain('body')],
      );
      final editor = await open(tester, note);
      final c = editor.controller(note.blocks.first);
      await type(tester, c, 'word - next # comment');
      expect(note.blocks.single['text'], 'word - next # comment');
      expect(note.blocks.single['list'], isNull);
      expect(note.blocks.single['quote'], isNull);
    }, variant: variant);
  }

  testWidgets(
    'Shift+Enter is a soft break in a list and Tab changes nesting',
    (tester) async {
      final note = Note(
        id: 'soft-test',
        title: 'Soft break fixture',
        blocks: [plain('body', 'first')..['list'] = 'bullet'],
      );
      final editor = await openQuote(tester, note);
      await selectBlock(tester, editor, note.blocks.single);
      await enter(tester, soft: true);
      expect(note.blocks.single['text'], 'first\n');
      expect(note.blocks.single['list'], 'bullet');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(note.blocks.single['indent'], 1);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(note.blocks.single['indent'], 0);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
