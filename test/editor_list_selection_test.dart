import 'dart:ui' show PointerDeviceKind;

import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_cross_block_selection_test.dart'
    show captureClipboard, fieldFor, paragraph;

class _ListFixture extends Library {
  _ListFixture(Note note) {
    language = 'en';
    defaultGroupBy = 'none';
    autoCorrect = false;
    notes.add(note);
  }

  @override
  void changed(Note note) => notifyListeners();

  @override
  Future<void> preference(String key, String value) async {}
}

Map<String, dynamic> item(String id, String text, String list) =>
    paragraph(id, text)..addAll(
      list == 'check'
          ? {'type': 'check', 'done': id != 'unticked'}
          : {'list': list},
    );

Future<NoteEditorState> openFixture(WidgetTester tester, Note note) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1400, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final lib = _ListFixture(note);
  addTearDown(lib.dispose);
  await tester.pumpWidget(app.Folio(lib: lib));
  await tester.pumpAndSettle();
  await tester.tap(find.text(note.title).first);
  await tester.pumpAndSettle();
  return tester.state<NoteEditorState>(find.byType(NoteEditor));
}

RenderEditable renderOf(WidgetTester tester, Finder field) => tester
    .state<EditableTextState>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    )
    .renderEditable;

Iterable<String> paintedSelection(WidgetTester tester, Finder field) {
  final rendered = renderOf(tester, field).text! as TextSpan;
  return rendered.children!
      .whereType<TextSpan>()
      .where((span) => span.style?.backgroundColor != null)
      .map((span) => span.text!);
}

Future<void> dragSelection(
  WidgetTester tester,
  Finder first,
  int from,
  Finder last,
  int to,
) async {
  Offset point(Finder finder, int offset) {
    final render = renderOf(tester, finder);
    return render.localToGlobal(
      render.getLocalRectForCaret(TextPosition(offset: offset)).center,
    );
  }

  final start = point(first, from);
  final end = point(last, to);
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.down(start);
  for (var i = 1; i <= 5; i++) {
    await mouse.moveTo(Offset.lerp(start, end, i / 5)!);
    await tester.pump();
  }
  await mouse.up();
  await tester.pumpAndSettle();
}

Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

