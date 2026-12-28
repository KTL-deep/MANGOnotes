import 'dart:convert';

import 'package:folio/editor.dart';
import 'package:folio/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_quote_input_test.dart' show openQuote;
import 'editor_cross_block_selection_test.dart' show fieldFor;
import 'editor_list_selection_test.dart' show renderOf;

Map<String, dynamic> block(
  String id,
  int indent, {
  String type = 'text',
  String? list,
  bool done = false,
  List<Map<String, dynamic>> marks = const [],
}) => <String, dynamic>{
  'id': id,
  'type': type,
  'text': id,
  'indent': indent,
  if (list != null) 'list': list,
  if (type == 'check') 'done': done,
  'marks': [
    for (final m in marks) {...m},
  ],
};

Map<String, dynamic> byId(Note note, String id) =>
    note.blocks.singleWhere((b) => b['id'] == id);

List<bool> paintedStrike(
  WidgetTester tester,
  NoteEditorState editor,
  Note note,
  String id,
) {
  final finder = fieldFor(editor, byId(note, id));
  expect(finder, findsOneWidget, reason: 'visible native block $id');
  final root = renderOf(tester, finder).text!;
  final result = <bool>[];
  void visit(InlineSpan current, TextStyle inherited) {
    final effective = inherited.merge(current.style);
    if (current is TextSpan) {
      final text = current.text ?? '';
      if (text.isNotEmpty) {
        result.addAll(
          List.filled(
            text.length,
            effective.decoration?.contains(TextDecoration.lineThrough) ?? false,
          ),
        );
      }
      for (final child in current.children ?? const <InlineSpan>[]) {
        visit(child, effective);
      }
    }
  }

  visit(root, const TextStyle());
  expect(result, isNotEmpty, reason: 'rendered characters for $id');
  return result;
}

void expectStrike(
  WidgetTester tester,
  NoteEditorState editor,
  Note note,
  String id,
  bool value,
) {
  expect(
    paintedStrike(tester, editor, note, id),
    everyElement(value),
    reason: 'effective strike for $id',
  );
}

Future<void> tapCheckbox(WidgetTester tester, int index, bool value) async {
  final checkbox = find.byType(Checkbox).at(index);
  await tester.ensureVisible(checkbox);
  expect(tester.widget<Checkbox>(checkbox).value, value);
  await tester.tap(checkbox);
  await tester.pumpAndSettle();
}

