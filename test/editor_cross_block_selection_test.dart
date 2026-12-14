import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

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
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'windows');
    await tester.sendKeyEvent(
      LogicalKeyboardKey.keyX,
      physicalKey: PhysicalKeyboardKey.keyC,
      platform: 'windows',
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'windows');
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
