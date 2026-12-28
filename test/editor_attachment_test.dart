import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';

void main() {
  testWidgets('Picking a file places the caret beneath it', (tester) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(id: 'attachment-test', title: 'Attachment test');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler(Native.channel, (message) async {
      final request = jsonDecode(message!);
      return jsonEncode({
        'value': request['method'] == 'pick'
            ? {'name': 'attachment.txt', 'data': 'dGVzdA=='}
            : null,
      });
    });
    addTearDown(
      () => messenger.setMockDecodedMessageHandler(Native.channel, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NoteEditor(note: note, lib: lib, changed: () {}),
        ),
      ),
    );

    if (Platform.isWindows || Platform.isAndroid) {
      await tester.tap(find.byKey(const ValueKey('focus-attach')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('focus-voice-note')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('focus-attach-file')));
    } else {
      await tester.tap(find.byTooltip('Attach a file'));
    }
    await tester.pumpAndSettle();

    final attachment = note.blocks[note.blocks.length - 2];
    final paragraph = note.blocks.last;
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    expect(attachment['name'], 'attachment.txt');
    expect(paragraph['type'], 'text');
    expect(editor.activeId, paragraph['id']);
    expect(editor.focus(paragraph['id'] as String).hasFocus, isTrue);
    expect(editor.active?.selection, const TextSelection.collapsed(offset: 0));
  });
}
