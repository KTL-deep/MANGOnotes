import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';

class RecordingLibrary extends Library {
  int changes = 0;
  @override
  void changed(Note note) {
    changes++;
  }
}

Map<String, dynamic> check(String id, {bool done = false}) => {
  'id': id, 'type': 'check', 'text': 'Synthetic item', 'done': done,
};

void main() {
  test('widget toggles only the current stable ID, never overwrites another edit', () {
    final lib = RecordingLibrary();
    addTearDown(lib.dispose);
    final note = Note(id: 'test', title: 'Edited title', blocks: [
      check('a'), check('b'),
    ]);
    lib.notes.add(note);
    note.blocks.last['text'] = 'Concurrent edit';
    expect(lib.toggleWidgetCheck('test', 'a', false), true);
    expect(note.blocks.first['done'], true);
    expect(note.blocks.last['text'], 'Concurrent edit');
    expect(lib.changes, 1);
    expect(lib.toggleWidgetCheck('test', 'a', false), false);
    expect(lib.changes, 1);
    expect(lib.toggleWidgetCheck('test', 'a', true), true);
    expect(note.blocks.first['done'], false);
  });

  test('protected, deleted, purged, inaccessible folder and duplicate ID fail closed', () {
    final lib = RecordingLibrary();
    addTearDown(lib.dispose);
    final note = Note(id: 'test', blocks: [check('a')]);
    lib.notes.add(note);
    for (final n in [
      Note(id: 'locked', locked: true, blocks: [check('a')]),
      Note(id: 'cipher', cipher: 'synthetic', blocks: [check('a')]),
      Note(id: 'trash', deleted: 1, blocks: [check('a')]),
      Note(id: 'purged', purged: true, blocks: [check('a')]),
      Note(id: 'missing-folder', folder: 'absent', blocks: [check('a')]),
    ]) {
      lib.notes.add(n);
      expect(lib.widgetNote(n.id), null);
      expect(lib.toggleWidgetCheck(n.id, 'a', false), false);
    }
    note.blocks.add(check('a'));
    expect(lib.toggleWidgetCheck(note.id, 'a', false), false);
    expect(lib.toggleWidgetCheck(note.id, 'removed', false), false);
    expect(lib.changes, 0);
  });

  test('active editor callback and repository autosort share the standard behavior', () {
    final lib = RecordingLibrary()..autoSortChecklists = true;
    addTearDown(lib.dispose);
    final note = Note(id: 'test', blocks: [check('a'), check('b')]);
    lib.notes.add(note);
    expect(lib.toggleWidgetCheck('test', 'a', false), true);
    expect(note.blocks.map((b) => b['id']), ['b', 'a']);
    expect(lib.toggleWidgetCheck('test', 'b', false, editorToggle: (b, value) {
      b['done'] = value;
      lib.changed(note);
    }), true);
    expect(note.blocks.first['done'], true);
    expect(lib.changes, 2);
  });
}
