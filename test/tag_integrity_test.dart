import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/editor/link_utils.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';

class _RecordedLibrary extends Library {
  final saved = <String, String>{};

  @override
  void changed(Note note) => saved[note.id] = jsonEncode(note.json());
}

const _url = 'https://example.test/guide/#а';

Note _richNote() {
  const text = '😀 #а Мост #а https://example.test/guide/#а';
  final bridge = text.indexOf('Мост');
  final url = text.indexOf(_url);
  final tag = text.indexOf('#а');
  return Note(
    id: 'rich',
    title: 'План #а',
    tags: 'архив #а #готово',
    blocks: [
      {
        'id': 'description',
        'type': 'text',
        'text': text,
        'marks': [
          {'a': bridge, 'b': bridge + 4, 's': 'note:bridge#chapter'},
          {'a': bridge, 'b': bridge + 4, 's': 'bold'},
          {'a': url, 'b': url + _url.length, 's': 'url:$_url'},
          {'a': tag, 'b': tag + 2, 's': 'italic'},
        ],
      },
    ],
  );
}

void _expectLinks(Note note) {
  final block = note.blocks.first;
  final text = block['text'] as String;
  final links = LinkUtils.extractBlockLinks(block);
  expect(links, hasLength(2));
  expect(links.first.displayText, 'Мост');
  expect(links.first.noteId, 'bridge');
  expect(links.first.sectionBlockId, 'chapter');
  expect(links.last.displayText, _url);
  expect(links.last.url, _url);
  final bold = (block['marks'] as List).singleWhere((m) => m['s'] == 'bold');
  expect(text.substring(bold['a'] as int, bold['b'] as int), 'Мост');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'rename, merge and delete keep linked words and URLs at exact ranges',
    () async {
      final lib = _RecordedLibrary();
      addTearDown(lib.dispose);
      final note = _richNote();
      lib.notes.add(note);

      expect(await lib.renameTag('#а', '#проект'), 1);
      expect(note.title, 'План #проект');
      expect(note.tags, 'архив #проект #готово');
      final edited = note.blocks.first;
      expect(edited['text'], '😀 #проект Мост #проект $_url');
      expect(note.tagSet, {'#архив', '#проект', '#готово'});
      final italic = (edited['marks'] as List).singleWhere(
        (m) => m['s'] == 'italic',
      );
      expect(
        (edited['text'] as String).substring(
          italic['a'] as int,
          italic['b'] as int,
        ),
        '#проект',
      );
      _expectLinks(Note.fromStorage(lib.saved[note.id]!));

      expect(await lib.mergeTags('#проект', '#готово'), 1);
      expect(note.tags, 'архив #готово');
      _expectLinks(note);
      expect(await lib.deleteTags(['#готово', '#неизвестно']), 1);
      expect(note.title, 'План');
      expect(note.tags, 'архив');
      expect(note.blocks.first['text'], '😀 Мост $_url');
      expect(note.tagSet, {'#архив'});
      _expectLinks(Note.fromStorage(lib.saved[note.id]!));
    },
  );

  test(
    'rename, convert and delete tag-only table cells; styles stay put',
    () async {
      final lib = _RecordedLibrary();
      addTearDown(lib.dispose);
      const styles = {
        '0:0': {'bold': true, 'align': 'right'},
        '0:1': {'italic': true},
      };
      final table = <String, dynamic>{
        'id': 'facts',
        'type': 'table',
        'cells': const [
          ['#План', 'Текст #финал'],
        ],
        'cellStyles': styles,
      };
      final note = Note(id: 'table-note', blocks: [table]);
      lib.notes.add(note);
      expect(note.tagSet, {'#план', '#финал'});
      expect(await lib.renameTag('#план', '#архитектура'), 1);
      expect(await lib.convertTagToPlainText('#финал', onlyNote: note), 1);
      expect(table['cells'], [
        ['#архитектура', 'Текст финал'],
      ]);
      expect(await lib.deleteTag('#архитектура'), 1);
      final savedTable = Note.fromStorage(lib.saved[note.id]!).blocks.single;
      expect(savedTable['cells'], [
        ['', 'Текст финал'],
      ]);
      expect(savedTable['cellStyles'], styles);
      expect(lib.tags(), isEmpty);
    },
  );

  test('plain conversion preserves spans and protected notes', () async {
    final lib = _RecordedLibrary();
    addTearDown(lib.dispose);
    final note = _richNote();
    final locked = Note(
      id: 'locked',
      title: '#а',
      tags: 'архив #а',
      locked: true,
    );
    lib.notes.addAll([note, locked]);

    expect(await lib.convertTagToPlainText('#а'), 1);
    expect(note.blocks.first['text'], '😀 а Мост а $_url');
    expect(note.tags, 'архив #готово');
    expect(note.tagSet, {'#архив', '#готово'});
    _expectLinks(note);
    expect(await lib.convertTagToPlainText('#а', onlyNote: locked), 0);
    expect(locked.title, '#а');
    expect(locked.tags, 'архив #а');
    expect(lib.saved.containsKey('locked'), isFalse);
  });

  testWidgets('rename from the global tag menu refreshes the open editor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final lib = _RecordedLibrary()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = _richNote();
    lib.notes.add(note);
    await tester.pumpWidget(app.Folio(lib: lib));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swipe-rich')));
    await tester.pumpAndSettle();
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    final controller = editor.controller(note.blocks.first);
    expect(controller.text, contains('#а Мост'));

    final tag = find.byKey(const ValueKey('sidebar-tag-#а'));
    await tester.ensureVisible(tag);
    await tester.longPress(tag);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename tag…'));
    await tester.pumpAndSettle();
    final prompt = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(prompt, '#проект');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(controller.text, '😀 #проект Мост #проект $_url');
    expect(controller.marks, note.blocks.first['marks']);
    expect(editor.title.text, 'План #проект');
    _expectLinks(note);
    _expectLinks(Note.fromStorage(lib.saved[note.id]!));
  });

  test(
    'on-disk tag operation and mark ranges survive reopening',
    () async {
      final dir = await Directory.systemTemp.createTemp('mango-tag-integrity');
      var lib = Library();
      try {
        await lib.open(directory: dir.path);
        final note = _richNote();
        lib.notes.add(note);
        expect(await lib.renameTag('#а', '#проект'), 1);
        lib.dispose();

        lib = Library();
        await lib.open(directory: dir.path);
        final saved = lib.notes.singleWhere((n) => n.id == note.id);
        expect(saved.tags, 'архив #проект #готово');
        _expectLinks(saved);
      } finally {
        lib.dispose();
        await dir.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
}
