import 'dart:convert';
import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/note_search_index.dart';
import 'package:folio/database.dart';
import 'package:folio/models.dart';
import 'package:folio/library.dart';

Note restored(String id, String text, {bool locked = false}) {
  final note = Note(
    id: id,
    title: 'Title',
    blocks: [
      {'type': 'text', 'text': '$text #тег ${List.filled(9000, 'ж').join()}'},
    ],
  );
  final payload = note.json();
  if (locked) payload['locked'] = true;
  return Note.fromStorage(jsonEncode(payload));
}

class MissingFts extends NoteDatabase {
  @override
  Future<void> open(String directory, {bool searchOnly = false}) async {
    throw UnsupportedError('trigram unavailable');
  }
}

void main() {
  test('large note stays deferred across card, filters and sync JSON', () {
    final note = restored('lazy', 'Привет 😀');
    expect(note.isBodyDeferred, isTrue);
    expect(note.cardPreview, startsWith('Привет 😀'));
    expect(note.cardPreview.runes.length, 240);
    expect(note.effectiveTitle, 'Title');
    expect(note.tagSet, contains('#тег'));
    expect(note.plain, contains('Привет 😀'));
    final json = note.json();
    expect(note.isBodyDeferred, isTrue);
    expect(jsonEncode(Note.from(json).json()), jsonEncode(json));
    note.blocks.first['text'] = 'edited';
    expect(note.isBodyDeferred, isFalse);
    expect(note.cardPreview, 'edited');
  });

  test('file names and link previews do not keep unused tags alive', () {
    final note = Note(
      id: 'real-tags',
      title: 'Title #header',
      tags: '#temporary imported',
      blocks: [
        {'type': 'text', 'text': 'Visible #body'},
        {'type': 'check', 'text': 'Task #checklist'},
        {
          'type': 'table',
          'cells': [
            ['#table'],
          ],
        },
        {'type': 'file', 'name': '#temporary.png', 'data': 'abc'},
        {
          'type': 'link',
          'title': 'Preview #temporary',
          'url': 'https://example.test/guide/#temporary',
        },
      ],
    );
    expect(note.tagSet, contains('#temporary'));
    note.tags = 'imported';
    expect(note.tagSet, {
      '#header',
      '#body',
      '#checklist',
      '#table',
      '#imported',
    });
    expect(note.plain, contains('#temporary.png'));
  });

  test('purge and locked persistence cannot retain deferred metadata', () {
    final note = restored('protected', 'secret');
    note.locked = true;
    expect(note.json()['blocks'], isEmpty);
    note.blocks = [];
    expect(note.isBodyDeferred, isFalse);
    expect(note.plain, isNot(contains('secret')));
  });

  test(
    'actual trigram rejects only unchanged eligible bodies',
    () async {
      final hit = restored('hit', 'needle punctuation 😀');
      final miss = restored('miss', 'other');
      final locked = restored('locked', 'needle', locked: true);
      final notes = [
        hit,
        miss,
        locked,
        ...List.generate(47, (i) => Note(id: '$i')),
      ];
      final index = NoteSearchIndex();
      addTearDown(index.clear);
      final ready = Completer<void>();
      expect(index.lookup(notes, ['needle'], ready.complete), isNull);
      await ready.future.timeout(const Duration(seconds: 5));
      final skip = index.lookup(notes, ['needle'], () {})!;
      expect(skip(miss), isTrue);
      expect(skip(hit), isFalse);
      expect(skip(locked), isFalse);
      miss.blocks.first['text'] = 'needle';
      expect(skip(miss), isFalse);
      expect(index.lookup(notes, ['😀'], () {}), isNull);
      index.clear();
      expect(skip(miss), isFalse);
    },
    skip: !Platform.isLinux,
  );

  test(
    'Russian trigram agrees with public exact search before and after edits',
    () async {
      final hit = restored('hit-ru', '🚉 ПРИОЗЁРСК у берега. а7Яб. ЁЖИК.');
      final miss = restored('miss-ru', 'Берег и Приозерск без ё.');
      final split = restored('split-ru', 'Текст\u0000 ПРИОЗЁРСК у берега');
      final prefix = restored('prefix-ru', 'недоПРИОЗЁРСКский берег');
      final decomposed = restored('combining', 'приозе\u0308рск');
      final locked = restored('locked-ru', 'приозёрск', locked: true);
      final deleted = restored('deleted-ru', 'приозёрск')..deleted = 1;
      final notes = [
        hit,
        miss,
        split,
        prefix,
        decomposed,
        locked,
        deleted,
        ...List.generate(43, (i) => Note(id: 'ru-$i')),
      ];
      final index = NoteSearchIndex();
      final indexed = Library(searchIndex: index)..notes.addAll(notes);
      final exact = Library(
        searchIndex: NoteSearchIndex(database: MissingFts.new),
      )..notes.addAll(notes);
      addTearDown(indexed.dispose);
      addTearDown(exact.dispose);

      Set<String> ids(Library library, String query) => library
          .visible(SystemFolders.all, query)
          .map((note) => note.id)
          .toSet();

      const query = 'ПРИОЗЁРСК';
      final ready = Completer<void>();
      indexed.addListener(() {
        if (!ready.isCompleted) ready.complete();
      });
      // Cold lookup cannot hide a valid result while SQLite is preparing.
      expect(ids(indexed, query), {'hit-ru', 'split-ru', 'prefix-ru'});
      await ready.future.timeout(const Duration(seconds: 5));
      final skip = index.lookup(notes, ['приозёрск'], () {})!;
      expect(skip(miss), isTrue);
      expect(skip(split), isFalse, reason: 'embedded NUL is never indexed');
      expect(skip(locked), isFalse);
      expect(skip(deleted), isFalse);
      expect(ids(indexed, query), ids(exact, query));
      for (final q in [
        'а7Яб',
        'ёж',
        '🚉',
        'приозе\u0308рск',
        'Берег ПРИОЗЁРСК',
      ]) {
        expect(ids(indexed, q), ids(exact, q), reason: q);
      }

      // Same-tick mutable body and identity changes never use outdated
      // negative candidates, including a formerly missing note.
      miss.blocks.first['text'] = 'Приозёрск';
      final editedTitle = restored('prefix-ru', 'never indexed as this object')
        ..title = 'Приозёрск';
      final removed = notes.indexOf(prefix);
      indexed.notes[removed] = editedTitle;
      exact.notes[removed] = editedTitle;
      expect(skip(miss), isFalse);
      expect(skip(editedTitle), isFalse);
      expect(ids(indexed, query), ids(exact, query));
    },
    skip: !Platform.isLinux,
  );

  test('unsupported tokenizer leaves exact matching available', () async {
    final index = NoteSearchIndex(database: MissingFts.new);
    addTearDown(index.clear);
    final notes = List.generate(50, (i) => Note(id: '$i'));
    expect(
      index.lookup(notes, ['needle'], () => fail('not available')),
      isNull,
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      index.lookup(notes, ['needle'], () => fail('not available')),
      isNull,
    );
  });
}
