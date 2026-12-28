import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/attachment_store.dart';
import 'package:folio/data/migrations.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';

Future<Library> fixture() async {
  final dir = await Directory.systemTemp.createTemp('mango-voice-capture-');
  addTearDown(() => dir.delete(recursive: true));
  final lib = Library()
    ..dataDirectory = dir.path
    ..attachments = AttachmentStore(dir.path);
  addTearDown(lib.dispose);
  if (Platform.isWindows) {
    await lib.db.open(dir.path);
  } else {
    // Real SQLite memory connection on Linux, with managed files in a temp dir.
    await lib.db.open(dir.path, searchOnly: true);
    await lib.db.execute(
      'CREATE TABLE records (id TEXT PRIMARY KEY, kind TEXT NOT NULL, payload TEXT NOT NULL)',
    );
    await lib.db.execute(
      'CREATE TABLE settings (id TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
  }
  await DatabaseMigrations.run(lib.db, dir.path, lib.attachments);
  await lib.db.execute(
    'CREATE TABLE IF NOT EXISTS attachment_cleanup (rel_path TEXT PRIMARY KEY)',
  );
  return lib;
}

const bytes = <int>[
  0,
  0,
  0,
  24,
  102,
  116,
  121,
  112,
  77,
  52,
  65,
  32,
  0,
  0,
  0,
  0,
];
final audio = base64Encode(bytes);

Future<List<String>> records(Library lib) =>
    lib.db.query("SELECT payload FROM records WHERE kind='note'");
Future<List<FileSystemEntity>> binaryFiles(Library lib) async {
  final dir = Directory('${lib.dataDirectory}/attachments');
  return await dir.exists() ? dir.list().toList() : [];
}

class PausedStore extends AttachmentStore {
  PausedStore(super.rootDir);
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<AttachmentMeta> saveBase64({
    required String noteId,
    required String name,
    required String base64Data,
    String? existingId,
  }) async {
    entered.complete();
    await release.future;
    return super.saveBase64(
      noteId: noteId,
      name: name,
      base64Data: base64Data,
      existingId: existingId,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const unsupported = !bool.fromEnvironment('dart.library.io');

  test(
    'Local transcription inserts once before original audio, preserves manual text and durable attachment',
    () async {
      final lib = await fixture();
      final note = (await lib.createVoiceNote(
        SystemFolders.notes,
        audio,
        300,
      ))!;
      final clip = note.blocks.first;
      final clipId = clip['id'] as String;
      final clipPath = clip['relPath'];
      expect(clip['voiceCapture'], isTrue);
      expect(clip['voiceTranscriptBlockId'], isNull);
      // Audio was already committed before the asynchronous ASR result.
      expect(await records(lib), hasLength(1));
      expect(await binaryFiles(lib), hasLength(1));
      final originalText = note.blocks.last..['text'] = 'Manual edit';
      lib.changed(note);
      expect(
        lib.insertVoiceTranscript(
          note,
          clipId,
          '  Распознанный текст\nСтрока 2  ',
        ),
        isTrue,
      );
      final text = note.blocks.first;
      expect(text['text'], 'Распознанный текст\nСтрока 2');
      expect(clip['voiceTranscriptBlockId'], text['id']);
      expect(note.blocks[1], same(clip));
      expect(note.blocks.last, same(originalText));
      expect(originalText['text'], 'Manual edit');
      expect(clip['data'], audio);
      expect(clip['relPath'], clipPath);
      expect(
        lib.insertVoiceTranscript(note, clipId, 'Must not duplicate'),
        isFalse,
      );
      await lib.flush();
      final restored = Note.fromStorage((await records(lib)).single);
      expect(
        restored.blocks.map((b) => b['id']),
        note.blocks.map((b) => b['id']),
      );
      expect(restored.blocks.first['text'], text['text']);
      expect(restored.blocks[1]['voiceTranscriptBlockId'], text['id']);
      expect(restored.blocks[1]['relPath'], clipPath);
      expect(restored.blocks.last['text'], 'Manual edit');
      await lib.ensureNoteAttachmentsLoaded(restored, requireBytes: true);
      expect(restored.blocks[1]['data'], audio);
      expect(await binaryFiles(lib), hasLength(1));
      note.blocks.remove(text);
      lib.changed(note);
      expect(
        lib.insertVoiceTranscript(note, clipId, 'User deleted the result'),
        isFalse,
      );
      await lib.flush();
      expect(note.blocks, [clip, originalText]);
    },
    skip: unsupported,
  );

  test(
    'Stale, locked, deleted, purged, ambiguous and non-capture audio reject ASR without changing note; retry remains possible',
    () async {
      final lib = await fixture();
      final note = (await lib.createVoiceNote(
        SystemFolders.notes,
        audio,
        300,
      ))!;
      final clip = note.blocks.first;
      final clipId = clip['id'] as String;
      expect(lib.insertVoiceTranscript(note, clipId, '  '), isFalse);
      expect(lib.insertVoiceTranscript(note, clipId, 'x' * 200001), isFalse);
      expect(lib.insertVoiceTranscript(note, 'missing-id', 'Result'), isFalse);
      expect(
        lib.insertVoiceTranscript(Note.from(note.json()), clipId, 'Result'),
        isFalse,
      );
      note.locked = true;
      expect(lib.insertVoiceTranscript(note, clipId, 'Result'), isFalse);
      note.locked = false;
      note.cipher = 'protected content';
      expect(lib.insertVoiceTranscript(note, clipId, 'Result'), isFalse);
      note.cipher = '';
      note.deleted = 100;
      expect(lib.insertVoiceTranscript(note, clipId, 'Result'), isFalse);
      note.deleted = null;
      note.purged = true;
      expect(lib.insertVoiceTranscript(note, clipId, 'Result'), isFalse);
      note.purged = false;
      final duplicate = Map<String, dynamic>.of(clip);
      note.blocks.add(duplicate);
      expect(lib.insertVoiceTranscript(note, clipId, 'Result'), isFalse);
      note.blocks.removeLast();
      clip['voiceCapture'] = false;
      expect(lib.insertVoiceTranscript(note, clipId, 'Result'), isFalse);
      clip['voiceCapture'] = true;
      expect(clip['voiceTranscriptBlockId'], isNull);
      expect(note.blocks.length, 2);
      // ASR failure is represented by no result, not a consumed marker.
      expect(lib.insertVoiceTranscript(note, clipId, 'Retry succeeds'), isTrue);
      await lib.flush();
      expect(note.blocks.length, 3);
    },
    skip: unsupported,
  );

  test(
    'Folder removed while bytes are staging fails closed and rolls back',
    () async {
      final lib = await fixture();
      final folder = Folder(id: 'vanishing', name: 'Vanishing');
      lib.folders.add(folder);
      await lib.db.put(folder.id, 'folder', folder.json());
      final store = PausedStore(lib.dataDirectory);
      lib.attachments = store;
      final pending = lib.createVoiceNote(folder.id, audio, 200);
      final check = expectLater(pending, throwsStateError);
      await store.entered.future;
      expect(lib.notes, isEmpty);
      folder.removed = true;
      store.release.complete();
      await check;
      await lib.flush();
      expect(lib.notes, isEmpty);
      expect(await records(lib), isEmpty);
      expect(await lib.db.query('SELECT id FROM attachments'), isEmpty);
      expect(await binaryFiles(lib), isEmpty);
    },
    skip: unsupported,
  );

  test(
    'Invalid capture and virtual destinations never create any note',
    () async {
      final lib = await fixture();
      for (final (folder, data, duration) in [
        (SystemFolders.notes, '', 100),
        (SystemFolders.notes, '!bad base64', 100),
        (SystemFolders.notes, audio, -1),
        (SystemFolders.notes, audio, 0),
        (SystemFolders.notes, audio, 1200001),
        (SystemFolders.notes, 'A' * (35 * 1024 * 1024 + 1), 100),
        (SystemFolders.deleted, audio, 100),
        (SystemFolders.all, audio, 100),
        (SystemFolders.pinned, audio, 100),
        ('nonexistent', audio, 100),
      ]) {
        expect(await lib.createVoiceNote(folder, data, duration), isNull);
      }
      expect(lib.notes, isEmpty);
      expect(await records(lib), isEmpty);
      expect(await binaryFiles(lib), isEmpty);
    },
    skip: unsupported,
  );

  test(
    'Durable nested folder capture is exposed only as a complete note, localized, with recoverable bytes',
    () async {
      final lib = await fixture();
      lib.language = 'ru';
      final parent = Folder(id: 'parent', name: 'Parent');
      final folder = Folder(id: 'child', name: 'Child', parent: parent.id);
      lib.folders.addAll([parent, folder]);
      for (final f in lib.folders) {
        await lib.db.put(f.id, 'folder', f.json());
      }
      final observed = <int>[];
      lib.addListener(() {
        if (lib.notes.isNotEmpty) {
          expect(lib.notes.single.blocks.first['voiceDurationMs'], 1500);
          expect(lib.notes.single.blocks.first['relPath'], isA<String>());
        }
        observed.add(lib.notes.length);
      });
      final note = (await lib.createVoiceNote(folder.id, audio, 1500))!;
      await lib.flush();
      expect(observed, containsAllInOrder([0, 1]));
      expect(note.folder, folder.id);
      expect(note.title, 'Голосовая заметка');
      expect(note.locked, isFalse);
      expect(note.blocks.length, 2);
      final file = note.blocks.first;
      expect(file['type'], 'file');
      expect(file['name'], startsWith('Голосовая заметка '));
      expect(file['name'], endsWith('.m4a'));
      expect(file['voiceDurationMs'], 1500);
      expect(file['data'], audio);
      expect(file['size'], bytes.length);
      expect(file['sha256'], isA<String>());
      expect(note.blocks.last['type'], 'text');
      expect(note.blocks.last['text'], '');
      expect(await lib.db.query('SELECT note_id FROM attachments'), [note.id]);
      expect(await binaryFiles(lib), hasLength(1));
      final stored = Note.fromStorage((await records(lib)).single);
      expect(stored.id, note.id);
      expect(stored.blocks.first.containsKey('data'), isFalse);
      expect(stored.blocks.first['voiceDurationMs'], 1500);
      await lib.ensureNoteAttachmentsLoaded(stored);
      expect(stored.blocks.first['data'], audio);
    },
    skip: unsupported,
  );

  test(
    'Removed ancestor, smart folder or persisted cross-window deletion are rejected',
    () async {
      final lib = await fixture();
      final removed = Folder(id: 'removed', name: 'Removed', removed: true);
      final child = Folder(id: 'child', name: 'Child', parent: removed.id);
      final smart = Folder(id: 'smart', name: 'Smart', rule: 'tag:work');
      final stale = Folder(id: 'stale', name: 'Stale');
      lib.folders.addAll([removed, child, smart, stale]);
      for (final f in lib.folders) {
        await lib.db.put(f.id, 'folder', {
          ...f.json(),
          if (f == stale) 'removed': true,
        });
      }
      for (final f in lib.folders) {
        expect(await lib.createVoiceNote(f.id, audio, 200), isNull);
      }
      expect(lib.notes, isEmpty);
      expect(await records(lib), isEmpty);
      expect(await lib.db.query('SELECT id FROM attachments'), isEmpty);
    },
    skip: unsupported,
  );

  test(
    'Real SQLite write failure rolls back attachment bytes and new note, and retry works',
    () async {
      final lib = await fixture();
      await lib.db.execute(
        "CREATE TRIGGER reject_voice BEFORE INSERT ON records WHEN NEW.kind='note' BEGIN SELECT RAISE(ABORT,'disk full'); END",
      );
      await expectLater(
        lib.createVoiceNote(SystemFolders.notes, audio, 200),
        throwsStateError,
      );
      await lib.flush();
      expect(lib.notes, isEmpty);
      expect(await records(lib), isEmpty);
      expect(await lib.db.query('SELECT id FROM attachments'), isEmpty);
      expect(await binaryFiles(lib), isEmpty);
      expect(lib.saveFailed, isFalse);
      await lib.db.execute('DROP TRIGGER reject_voice');
      final note = await lib.createVoiceNote(SystemFolders.notes, audio, 200);
      expect(note, isNotNull);
      expect(note!.title, 'Voice note');
      expect(lib.notes, [note]);
      expect(await records(lib), hasLength(1));
      expect(await binaryFiles(lib), hasLength(1));
    },
    skip: unsupported,
  );
}