Finder marker(String id) => find.byKey(ValueKey('selected-item-marker-$id'));

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  testWidgets('Real Windows workspace paints numbered selections in every row '
      'and Delete removes the selected items', (tester) async {
    final note = Note(
      id: 'list-delete',
      title: 'Numbered list fixture',
      blocks: [
        item('before', 'Keep first', 'number'),
        item('one', 'Remove first', 'number'),
        item('two', 'Remove second', 'number'),
        item('after', 'Keep last', 'number'),
      ],
    );
    final editor = await openFixture(tester, note);
    final first = fieldFor(editor, note.blocks[1]);
    final second = fieldFor(editor, note.blocks[2]);
    await dragSelection(tester, first, 0, second, 'Remove second'.length);

    expect(paintedSelection(tester, first).join(), 'Remove first');
    expect(paintedSelection(tester, second).join(), 'Remove second');
    expect(marker('one'), findsOneWidget);
    expect(marker('two'), findsOneWidget);
    expect(marker('after'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(note.blocks.map((b) => b['id']), ['before', 'after']);
    expect(note.blocks.map((b) => b['list']), ['number', 'number']);
    expect(find.text('1.'), findsOneWidget);
    expect(find.text('2.'), findsOneWidget);
    expect(find.text('3.'), findsNothing);
    expect(editor.focus('after').hasFocus, isTrue);
    expect(editor.controller(note.blocks.last).selection.baseOffset, 0);

    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(note.blocks.map((b) => b['id']), ['before', 'one', 'two', 'after']);
    expect(find.text('4.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: windows);

  testWidgets('Reverse mouse drag cuts full rows but keeps partial boundary '
      'items and their formatting', (tester) async {
    final clipboard = captureClipboard(tester);
    final note = Note(
      id: 'reverse-cut',
      title: 'Mixed list fixture',
      blocks: [
        item('prefix', 'Keep ABC', 'bullet')
          ..['marks'] = [
            {'a': 0, 'b': 4, 's': 'bold'},
          ],
        item('middle', 'Gone', 'check'),
        item('suffix', 'DEF keep', 'bullet')
          ..['marks'] = [
            {'a': 4, 'b': 8, 's': 'italic'},
          ],
      ],
    );
    final editor = await openFixture(tester, note);
    final first = fieldFor(editor, note.blocks.first);
    final middle = fieldFor(editor, note.blocks[1]);
    final last = fieldFor(editor, note.blocks.last);
    await dragSelection(tester, last, 3, first, 5);
    expect(paintedSelection(tester, first).join(), 'ABC');
    expect(paintedSelection(tester, middle).join(), 'Gone');
    expect(paintedSelection(tester, last).join(), 'DEF');
    expect(marker('middle'), findsOneWidget);
    expect(marker('prefix'), findsNothing);
    expect(marker('suffix'), findsNothing);

    await ctrl(tester, LogicalKeyboardKey.keyX);
    expect(clipboard(), '• ABC\n☑ Gone\n• DEF');
    expect(note.blocks.map((b) => b['text']), ['Keep ', ' keep']);
    expect(note.blocks.map((b) => b['list']), ['bullet', 'bullet']);
    expect(note.blocks.first['marks'], [
      {'a': 0, 'b': 4, 's': 'bold'},
    ]);
    expect(note.blocks.last['marks'], [
      {'a': 1, 'b': 5, 's': 'italic'},
    ]);
    expect(editor.controller(note.blocks.first).selection.baseOffset, 5);

    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(note.blocks.map((b) => b['text']), ['Keep ABC', 'Gone', 'DEF keep']);
    expect(note.blocks[1]['done'], true);
    expect(tester.takeException(), isNull);
  }, variant: windows);

  testWidgets('Shift+Down selects multiple tasks and Backspace preserves '
      'the untouched item at the selection end', (tester) async {
    final note = Note(
      id: 'keyboard-delete',
      title: 'Checklist fixture',
      blocks: [
        item('done', 'First', 'check'),
        item('unticked', 'Second', 'check'),
        item('survives', 'Third', 'check'),
      ],
    );
    final editor = await openFixture(tester, note);
    final first = fieldFor(editor, note.blocks.first);
    await tester.tap(first);
    editor.controller(note.blocks.first).selection =
        const TextSelection.collapsed(offset: 0);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    expect(paintedSelection(tester, first).join(), 'First');
    expect(
      paintedSelection(tester, fieldFor(editor, note.blocks[1])).join(),
      'Second',
    );
    expect(paintedSelection(tester, fieldFor(editor, note.blocks[2])), isEmpty);
    expect(marker('survives'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pumpAndSettle();
    expect(note.blocks.single['id'], 'survives');
    expect(note.blocks.single['text'], 'Third');
    expect(note.blocks.single['done'], true);
    expect(editor.focus('survives').hasFocus, isTrue);
  }, variant: windows);

  testWidgets('Deleting a complete list including an empty item leaves '
      'a plain editable caret target and supports undo', (tester) async {
    final note = Note(
      id: 'delete-all-items',
      title: 'Full list fixture',
      blocks: [item('one', 'First', 'dash'), item('two', '', 'dash')],
    );
    final editor = await openFixture(tester, note);
    await tester.tap(fieldFor(editor, note.blocks.first));
    await ctrl(tester, LogicalKeyboardKey.keyA);
    expect(marker('one'), findsOneWidget);
    expect(marker('two'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    final remaining = note.blocks.single;
    expect(remaining['type'], 'text');
    expect(remaining['list'], isNull);
    expect(remaining['text'], '');
    expect(editor.focus(remaining['id'] as String).hasFocus, isTrue);

    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(note.blocks.map((b) => b['id']), ['one', 'two']);
    expect(note.blocks.map((b) => b['list']), ['dash', 'dash']);
    expect(note.blocks.map((b) => b['text']), ['First', '']);
    expect(tester.takeException(), isNull);
  }, variant: windows);
}
