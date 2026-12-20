import 'dart:convert';
import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/note_search_index.dart';
import 'package:folio/database.dart';
import 'package:folio/models.dart';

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
