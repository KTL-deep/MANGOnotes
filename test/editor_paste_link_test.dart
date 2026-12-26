import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';

class _LinkLibrary extends Library {
  @override
  void changed(Note note) => notifyListeners();
}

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
        'dash',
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
    final destination = Note(id: 'target-note', title: 'Destination');
    lib.notes.add(destination);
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
    final displayMode = find.byKey(const ValueKey('link-display-mode'));
    expect(displayMode, findsNothing);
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
    expect(find.text('New note: “site”'), findsOneWidget);
    expect(displayMode, findsNothing);
    await tester.tap(find.byKey(const ValueKey('link-note-search-clear')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('link-target-target-note')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('link-save-btn')));
    await tester.pumpAndSettle();
    await noteLink;
    expect(note.blocks.single['text'], 'Open this Destination');
    expect(
      paragraph['marks'],
      contains(equals({'a': 10, 'b': 21, 's': 'note:target-note|auto'})),
    );

    // Editing with a caret inside the link converts the whole link in place.
    controller.selection = const TextSelection.collapsed(offset: 12);
    final edit = editor.insertOrEditLink(targetBlock: paragraph);
    await tester.pumpAndSettle();
    expect(displayMode, findsOneWidget);
    await tester.ensureVisible(find.text('Compact'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compact'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('link-save-btn')));
    await tester.pumpAndSettle();
    await edit;
    expect(paragraph['text'], 'Open this ');
    expect(
      paragraph['marks'],
      isNot(contains(containsPair('s', 'note:target-note|auto'))),
    );
    final compact = note.blocks.singleWhere((block) => block['type'] == 'link');
    expect(compact['display'], 'compact');
    expect(compact['noteId'], 'target-note');
    expect(compact['title'], 'Destination');
    expect(compact['autoTitle'], isTrue);
    destination.title = 'Renamed destination';
    // The compact widget uses the target title even though its fallback is old.
    editor.recordChange();
    await tester.pumpAndSettle();
    expect(find.text('Renamed destination'), findsOneWidget);
    expect(compact['title'], 'Destination');
  });

  for (final phone in [false, true]) {
    testWidgets('creates a link target from selected text (phone: $phone)', (
      tester,
    ) async {
      final lib = _LinkLibrary()..autoCorrect = false;
      addTearDown(lib.dispose);
      if (phone) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
      }
      final note = Note(id: 'source', folder: 'work', title: 'Draft');
      lib.folders.add(Folder(id: 'work', name: 'Work'));
      lib.notes.add(note);
      lib.lastOpenedNoteId = note.id;
      final paragraph = note.blocks.single
        ..['text'] = 'Open this draft'
        ..['marks'] = [
          {'a': 5, 'b': 9, 's': 'bold'},
        ];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            platform: phone ? TargetPlatform.android : TargetPlatform.windows,
          ),
          home: Scaffold(
            body: NoteEditor(
              note: note,
              lib: lib,
              changed: () => lib.changed(note),
            ),
          ),
        ),
      );
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      final controller = editor.controller(paragraph);
      final search = find.byKey(const ValueKey('link-note-search'));
      final save = find.byKey(const ValueKey('link-save-btn'));

      Future<void> start() async {
        controller.selection = const TextSelection(
          baseOffset: 5,
          extentOffset: 9,
        );
        // Pump the productive editor action; its future completes on dialog close.
        unawaited(editor.insertOrEditLink(targetBlock: paragraph));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Note / Section'));
        await tester.pumpAndSettle();
      }

      await start();
      expect(tester.widget<TextField>(search).controller!.text, 'this');
      expect(find.text('New note: “this”'), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(lib.notes, [note]);
      await tester.enterText(search, '   ');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(search, '  План поездки  ');
      await tester.pumpAndSettle();
      expect(find.text('Create and link'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(lib.notes, [note]);
      expect(paragraph['marks'], [
        {'a': 5, 'b': 9, 's': 'bold'},
      ]);

      await start();
      expect(find.text('Create and link'), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();
      final target = lib.notes.last;
      expect(target.id, isNot(note.id));
      expect(target.title, 'this');
      expect(target.folder, 'work');
      expect(target.openedAt, isNull);
      expect(lib.lastOpenedNoteId, note.id);
      expect(paragraph['text'], 'Open this draft');
      expect(
        paragraph['marks'],
        containsAll([
          {'a': 5, 'b': 9, 's': 'bold'},
          {'a': 5, 'b': 9, 's': 'note:${target.id}|auto'},
        ]),
      );
      expect(lib.backlinksTo(target), [note]);
      final occurrence = lib.backlinkGroupsTo(target).single.occurrences.single;
      expect(occurrence.match, 'this');
      expect(occurrence.location.start, 5);
      expect(occurrence.location.end, 9);

      // Case and surrounding spaces don't create a duplicate target.
      expect(lib.resolveNewNoteLink(note, '  THIS '), same(target));
      expect(lib.notes.length, 2);

      await start();
      // Editing an existing link starts with its target, not a new title.
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      await tester.enterText(search, 'THIS');
      await tester.pumpAndSettle();
      expect(find.text('Create and link'), findsNothing);
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(lib.notes.length, 2);

      target.title = 'Renamed';
      expect(lib.syncInternalLinks(), 1);
      expect(paragraph['text'], 'Open Renamed draft');
      expect(
        paragraph['marks'],
        contains(equals({'a': 5, 'b': 12, 's': 'note:${target.id}|auto'})),
      );
    });
  }
}
