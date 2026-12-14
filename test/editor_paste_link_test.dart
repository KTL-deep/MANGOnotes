import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';

void main() {
  testWidgets(
    'Android paste creates list blocks and plain paste stays literal',
    (tester) async {
      final lib = Library()..autoCorrect = false;
      addTearDown(lib.dispose);
      final note = Note(id: 'clipboard-test');
      final messenger = tester.binding.defaultBinaryMessenger;
      const clipboard = '- Task\r\n* Bullet\r\n1. Number\r\n- [x] Done';
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': clipboard};
        return null;
      });
      messenger.setMockDecodedMessageHandler(Native.channel, (message) async {
        final request = jsonDecode(message!);
        return jsonEncode({
          'value': request['method'] == 'readClipboardRich'
              ? {'text': clipboard}
              : null,
        });
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        messenger.setMockDecodedMessageHandler(Native.channel, null);
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: Scaffold(
            body: NoteEditor(note: note, lib: lib, changed: () {}),
          ),
        ),
      );
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      await editor.pasteWithMode('original', targetBlock: note.blocks.single);
      await tester.pumpAndSettle();
      expect(note.blocks.map((block) => block['text']), [
        'Task',
        'Bullet',
        'Number',
        'Done',
      ]);
      expect(note.blocks.map((block) => block['list'] ?? block['type']), [
        'check',
        'bullet',
        'number',
        'check',
      ]);
      expect(note.blocks.last['done'], isTrue);
      expect(
        editor.active?.selection,
        const TextSelection.collapsed(offset: 4),
      );
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.single['text'], '');

      await editor.pasteWithMode('plain', targetBlock: note.blocks.single);
      await tester.pumpAndSettle();
      expect(note.blocks.single['text'], clipboard);
      expect(note.blocks.single['type'], 'text');
    },
  );

  testWidgets('selected words become inline web and note links', (
    tester,
  ) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    lib.notes.add(Note(id: 'target-note', title: 'Destination'));
    final note = Note(id: 'selected-word');
    final paragraph = note.blocks.single
      ..['text'] = 'Open this site'
      ..['marks'] = [
        {'a': 5, 'b': 9, 's': 'bold'},
      ];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Scaffold(
          body: NoteEditor(note: note, lib: lib, changed: () {}),
        ),
      ),
    );
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    final controller = editor.controller(paragraph);
    editor.focus(paragraph['id'] as String).requestFocus();
    await tester.pump();
    final editable = find.byWidgetPredicate(
      (widget) => widget is EditableText && widget.controller == controller,
    );
    final editableState = tester.state<EditableTextState>(editable);
    editableState.userUpdateTextEditingValue(
      controller.value.copyWith(
        selection: const TextSelection(baseOffset: 5, extentOffset: 9),
      ),
      SelectionChangedCause.longPress,
    );
    await tester.pump();
    editableState.showToolbar();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Insert link…'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('link-url-input')),
      'https://example.test',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(note.blocks.single['text'], 'Open this site');
    expect(
      paragraph['marks'],
      containsAll([
        {'a': 5, 'b': 9, 's': 'bold'},
        {'a': 5, 'b': 9, 's': 'url:https://example.test'},
      ]),
    );
    controller.selection = const TextSelection(
      baseOffset: 10,
      extentOffset: 14,
    );
    final noteLink = editor.insertOrEditLink(targetBlock: paragraph);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Note / Section'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('link-target-target-note')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('link-save-btn')));
    await tester.pumpAndSettle();
    await noteLink;
    expect(note.blocks.single['text'], 'Open this site');
    expect(
      paragraph['marks'],
      contains(equals({'a': 10, 'b': 14, 's': 'note:target-note'})),
    );
  });
}
