import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/shortcut_config.dart';
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/theme.dart';

import 'editor_cross_block_selection_test.dart' show fieldFor, paragraph;
import 'editor_list_selection_test.dart' show dragSelection;

Finder key(String name) => find.byKey(ValueKey(name));
String doc(Note note) =>
    jsonEncode({'title': note.title, 'tags': note.tags, 'blocks': note.blocks});

Future<NoteEditorState> openEditor(
  WidgetTester tester,
  Note note, {
  required bool phone,
  TextEditingController? outside,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone
      ? const Size(390, 844)
      : const Size(1400, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final lib = Library()
    ..language = 'en'
    ..autoCorrect = false;
  addTearDown(lib.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: FolioTheme.build(dark: false, accentId: lib.accent),
      builder: (_, child) =>
          Shortcuts(shortcuts: kPhysicalTextEditingShortcuts, child: child!),
      home: Scaffold(
        body: Column(
          children: [
            if (outside != null)
              TextField(
                key: const ValueKey('outside-editor'),
                controller: outside,
              ),
            Expanded(
              child: NoteEditor(note: note, lib: lib, changed: () {}),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.state<NoteEditorState>(find.byType(NoteEditor));
}

Future<void> chord(
  WidgetTester tester, {
  bool alt = false,
  bool shift = false,
  bool y = false,
  bool cyrillic = false,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  final logical = y
      ? LogicalKeyboardKey.keyY
      : cyrillic
      ? const LogicalKeyboardKey(0x44f)
      : LogicalKeyboardKey.keyZ;
  final physical = y ? PhysicalKeyboardKey.keyY : PhysicalKeyboardKey.keyZ;
  if (cyrillic) {
    // Flutter's legacy raw-event test simulator has no Cyrillic keycode map.
    // Dispatch the same normalized hardware events delivered by the engine.
    final down = KeyDownEvent(
      physicalKey: physical,
      logicalKey: logical,
      timeStamp: Duration.zero,
    );
    final up = KeyUpEvent(
      physicalKey: physical,
      logicalKey: logical,
      timeStamp: Duration.zero,
    );
    for (final event in [down, up]) {
      HardwareKeyboard.instance.handleKeyEvent(event);
      // Flutter 3.44 still forwards normalized events to its FocusManager
      // through KeyMessage; this is test injection, not application code.
      // ignore: deprecated_member_use
      ServicesBinding.instance.keyEventManager.keyMessageHandler!(
        // ignore: deprecated_member_use
        KeyMessage([event], null),
      );
    }
  } else {
    await tester.sendKeyEvent(logical, physicalKey: physical);
  }
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

Future<void> tool(WidgetTester tester, String name) async {
  final target = key(name);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> enter(
  WidgetTester tester,
  NoteEditorState editor,
  Note note,
  String id,
  String text,
) async {
  await tester.enterText(
    fieldFor(editor, note.blocks.singleWhere((b) => b['id'] == id)),
    text,
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final (platform, phone) in [
    (TargetPlatform.windows, false),
    (TargetPlatform.android, true),
  ]) {
    testWidgets(
      'Real toolbar and hardware undo/redo interleave exactly once across text, style and list edits',
      (tester) async {
        final note = Note(
          id: 'history-fixture',
          title: 'History fixture',
          blocks: [paragraph('a', 'Alpha'), paragraph('b', 'Beta')],
        );
        final editor = await openEditor(tester, note, phone: phone);
        final initial = doc(note);
        await enter(tester, editor, note, 'a', 'Alpha edited');
        final text = doc(note);
        final a = editor.controller(note.blocks.first);
        a.selection = TextSelection(baseOffset: 0, extentOffset: a.text.length);
        await tester.pumpAndSettle();
        await tool(tester, 'focus-bold');
        final styled = doc(note);
        expect(
          note.blocks.first['marks'],
          equals([
            {'a': 0, 'b': a.text.length, 's': 'bold'},
          ]),
        );
        await tool(tester, 'focus-lists');
        await tool(tester, 'focus-list-number');
        final listed = doc(note);
        expect(note.blocks.first['list'], 'number');
        await enter(tester, editor, note, 'b', 'Beta edited');
        final last = doc(note);
        expect(last, isNot(listed));
        await chord(tester, cyrillic: true);
        expect(doc(note), listed);
        await chord(tester);
        expect(doc(note), styled);
        await tool(tester, 'focus-undo');
        expect(doc(note), text);
        await chord(tester);
        expect(doc(note), initial);
        await chord(tester); // empty stack cannot invoke per-field history
        expect(doc(note), initial);
        await chord(tester, alt: true, cyrillic: true);
        expect(doc(note), text);
        await tool(tester, 'focus-redo');
        expect(doc(note), styled);
        await chord(tester, shift: true);
        expect(doc(note), listed);
        await chord(tester, y: true);
        expect(doc(note), last);
        await chord(tester, alt: true);
        expect(doc(note), last);
        await chord(tester);
        expect(doc(note), listed);
        await enter(tester, editor, note, 'b', 'New edit');
        final branch = doc(note);
        await chord(tester, alt: true);
        expect(doc(note), branch); // new edit clears redo
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  testWidgets(
    'Title and committed tag fields use the same history once',
    (tester) async {
      final note = Note(
        id: 'history-title-tag',
        title: 'Original',
        blocks: [paragraph('a', 'Body')],
      );
      final editor = await openEditor(tester, note, phone: true);
      final initial = doc(note);
      final titleField = find.byWidgetPredicate(
        (w) => w is TextField && w.controller == editor.title,
      );
      await tester.enterText(titleField, 'Changed title');
      await tester.pumpAndSettle();
      final titleEdited = doc(note);
      expect(note.title, 'Changed title');
      final tagField = find.descendant(
        of: key('editor-tag-input'),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(tagField);
      await tester.enterText(tagField, 'sample ');
      await tester.pumpAndSettle();
      final tagged = doc(note);
      expect(note.tags, '#sample');
      await chord(tester);
      expect(doc(note), titleEdited);
      await chord(tester);
      expect(doc(note), initial);
      await chord(tester, alt: true);
      expect(doc(note), titleEdited);
      await tool(tester, 'focus-redo');
      expect(doc(note), tagged);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Multi-block list deletion is one history transaction; redo restores all effects',
    (tester) async {
      final note = Note(
        id: 'history-list',
        title: 'List fixture',
        blocks: [
          paragraph('a', 'Keep')..['list'] = 'number',
          paragraph('b', 'Delete one')..['list'] = 'number',
          paragraph('c', 'Delete two')..['list'] = 'number',
          paragraph('d', 'Keep last')..['list'] = 'number',
        ],
      );
      final editor = await openEditor(tester, note, phone: false);
      final initial = doc(note);
      await dragSelection(
        tester,
        fieldFor(editor, note.blocks[1]),
        0,
        fieldFor(editor, note.blocks[2]),
        'Delete two'.length,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(note.blocks.map((b) => b['id']), ['a', 'd']);
      final deleted = doc(note);
      await chord(tester);
      expect(doc(note), initial);
      await chord(tester, alt: true);
      expect(doc(note), deleted);
      await tool(tester, 'focus-undo');
      expect(doc(note), initial);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'An active cross-block selection cannot swallow editor undo',
    (tester) async {
      final note = Note(
        id: 'history-selection',
        title: 'Selection fixture',
        blocks: [paragraph('a', 'Alpha'), paragraph('b', 'Beta')],
      );
      final editor = await openEditor(tester, note, phone: false);
      final initial = doc(note);
      await enter(tester, editor, note, 'a', 'Alpha edited');
      await dragSelection(
        tester,
        fieldFor(editor, note.blocks.first),
        0,
        fieldFor(editor, note.blocks.last),
        'Beta'.length,
      );
      await chord(tester);
      expect(doc(note), initial);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Hardware history preserves in-progress IME composition and ordinary outside TextField undo',
    (tester) async {
      final note = Note(
        id: 'history-ime',
        title: 'IME fixture',
        blocks: [paragraph('a', 'Alpha')],
      );
      final outside = TextEditingController(text: 'Outside');
      addTearDown(outside.dispose);
      final editor = await openEditor(
        tester,
        note,
        phone: true,
        outside: outside,
      );
      await enter(tester, editor, note, 'a', 'Alpha edited');
      await tester.showKeyboard(fieldFor(editor, note.blocks.first));
      const composing = TextEditingValue(
        text: 'Alpha edited 語',
        selection: TextSelection.collapsed(offset: 14),
        composing: TextRange(start: 13, end: 14),
      );
      tester.testTextInput.updateEditingValue(composing);
      await tester.pump();
      final before = doc(note);
      final active = editor.controller(note.blocks.first);
      expect(active.value.composing, composing.composing);
      await chord(tester);
      expect(active.value, composing);
      expect(doc(note), before);
      tester.testTextInput.updateEditingValue(
        composing.copyWith(composing: TextRange.empty),
      );
      await tester.pumpAndSettle();
      final committed = doc(note);
      await tester.showKeyboard(key('outside-editor'));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.enterText(key('outside-editor'), 'Outside changed');
      await tester.pump(const Duration(milliseconds: 650));
      await chord(tester);
      expect(outside.text, 'Outside');
      expect(doc(note), committed);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
