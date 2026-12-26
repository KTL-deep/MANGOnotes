import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'editor_cross_block_selection_test.dart' show paragraph, fieldFor;
import 'editor_list_selection_test.dart' show renderOf;

Future<void> rightClickWord(
  WidgetTester tester,
  Finder field,
  int start,
  int end,
) async {
  final render = renderOf(tester, field);
  final box = render
      .getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: end))
      .first;
  final mouse = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryButton,
  );
  await mouse.down(render.localToGlobal(box.toRect().center));
  await mouse.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Windows secondary click replaces exact marked occurrence and preserves undo/redo',
    (tester) async {
      final lib = Library()..autoCorrect = false;
      addTearDown(lib.dispose);
      final b = paragraph('words', 'wrng wrng привет превет')
        ..['marks'] = [
          {'a': 5, 'b': 9, 's': 'bold'},
          {'a': 5, 'b': 9, 's': 'url:https://example.test/'},
        ]
        ..['list'] = 'bullet';
      final note = Note(
        id: 'spelling',
        blocks: [b, paragraph('other', 'Unchanged paragraph')],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: NoteEditor(note: note, lib: lib, changed: () {}),
          ),
        ),
      );
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      final ctrl = editor.controller(b);
      final original = ctrl.text;
      ctrl.setSpellingIssues(original, [
        {
          'start': 0,
          'length': 4,
          'suggestions': ['wrong'],
        },
        {
          'start': 5,
          'length': 4,
          'suggestions': ['wrong', 'wrong', 'wrng'],
        },
        {
          'start': 17,
          'length': 6,
          'suggestions': ['привет'],
        },
      ]);
      await tester.pump();
      await rightClickWord(tester, fieldFor(editor, b), 5, 9);
      final menu = tester.widget<AdaptiveTextSelectionToolbar>(
        find.byType(AdaptiveTextSelectionToolbar),
      );
      expect(menu.buttonItems!.where((i) => i.label == 'wrong').length, 1);
      expect(menu.buttonItems!.any((i) => i.label == 'Select list'), true);
      expect(menu.buttonItems!.any((i) => i.label == 'привет'), false);
      menu.buttonItems!.singleWhere((i) => i.label == 'wrong').onPressed!();
      await tester.pumpAndSettle();
      expect(b['text'], 'wrng wrong привет превет');
      expect(ctrl.selection, const TextSelection.collapsed(offset: 10));
      expect(
        b['marks'],
        containsAll([
          {'a': 5, 'b': 10, 's': 'bold'},
          {'a': 5, 'b': 10, 's': 'url:https://example.test/'},
        ]),
      );
      expect(note.blocks.last['text'], 'Unchanged paragraph');
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'], original);
      editor.redo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'], 'wrng wrong привет превет');
      expect(note.blocks.first['list'], 'bullet');
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'Only the pointed Russian spelling span offers alternatives, normal word keeps menu',
    (tester) async {
      final lib = Library()..autoCorrect = false;
      addTearDown(lib.dispose);
      final b = paragraph('words', 'превет мир');
      final note = Note(id: 'spelling-ru', blocks: [b]);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: NoteEditor(note: note, lib: lib, changed: () {}),
          ),
        ),
      );
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      final ctrl = editor.controller(b);
      ctrl.setSpellingIssues(ctrl.text, [
        {
          'start': 0,
          'length': 6,
          'suggestions': ['привет'],
        },
      ]);
      await tester.pump();
      await rightClickWord(tester, fieldFor(editor, b), 7, 10);
      final ordinary = tester.widget<AdaptiveTextSelectionToolbar>(
        find.byType(AdaptiveTextSelectionToolbar),
      );
      expect(ordinary.buttonItems!.any((i) => i.label == 'привет'), false);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await rightClickWord(tester, fieldFor(editor, b), 0, 6);
      final menu = tester.widget<AdaptiveTextSelectionToolbar>(
        find.byType(AdaptiveTextSelectionToolbar),
      );
      expect(menu.buttonItems!.any((i) => i.label == 'привет'), true);
      menu.buttonItems!.singleWhere((i) => i.label == 'привет').onPressed!();
      await tester.pumpAndSettle();
      expect(b['text'], 'привет мир');
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  test(
    'stale result, absent suggestions or modified text cannot replace a different word',
    () {
      final c = MarkController('wrng', []);
      addTearDown(c.dispose);
      c.setSpellingIssues('wrng', [
        {'start': 0, 'length': 4, 'suggestions': []},
      ]);
      expect(c.replaceSpelling(0, 4, 'wrng', 'wrong'), false);
      c.setSpellingIssues('wrng', [
        {
          'start': 0,
          'length': 4,
          'suggestions': ['wrong'],
        },
      ]);
      c.text = 'other';
      expect(c.replaceSpelling(0, 4, 'wrng', 'wrong'), false);
      expect(c.text, 'other');
    },
  );
}
