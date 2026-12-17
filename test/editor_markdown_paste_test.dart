import 'dart:convert';
import 'dart:io';

import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_list_selection_test.dart' show ctrl;

Future<NoteEditorState> openEditor(
  WidgetTester tester,
  Note note, {
  required String Function() clipboard,
  String? Function()? html,
}) async {
  final lib = Library()..autoCorrect = false;
  final platform = defaultTargetPlatform;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.getData') return {'text': clipboard()};
    if (call.method == 'Clipboard.hasStrings') return {'value': true};
    return null;
  });
  messenger.setMockDecodedMessageHandler(Native.channel, (message) async {
    final request = jsonDecode(message!);
    return jsonEncode({
      'value': request['method'] == 'readClipboardRich'
          ? {'text': clipboard(), 'html': html?.call()}
          : null,
    });
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockDecodedMessageHandler(Native.channel, null);
    lib.dispose();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(
        body: NoteEditor(note: note, lib: lib, changed: () {}),
      ),
    ),
  );
  final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
  editor.focus(note.blocks.first['id'] as String).requestFocus();
  await tester.pumpAndSettle();
  return editor;
}

const both = TargetPlatformVariant({
  TargetPlatform.windows,
  TargetPlatform.android,
});

void main() {
  testWidgets(
    'Real keyboard paste renders headings, lists and interactive Markdown checks',
    (tester) async {
      // The checked-in sample is synthetic. QA can use the exact original
      // fixture from an ignored local path without publishing user content.
      final markdown = File(
        Platform.environment['MANGO_MARKDOWN_FIXTURE'] ??
            'test/fixtures/markdown_paste_ru.md',
      ).readAsStringSync();
      final expectedTitle = markdown.split('\n').first.substring(2).trimRight();
      final firstBoldCheck = RegExp(
        r'^- \[ \] \*\*(.+?)\*\*',
        multiLine: true,
      ).firstMatch(markdown)!.group(1)!;
      final note = Note(id: 'markdown-fixture', title: 'Existing note');
      final editor = await openEditor(tester, note, clipboard: () => markdown);
      await ctrl(tester, LogicalKeyboardKey.keyV);

      expect(note.title, 'Existing note');
      expect(note.tags, isEmpty);
      expect(note.blocks.first['text'], expectedTitle);
      expect((note.blocks.first['marks'] as List).single['s'], 'title');
      final headings = note.blocks.where(
        (b) => (b['marks'] as List).any(
          (m) =>
              m['s'] == 'title' ||
              m['s'] == 'heading' ||
              m['s'] == 'subheading',
        ),
      );
      expect(headings, hasLength(14));
      final checks = note.blocks.where((b) => b['type'] == 'check').toList();
      expect(checks, hasLength(29));
      expect(checks.every((b) => b['done'] == false), isTrue);
      expect((checks.first['marks'] as List).single['s'], 'bold');
      expect((checks.first['text'] as String), startsWith(firstBoldCheck));
      expect(note.blocks.where((b) => b['list'] == 'dash'), hasLength(27));
      expect(note.blocks.where((b) => b['list'] == 'number'), hasLength(3));

      final checkEditor = editor.controller(checks.first);
      final checkField = find.byWidgetPredicate(
        (w) => w is TextField && w.controller == checkEditor,
      );
      if (checkField.evaluate().isNotEmpty) {
        await tester.ensureVisible(checkField.first);
        await tester.pumpAndSettle();
      }
      final check = find.byType(Checkbox);
      expect(check, findsWidgets);
      final visible = check.hitTestable().first;
      final toggledBefore = checks.where((b) => b['done'] == true).length;
      await tester.tap(visible);
      await tester.pumpAndSettle();
      expect(checks.where((b) => b['done'] == true).length, toggledBefore + 1);
      editor.undo();
      await tester.pumpAndSettle();
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.title, 'Existing note');
      expect(note.blocks.single['text'], '');
    },
    variant: both,
  );

  testWidgets(
    'Paste keeps styled selection boundaries and plain mode literal',
    (tester) async {
      const markdown = '# Заголовок\r\n\r\n- [x] **Готово**\r\n- [ ] Ещё';
      final note = Note(id: 'markdown-selection', title: 'Existing note');
      final target = note.blocks.first
        ..['text'] = 'BeforeDeleteAfter'
        ..['marks'] = <Map<String, dynamic>>[
          {'a': 0, 'b': 6, 's': 'italic'},
          {'a': 12, 'b': 17, 's': 'bold'},
        ];
      final editor = await openEditor(tester, note, clipboard: () => markdown);
      editor.controller(target).selection = const TextSelection(
        baseOffset: 6,
        extentOffset: 12,
      );
      await ctrl(tester, LogicalKeyboardKey.keyV);
      expect(note.blocks.map((b) => b['text']), [
        'Before',
        'Заголовок',
        'Готово',
        'Ещё',
        'After',
      ]);
      expect(note.blocks.first['marks'], [
        {'a': 0, 'b': 6, 's': 'italic'},
      ]);
      expect(note.blocks.last['marks'], [
        {'a': 0, 'b': 5, 's': 'bold'},
      ]);
      expect(note.blocks[2]['done'], isTrue);
      expect(note.blocks[3]['done'], isFalse);
      expect(
        editor.active?.selection,
        const TextSelection.collapsed(offset: 3),
      );
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.single['text'], 'BeforeDeleteAfter');
      final restored = note.blocks.single;
      editor.controller(restored).selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 17,
      );
      await editor.pasteWithMode('plain', targetBlock: restored);
      expect(note.blocks.single['text'], markdown);
      expect(note.blocks.single['type'], 'text');
    },
    variant: both,
  );

  testWidgets(
    'Android selection menu pastes checked and unchecked Markdown',
    (tester) async {
      final note = Note(id: 'markdown-touch', title: 'Touch fixture');
      final editor = await openEditor(
        tester,
        note,
        clipboard: () => '- [x] Готово\n- [ ] Потом',
      );
      final c = editor.controller(note.blocks.first);
      final state = tester.state<EditableTextState>(
        find.byWidgetPredicate((w) => w is EditableText && w.controller == c),
      );
      state.showToolbar();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(note.blocks.map((b) => b['type']), ['check', 'check']);
      expect(note.blocks.map((b) => b['done']), [true, false]);
      expect(find.byType(Checkbox), findsNWidgets(2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Literal HTML wrapper converts Markdown but keeps other rich HTML',
    (tester) async {
      var raw = '# Heading\n\n- [x] **Done**';
      var html = '<pre>$raw</pre>';
      final note = Note(id: 'markdown-html', title: 'Clipboard fixture');
      final editor = await openEditor(
        tester,
        note,
        clipboard: () => raw,
        html: () => html,
      );
      await ctrl(tester, LogicalKeyboardKey.keyV);
      expect(note.blocks.map((b) => b['text']), ['Heading', 'Done']);
      expect(note.blocks.last['done'], isTrue);
      editor.undo();
      await tester.pumpAndSettle();

      raw = '- Bold text';
      html = '<ul><li><b>Bold text</b></li></ul>';
      await editor.pasteWithMode('original', targetBlock: note.blocks.single);
      expect(note.blocks.single['text'], 'Bold text');
      expect(note.blocks.single['marks'], [
        {'a': 0, 'b': 9, 's': 'bold'},
      ]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    skip: !Platform.isWindows,
  );
}