void main() {
  for (final phone in [false, true]) {
    final variant = TargetPlatformVariant.only(
      phone ? TargetPlatform.android : TargetPlatform.windows,
    );
    testWidgets(
      'Completed parent toggles child line-through, not persistent marks or nested checkbox; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'check-tree',
          title: 'Checklist tree fixture',
          blocks: [
            block('parent', 1, type: 'check'),
            block('bullet', 2, list: 'bullet'),
            block('number', 2, list: 'number'),
            block('plain', 3),
            block(
              'manual',
              2,
              marks: [
                {'a': 0, 'b': 6, 's': 'strike'},
              ],
            ),
            block('nested', 2, type: 'check'),
            block('nested-text', 3),
            block('sibling', 1, list: 'bullet'),
            block('ancestor', 0),
          ],
        );
        var editor = await openQuote(tester, note, phone: phone);
        editor.lib.autoSortChecklists = false;
        const inherited = [
          'bullet',
          'number',
          'plain',
          'nested-text',
          'nested',
        ];
        for (final id in inherited) {
          expectStrike(tester, editor, note, id, false);
        }
        expectStrike(tester, editor, note, 'manual', true);
        final originalMarks = note.blocks
            .map((b) => jsonEncode(b['marks']))
            .toList();
        await tapCheckbox(tester, 0, false);
        expect(byId(note, 'parent')['done'], true);
        expect(byId(note, 'nested')['done'], false);
        expect(
          tester.widget<Checkbox>(find.byType(Checkbox).at(1)).value,
          false,
        );
        for (final id in [...inherited, 'manual', 'parent']) {
          expectStrike(tester, editor, note, id, true);
        }
        for (final id in ['sibling', 'ancestor']) {
          expectStrike(tester, editor, note, id, false);
        }
        expect(note.blocks.map((b) => jsonEncode(b['marks'])), originalMarks);

        editor.undo();
        await tester.pumpAndSettle();
        expect(byId(note, 'parent')['done'], false);
        expect(byId(note, 'nested')['done'], false);
        for (final id in inherited) {
          expectStrike(tester, editor, note, id, false);
        }
        expectStrike(tester, editor, note, 'manual', true);
        editor.redo();
        await tester.pumpAndSettle();
        expect(byId(note, 'parent')['done'], true);
        for (final id in inherited) {
          expectStrike(tester, editor, note, id, true);
        }
        expect(note.blocks.map((b) => jsonEncode(b['marks'])), originalMarks);

        // Reconstruct from the actual serialized model. No transient UI flag or
        // inherited mark may be required to reconstruct the same strike state.
        final clone = Note(
          id: 'reopen-tree',
          title: 'Reopened tree fixture',
          blocks: (jsonDecode(jsonEncode(note.blocks)) as List)
              .map((b) => Map<String, dynamic>.from(b as Map))
              .toList(),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        editor = await openQuote(tester, clone, phone: phone);
        editor.lib.autoSortChecklists = false;
        for (final id in inherited) {
          expectStrike(tester, editor, clone, id, true);
        }
        await tapCheckbox(tester, 0, true);
        for (final id in inherited) {
          expectStrike(tester, editor, clone, id, false);
        }
        expectStrike(tester, editor, clone, 'manual', true);
        expect(byId(clone, 'nested')['done'], false);
        expect(clone.blocks.map((b) => jsonEncode(b['marks'])), originalMarks);
        expect(tester.takeException(), isNull);
      },
      variant: variant,
    );

    testWidgets(
      'Own nested checkbox completion strikes its children only until same indent; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'nested-scope',
          title: 'Nested scope fixture',
          blocks: [
            block('outer', 0, type: 'check'),
            block('nested', 1, type: 'check'),
            block('grandchild', 2, list: 'number'),
            block('other-child', 1, list: 'bullet'),
            block('next-root', 0, type: 'check'),
          ],
        );
        final editor = await openQuote(tester, note, phone: phone);
        editor.lib.autoSortChecklists = false;
        await tapCheckbox(tester, 1, false);
        expect(byId(note, 'nested')['done'], true);
        expect(byId(note, 'outer')['done'], false);
        expect(byId(note, 'next-root')['done'], false);
        expectStrike(tester, editor, note, 'grandchild', true);
        expectStrike(tester, editor, note, 'other-child', false);
        expectStrike(tester, editor, note, 'outer', false);
        await tapCheckbox(tester, 0, false);
        expectStrike(tester, editor, note, 'other-child', true);
        // Reopening the outer parent must not clear a nested completed checkbox.
        await tapCheckbox(tester, 0, true);
        expect(byId(note, 'nested')['done'], true);
        expectStrike(tester, editor, note, 'grandchild', true);
        expectStrike(tester, editor, note, 'other-child', false);
      },
      variant: variant,
    );

    testWidgets(
      'Auto-sort completed root preserves entire mixed-descendant hierarchy; phone=$phone',
      (tester) async {
        final note = Note(
          id: 'sort-tree',
          title: 'Sort tree fixture',
          blocks: [
            block('first', 0, type: 'check'),
            block('desc-a', 1, list: 'number'),
            block('desc-b', 1, type: 'check'),
            block('desc-c', 2),
            block('second', 0, type: 'check'),
            block('desc-second', 1, list: 'bullet'),
            block('outside', 0),
          ],
        );
        final editor = await openQuote(tester, note, phone: phone);
        editor.lib.autoSortChecklists = true;
        final original = note.blocks.map((b) => b['id']).toList();
        await tapCheckbox(tester, 0, false);
        const sorted = [
          'second',
          'desc-second',
          'first',
          'desc-a',
          'desc-b',
          'desc-c',
          'outside',
        ];
        expect(note.blocks.map((b) => b['id']), sorted);
        expect(byId(note, 'first')['done'], true);
        expect(byId(note, 'desc-b')['done'], false);
        expectStrike(tester, editor, note, 'desc-a', true);
        expectStrike(tester, editor, note, 'desc-c', true);
        expectStrike(tester, editor, note, 'desc-second', false);
        expectStrike(tester, editor, note, 'outside', false);
        editor.undo();
        await tester.pumpAndSettle();
        expect(note.blocks.map((b) => b['id']), original);
        expect(byId(note, 'first')['done'], false);
        editor.redo();
        await tester.pumpAndSettle();
        expect(note.blocks.map((b) => b['id']), sorted);
        expect(byId(note, 'first')['done'], true);
        expect(byId(note, 'desc-b')['done'], false);
      },
      variant: variant,
    );
  }
}
