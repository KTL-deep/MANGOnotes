import 'dart:io';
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
    if (call.method == 'Clipboard.getData' && copied != null) return {'text': copied};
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
  testWidgets(
    'continuous field preserves styled text and stable paragraph IDs',
    (tester) async {
      final lib = Library()..autoCorrect = false;
      addTearDown(lib.dispose);
      final note = Note(
        id: 'continuous',
        blocks: [
          paragraph('a', 'One')
            ..['marks'] = [
              {'a': 0, 'b': 3, 's': 'bold'},
            ],
          paragraph('b', 'Two'),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NoteEditor(note: note, lib: lib, changed: () {}),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('continuous-document-mode')));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('continuous-document-field'));
      expect(tester.widget<TextField>(field).controller!.text, 'One\nTwo');
      await tester.enterText(field, 'One\nTwo plus\nThird');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(note.blocks.map((b) => b['text']), ['One', 'Two plus', 'Third']);
      expect(note.blocks.take(2).map((b) => b['id']), ['a', 'b']);
      expect(note.blocks.first['marks'], [
        {'a': 0, 'b': 3, 's': 'bold'},
      ]);
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.map((b) => b['text']), ['One', 'Two']);
    },
  );

  testWidgets(
    'keyboard selects and deletes across paragraphs, preserving attachment',
    (tester) async {
      final lib = Library()..autoCorrect = false;
      addTearDown(lib.dispose);
      final note = Note(
        id: 'range-delete',
        blocks: [
          paragraph('a', 'One'),
          {'id': 'island', 'type': 'divider'},
          paragraph('b', 'Two')
            ..['marks'] = [
              {'a': 0, 'b': 3, 's': 'bold'},
            ],
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NoteEditor(note: note, lib: lib, changed: () {}),
          ),
        ),
      );
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      await tester.tap(fieldFor(editor, note.blocks.first));
      editor.controller(note.blocks.first).selection =
          const TextSelection.collapsed(offset: 3);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(note.blocks.map((b) => b['id']), ['a', 'island', 'b']);
      expect(note.blocks.last['text'], 'wo');
      expect(note.blocks.last['marks'], [
        {'a': 0, 'b': 2, 's': 'bold'},
      ]);
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.last['text'], 'Two');
    },
  );


  testWidgets('continuous keyboard copy and paste retains inline formatting',
      (tester) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final copied = captureClipboard(tester);
    final note = Note(id: 'continuous-rich', blocks: [
      paragraph('a', 'One')..['marks'] = [{'a': 0, 'b': 3, 's': 'bold'}],
      paragraph('b', 'Two'),
    ]);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: NoteEditor(note: note, lib: lib, changed: () {})),
    ));
    await tester.tap(find.byKey(const ValueKey('continuous-document-mode')));
    await tester.pumpAndSettle();
    final finder = find.byKey(const ValueKey('continuous-document-field'));
    final c = tester.widget<TextField>(finder).controller!;
    c.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(copied(), 'One');
    c.selection = const TextSelection(baseOffset: 4, extentOffset: 7);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(c.text, 'One\nOne');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(note.blocks.last['marks'], [{'a': 0, 'b': 3, 's': 'bold'}]);
  });

  testWidgets('Focus shelf keeps formatting, lists and file actions in order', (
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
    expect(labels.take(11), [
      'Paragraph style',
      'Bold',
      'Italic',
      'Add / Edit Link',
      'Add checklist item',
      'Lists and indents',
      Platform.isWindows || Platform.isAndroid ? 'Attachments' : 'Attach a file',
      'Highlight',
      'Underline',
      'Strikethrough',
      'Insert a block',
    ]);
    expect(labels, isNot(contains('Add table')));
    expect(find.byKey(const ValueKey('editor-text-tools')), findsNothing);
    expect(find.byKey(const ValueKey('editor-tools-scroll')), findsOneWidget);
    final insert = find.byKey(const ValueKey('focus-insert'));
    await tester.ensureVisible(insert);
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('focus-table')), findsOneWidget);
    expect(find.byKey(const ValueKey('focus-draw')), findsOneWidget);
    await tester.tapAt(const Offset(2, 400));
    await tester.pumpAndSettle();
    final commands = find.byKey(const ValueKey('focus-edit-commands'));
    await tester.ensureVisible(commands);
    await tester.tap(commands);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('focus-copy-rich')), findsOneWidget);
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

  testWidgets('Android selection menu keeps Copy and item selection, not Select list', (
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
    final field=fieldFor(editor,note.blocks[1]);
    await tester.longPressAt(tester.getRect(field).centerLeft+const Offset(12,0));
    await tester.pumpAndSettle();
    final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(
      find.byType(AdaptiveTextSelectionToolbar),
    );
    expect(toolbar.buttonItems!.any((item)=>item.label=='Select list'),isFalse);
    expect(toolbar.buttonItems!.any((item)=>item.label=='Select items…'),isTrue);
    toolbar.buttonItems!.singleWhere((item)=>item.type==ContextMenuButtonType.copy).onPressed!();
    await tester.pumpAndSettle();
    expect(copied(),'First');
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

  testWidgets('Android empty list item retains explicit item picking', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(id: 'touch-list-menu', blocks: [
      paragraph('one', '')..['list'] = 'bullet',
      paragraph('two', 'Second')..['list'] = 'bullet',
    ]);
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
    expect(toolbar.buttonItems!.any((item)=>item.label=='Select list'),isFalse);
    toolbar.buttonItems!.singleWhere((item)=>item.label=='Select items…').onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pick-list-item-two')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-selected-list-items')));
    await tester.pumpAndSettle();
    expect(note.blocks.single['text'],'');
    expect(note.blocks.single['list'],isNull);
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

  testWidgets('Android long selection menu omits Select through and retains Copy', (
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
    expect(toolbar.buttonItems!.any((item)=>item.label=='Select through…'),isFalse);
    expect(toolbar.buttonItems!.any((item)=>item.type==ContextMenuButtonType.share),isFalse);
    expect(toolbar.buttonItems!.any((item)=>item.type==ContextMenuButtonType.copy),isTrue);
    toolbar.buttonItems!.singleWhere((item)=>item.type==ContextMenuButtonType.copy).onPressed!();
    await tester.pumpAndSettle();
    expect(copied(),isNotEmpty);

  });
}
