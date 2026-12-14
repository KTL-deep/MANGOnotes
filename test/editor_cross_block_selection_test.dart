import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';

String? Function() captureClipboard(WidgetTester tester) {
  String? copied;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
    return null;
  });
  messenger.setMockDecodedMessageHandler(Native.channel, (message) async {
    final request = jsonDecode(message!);
    if (request['method'] == 'writeClipboardRich') {
      copied = request['args']['text'] as String?;
      return jsonEncode({'value': true});
    }
    return jsonEncode({'value': null});
  });
  addTearDown(() {
    messenger.setMockDecodedMessageHandler(Native.channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });
  return () => copied;
}

Map<String, dynamic> paragraph(String id, String text) => {
  'id': id,
  'type': 'text',
  'text': text,
  'marks': <dynamic>[],
};

Finder fieldFor(NoteEditorState editor, Map<String, dynamic> block) {
  final controller = editor.controller(block);
  return find.byWidgetPredicate(
    (widget) => widget is TextField && widget.controller == controller,
  );
}

void main() {
  testWidgets('bottom tools appear in order without shortcut hints', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(id: 'toolbar-order', blocks: [paragraph('body', 'Hello')]);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: NoteEditor(note: note, lib: lib, changed: () {})),
    ));
    final toolbar = find.byKey(const ValueKey('editor-toolbar'));
    final labels = tester.widgetList<Tooltip>(
      find.descendant(of: toolbar, matching: find.byType(Tooltip)),
    ).map((tip) => tip.message).whereType<String>().toList();
    expect(labels.take(6), [
      'Formatting',
      'Add checklist item',
      'Attach a file',
      'Add / Edit Link',
      'Add table',
      'Draw',
    ]);
  });

  testWidgets('Ctrl+A selects a contiguous checklist, then the document', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(
      id: 'list-selection',
      blocks: [
        paragraph('before', 'Before'),
        paragraph('one', 'First')..addAll({'type': 'check', 'done': false}),
        paragraph('two', 'Second')..addAll({'type': 'check', 'done': true}),
        paragraph('after', 'After'),
      ],
    );
    final copied = captureClipboard(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Scaffold(
          body: NoteEditor(note: note, lib: lib, changed: () {}),
        ),
      ),
    );
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    await tester.tap(fieldFor(editor, note.blocks[1]));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.pump();
    expect(copied(), '☐ First\n☑ Second');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(copied(), 'Before\n☐ First\n☑ Second\nAfter');
  });

  testWidgets('Ctrl+A in a paragraph or title keeps the local selection', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(
      id: 'plain-select-all',
      title: 'Title',
      blocks: [paragraph('one', 'First'), paragraph('two', 'Second')],
    );
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.windows),
      home: Scaffold(body: NoteEditor(note: note, lib: lib, changed: () {})),
    ));
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    await tester.tap(fieldFor(editor, note.blocks.first));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(editor.controller(note.blocks.first).selection,
        const TextSelection(baseOffset: 0, extentOffset: 5));
    expect(editor.controller(note.blocks.last).selection.isCollapsed, isTrue);
    await tester.tap(find.byWidgetPredicate(
      (widget) => widget is TextField && widget.controller == editor.title,
    ));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(editor.title.selection,
        const TextSelection(baseOffset: 0, extentOffset: 5));
  });

  testWidgets('Select list context action copies only adjacent list items', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(
      id: 'list-menu',
      blocks: [
        paragraph('before', 'Before'),
        paragraph('one', 'First')..['list'] = 'bullet',
        paragraph('two', 'Second')..['list'] = 'bullet',
        paragraph('after', 'After'),
      ],
    );
    final copied = captureClipboard(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Scaffold(
          body: NoteEditor(note: note, lib: lib, changed: () {}),
        ),
      ),
    );
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    await tester.longPress(fieldFor(editor, note.blocks[1]));
    await tester.pumpAndSettle();
    final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(
      find.byType(AdaptiveTextSelectionToolbar),
    );
    toolbar.buttonItems!
        .singleWhere((item) => item.label == 'Select list')
        .onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy selection'));
    await tester.pumpAndSettle();
    expect(copied(), '• First\n• Second');
  });

  testWidgets('desktop right-click offers Select list at a caret', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(id: 'desktop-list-menu', blocks: [
      paragraph('one', 'First')..['list'] = 'dash',
      paragraph('two', 'Second')..['list'] = 'dash',
      paragraph('after', 'After'),
    ]);
    final copied = captureClipboard(tester);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.windows),
      home: Scaffold(body: NoteEditor(note: note, lib: lib, changed: () {})),
    ));
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    final first = fieldFor(editor, note.blocks.first);
    await tester.tap(first);
    editor.controller(note.blocks.first).selection =
        const TextSelection.collapsed(offset: 2);
    await tester.pump();
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await mouse.down(tester.getCenter(first));
    await mouse.up();
    await tester.pumpAndSettle();
    final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(
      find.byType(AdaptiveTextSelectionToolbar),
    );
    toolbar.buttonItems!
        .singleWhere((item) => item.label == 'Select list')
        .onPressed!();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(copied(), '— First\n— Second');
  });

  testWidgets('touch context offers Select list for an empty list item', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(id: 'touch-list-menu', blocks: [
      paragraph('one', '')..['list'] = 'bullet',
      paragraph('two', 'Second')..['list'] = 'bullet',
    ]);
    final copied = captureClipboard(tester);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      home: Scaffold(body: NoteEditor(note: note, lib: lib, changed: () {})),
    ));
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    await tester.longPress(fieldFor(editor, note.blocks.first));
    await tester.pumpAndSettle();
    final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(
      find.byType(AdaptiveTextSelectionToolbar),
    );
    toolbar.buttonItems!
        .singleWhere((item) => item.label == 'Select list')
        .onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy selection'));
    await tester.pumpAndSettle();
    expect(copied(), '\n• Second');
  });

  testWidgets('Windows copies a dragged range with physical Ctrl+C', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(
      id: 'selection-test',
      blocks: [
        paragraph('first', 'Alpha'),
        paragraph('second', 'Beta')..['list'] = 'dash',
        paragraph('third', 'Gamma')..addAll({'type': 'check', 'done': false}),
      ],
    );
    final copied = captureClipboard(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Scaffold(
          body: NoteEditor(note: note, lib: lib, changed: () {}),
        ),
      ),
    );
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    final first = fieldFor(editor, note.blocks.first);
    final last = fieldFor(editor, note.blocks.last);
    await tester.tap(first);
    await tester.pump();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.down(tester.getRect(first).centerLeft + const Offset(2, 0));
    await mouse.moveTo(tester.getCenter(last));
    await tester.pump();
    await mouse.up();
    expect(tester.widget<TextField>(first).readOnly, isTrue);
    await tester.sendKeyDownEvent(
      LogicalKeyboardKey.controlLeft,
      platform: 'windows',
    );
    await tester.sendKeyEvent(
      LogicalKeyboardKey.keyX,
      physicalKey: PhysicalKeyboardKey.keyC,
      platform: 'windows',
    );
    await tester.sendKeyUpEvent(
      LogicalKeyboardKey.controlLeft,
      platform: 'windows',
    );
    await tester.pump();
    expect(copied(), 'Alpha\n— Beta\n☐ Gamma');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    editor.controller(note.blocks.first).selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 5,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(copied(), 'Alpha');
  });

  testWidgets('Android extends selection beyond the visible paragraphs', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(
      id: 'long-selection',
      blocks: [
        for (var i = 0; i < 40; i++) paragraph('line-$i', 'Paragraph $i'),
      ],
    );
    final copied = captureClipboard(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Scaffold(
          body: NoteEditor(note: note, lib: lib, changed: () {}),
        ),
      ),
    );
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    final first = fieldFor(editor, note.blocks.first);
    await tester.longPressAt(
      tester.getRect(first).centerLeft + const Offset(17, 0),
    );
    await tester.pumpAndSettle();
    final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(
      find.byType(AdaptiveTextSelectionToolbar),
    );
    toolbar.buttonItems!
        .singleWhere((item) => item.label == 'Select through…')
        .onPressed!();
    await tester.pumpAndSettle();
    final last = fieldFor(editor, note.blocks.last);
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy selection'));
    await tester.pumpAndSettle();
    expect(copied(), List.generate(40, (i) => 'Paragraph $i').join('\n'));
  });
}
