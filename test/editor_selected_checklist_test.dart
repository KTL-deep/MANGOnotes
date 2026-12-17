import 'package:folio/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_cross_block_selection_test.dart' show fieldFor, paragraph;
import 'editor_list_selection_test.dart' show openFixture, dragSelection;

void main() {
  testWidgets('Checklist toolbar changes only the selected logical lines', (tester) async {
    const body = 'Keep before\nFirst task\nSecond task\nKeep after';
    final note = Note(id: 'selected-checklist', title: 'Selection fixture', blocks: [
      paragraph('body', body),
      paragraph('other', 'Another paragraph'),
    ]);
    final editor = await openFixture(tester, note);
    final field = fieldFor(editor, note.blocks.first);
    await tester.tap(field);
    tester.widget<TextField>(field).controller!.selection = TextSelection(
      baseOffset: body.indexOf('First task') + 2,
      extentOffset: body.indexOf('Keep after'),
    );
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('focus-checklist'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(note.blocks.map((b) => b['type']), ['text', 'check', 'check', 'text', 'text']);
    expect(note.blocks.map((b) => b['text']), ['Keep before', 'First task', 'Second task', 'Keep after', 'Another paragraph']);
    editor.undo();
    await tester.pumpAndSettle();
    expect(note.blocks.map((b) => b['text']), [body, 'Another paragraph']);
  }, variant: TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.android}));

  testWidgets('Mouse selection across separate paragraphs excludes adjacent text', (tester) async {
    final note = Note(id: 'checklist-blocks', title: 'Blocks fixture', blocks: [
      paragraph('before', 'Keep before'),
      paragraph('first', 'First task'),
      paragraph('second', 'Second task'),
      paragraph('after', 'Keep after'),
    ]);
    final editor = await openFixture(tester, note);
    await dragSelection(tester, fieldFor(editor, note.blocks[1]), 2,
        fieldFor(editor, note.blocks[2]), 5);
    await tester.tap(find.byKey(const ValueKey('focus-checklist')));
    await tester.pumpAndSettle();
    expect(note.blocks.map((b) => b['type']), ['text', 'check', 'check', 'text']);
    expect(note.blocks.map((b) => b['text']), ['Keep before', 'First task', 'Second task', 'Keep after']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Continuous editor applies a checklist to selected lines only', (tester) async {
    const lines = ['Keep before', 'First task', 'Second task', 'Keep after'];
    final note = Note(id: 'continuous-checklist', title: 'Continuous fixture',
        blocks: [for (var i = 0; i < lines.length; i++) paragraph('row-$i', lines[i])]);
    await openFixture(tester, note);
    await tester.tap(find.byKey(const ValueKey('continuous-document-mode')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('continuous-document-field'));
    final c = tester.widget<TextField>(field).controller!;
    c.selection = TextSelection(baseOffset: c.text.indexOf('First task'), extentOffset: c.text.indexOf('Keep after'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('continuous-checklist')));
    await tester.pumpAndSettle();
    expect(note.blocks.map((b) => b['text']), lines);
    expect(note.blocks.map((b) => b['type']), ['text', 'check', 'check', 'text']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
