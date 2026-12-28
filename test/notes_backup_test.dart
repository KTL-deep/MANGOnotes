import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/attachment_store.dart';
import 'package:folio/data/notes_backup.dart';
import 'package:folio/data/migrations.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';

Map<String, dynamic> backup(
  List<Note> notes, {
  List<Folder> folders = const [],
}) => {
  'format': 'folio',
  'version': 1,
  'notes': notes.map((n) => n.json()).toList(),
  'folders': folders.map((f) => f.json()).toList(),
};

/// Windows uses real SQLite FFI instead of the native channel used on Android.
Future<void> openWindowsFixture(Library lib, Directory dir) async {
  await lib.db.open(dir.path);
  await DatabaseMigrations.run(lib.db,dir.path,lib.attachments);
  await lib.db.execute('CREATE TABLE IF NOT EXISTS attachment_cleanup (rel_path TEXT PRIMARY KEY)');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Preview is side-effect-free, classifies versions and hides locked titles',
    () {
      final current = [
        Note(id: 'old', title: 'original', updated: 20),
        Note(id: 'same', updated: 10),
        Note(id: 'newer', updated: 2),
        Note(id: 'locked', title: 'does not leak', updated: 20, locked: true),
        Note(id: 'purged', updated: 30, purged: true),
      ];
      final before = jsonEncode(current.map((n) => n.json()).toList());
      final snapshot = NotesBackup.parse(
        backup([
          Note(id: 'old', title: 'older copy', updated: 10),
          Note(id: 'same', updated: 10),
          Note(id: 'newer', updated: 10),
          Note(id: 'missing', updated: 10),
          Note(id: 'locked', title: 'formerly plain', updated: 10),
          Note(id: 'purged', updated: 10, purged: true),
        ]),
      );
      final rows = snapshot.preview(current);
      expect(rows.map((r) => r.relation), [
        BackupRelation.older,
        BackupRelation.sameTime,
        BackupRelation.newer,
        BackupRelation.newNote,
        BackupRelation.older,
      ]);
      expect(rows.last.title, isNull);
      expect(rows.last.canCopy, isFalse);
      expect(rows.first.title, 'older copy');
      expect(rows.first.canCopy, isTrue);
      expect(jsonEncode(current.map((n) => n.json()).toList()), before);
    },
  );

  test(
    'A syntactically valid archive still validates all attachment content',
    () {
      final blocks = [
        {
          'id': 'file',
          'type': 'file',
          'data': 'YWJj',
          'size': 3,
          'sha256': sha256.convert([97, 98, 99]).toString(),
        },
      ];
      Map<String, dynamic> fixture() => backup([Note(id: 'n', blocks: blocks)]);
      expect(NotesBackup.parse(fixture()).preview(const []), hasLength(1));
      blocks.single['data'] = 'QWJj'; // Same size, incorrect contents.
      expect(() => NotesBackup.parse(fixture()), throwsFormatException);
      blocks.single.remove('sha256'); // Older archives lack checksums.
      expect(NotesBackup.parse(fixture()).preview(const []), hasLength(1));
      blocks.single['data'] = '!%not-base64';
      expect(() => NotesBackup.parse(fixture()), throwsFormatException);
      blocks.single.remove('data');
      expect(() => NotesBackup.parse(fixture()), throwsFormatException);
      expect(() => NotesBackup.decode('wrong'), throwsFormatException);
      expect(
        () => NotesBackup.parse(backup([Note(id: 'n'), Note(id: 'n')])),
        throwsFormatException,
      );
    },
  );

  test(
    'Restores selected notes without replacing current records or leaking locks',
    () async {
      final dir = await Directory.systemTemp.createTemp('folio-backup-test');
      addTearDown(() => dir.delete(recursive: true));
      final lib = Library()..attachments = AttachmentStore(dir.path);
      addTearDown(lib.dispose);
      final existing = [
        Note(id: 'a', title: 'current A', updated: 20),
        Note(id: 'b', title: 'current B', updated: 20),
        Note(id: 'secret', title: 'stale state', updated: 20),
      ];
      lib.notes.addAll(existing);
      if (Platform.isWindows) {
        await openWindowsFixture(lib,dir);
        for(final n in existing) {
          await lib.db.put(n.id,'note', n.id=='secret'
            ? {...n.json(),'locked':true} : n.json());
        }
      }
      final committed = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockDecodedMessageHandler<String>(Native.channel, (
        request,
      ) async {
        final op = jsonDecode(request!) as Map<String, dynamic>;
        final sql = (op['args'] as Map)['sql'] as String;
        if (op['method'] == 'dbQuery') {
          return jsonEncode({
            'value': switch (sql) {
              'SELECT id FROM records' => ['a', 'b', 'secret'],
              "SELECT payload FROM records WHERE kind='note' AND id='secret'" =>
                ['{"locked":true}'],
              _ when sql.startsWith('SELECT payload FROM records') => [
                '{"locked":false}',
              ],
              _ => [],
            },
          });
        }
        committed.add(sql);
        return '{"value":true}';
      });
      addTearDown(
        () => messenger.setMockDecodedMessageHandler(Native.channel, null),
      );

      final archive = NotesBackup.parse(
        backup(
          [
            Note(
              id: 'a',
              title: 'old A',
              updated: 10,
              blocks: [
                {
                  'id': 'heading',
                  'type': 'text',
                  'text': 'Heading',
                  'heading': 1,
                  'marks': [
                    {'s': 'note:b#section|auto', 'a': 0, 'b': 7},
                    {'s': 'url:https://example.test', 'a': 0, 'b': 7},
                  ],
                },
                {
                  'id': 'f',
                  'type': 'file',
                  'name': 'abc.txt',
                  'data': 'YWJj',
                  'attachmentId': 'imported_attachment_id',
                  'relPath': 'foreign-path',
                },
              ],
            ),
            Note(
              id: 'b',
              title: 'old B',
              updated: 10,
              blocks: [
                {'id': 'section', 'type': 'text', 'text': 'section'},
                {
                  'id': 'b-link',
                  'type': 'link',
                  'noteId': 'a',
                  'sectionBlockId': 'heading',
                },
                {'id': 'x-link', 'type': 'link', 'noteId': 'unselected'},
              ],
            ),
            Note(id: 'secret', title: 'old secret', updated: 5),
            Note(id: 'brand-new', title: 'brand new', updated: 5),
            Note(
              id: 'locked-new',
              locked: true,
              cipher: 'opaque-platform-value',
              updated: 5,
            ),
          ],
          folders: [Folder(id: 'orig-folder', name: 'Folder')],
        ),
      );
      expect(committed, isEmpty);

      final summary = await lib.importBackup(
        archive,
        restoreCopies: {'a', 'b', 'secret', 'brand-new'},
      );
      expect(summary, (newNotes: 2, restoredCopies: 2));
      expect(lib.notes.take(3), orderedEquals(existing));
      expect(existing.map((n) => n.title), [
        'current A',
        'current B',
        'stale state',
      ]);
      final a = lib.notes.singleWhere((n) => n.title == 'old A');
      final b = lib.notes.singleWhere((n) => n.title == 'old B');
      expect({a.id, b.id}.intersection({'a', 'b'}), isEmpty);
      expect(a.folder, SystemFolders.imported);
      expect(a.blocks.first['id'], 'heading');
      expect(a.blocks.first['marks'][0]['s'], 'note:${b.id}#section|auto');
      expect(a.blocks.first['marks'][1]['s'], 'url:https://example.test');
      expect(b.blocks[1]['noteId'], a.id);
      expect(b.blocks[1]['sectionBlockId'], 'heading');
      expect(b.blocks[2]['noteId'], 'unselected');
      final file = a.blocks.last;
      expect(file['attachmentId'], isNot('imported_attachment_id'));
      expect(
        await lib.attachments.readBase64(file['relPath'] as String),
        'YWJj',
      );
      expect(lib.notes.any((n) => n.title == 'old secret'), isFalse);
      expect(
        lib.notes.singleWhere((n) => n.id == 'locked-new').cipher,
        'opaque-platform-value',
      );
      expect(
        lib.notes.singleWhere((n) => n.id == 'brand-new').title,
        'brand new',
      );
      expect(lib.folders.single.name, 'Folder');
      if(Platform.isWindows) {
        final savedA=(await lib.db.query("SELECT payload FROM records WHERE id='a'")).single;
        final savedB=(await lib.db.query("SELECT payload FROM records WHERE id='b'")).single;
        final savedSecret=(await lib.db.query("SELECT payload FROM records WHERE id='secret'")).single;
        expect(jsonDecode(savedA)['title'],'current A');
        expect(jsonDecode(savedB)['title'],'current B');
        expect(jsonDecode(savedSecret)['locked'],true);
        expect((await lib.db.query("SELECT id FROM records WHERE kind='note'")).toSet(),
          lib.notes.map((n)=>n.id).toSet());
      } else {
        expect(committed.first, 'BEGIN IMMEDIATE');
        expect(committed.last, 'COMMIT');
        expect(
          committed.where((sql) => sql.contains('REPLACE INTO records')),
          isEmpty,
        );
      }
    },
  );

  test(
    'When an insert fails, rollback leaves no partially restored notes or files',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'folio-backup-rollback-test',
      );
      addTearDown(() => dir.delete(recursive: true));
      final lib = Library()..attachments = AttachmentStore(dir.path);
      addTearDown(lib.dispose);
      final first = Note(
        id: 'first',
        blocks: [
          {'id': 'f', 'type': 'file', 'name': 'test.txt', 'data': 'YWJj'},
        ],
      );
      final existing = Note(id: 'outside', title: 'untouched');
      lib.notes.add(existing);
      if(Platform.isWindows) {
        await openWindowsFixture(lib,dir);
        await lib.db.put(existing.id,'note',existing.json());
        // Real SQL fault inside the transaction, after the first insert.
        await lib.db.execute("CREATE TRIGGER reject_second BEFORE INSERT ON records WHEN NEW.id='second' BEGIN SELECT RAISE(ABORT,'disk full'); END");
      }
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final sqlLog = <String>[];
      messenger.setMockDecodedMessageHandler<String>(Native.channel, (
        request,
      ) async {
        final op = jsonDecode(request!) as Map<String, dynamic>;
        final sql = (op['args'] as Map)['sql'] as String;
        sqlLog.add(sql);
        if (op['method'] == 'dbQuery') return '{"value":[]}';
        if (sql.startsWith("INSERT INTO records VALUES ('second'")) {
          return '{"error":"disk full"}';
        }
        return '{"value":true}';
      });
      addTearDown(
        () => messenger.setMockDecodedMessageHandler(Native.channel, null),
      );
      final archive = NotesBackup.parse(backup([first, Note(id: 'second')]));
      await expectLater(lib.importBackup(archive), throwsStateError);
      await lib.flush();
      expect(lib.notes, [existing]);
      if(Platform.isWindows) {
        expect(await lib.db.query('SELECT id FROM records'),['outside']);
        expect(await lib.db.query('SELECT id FROM attachments'),isEmpty);
      } else {
        expect(sqlLog.last, 'ROLLBACK');
      }
      expect(
        await Directory('${dir.path}/attachments').list().toList(),
        isEmpty,
      );
    },
  );

  test('Large synthetic library preview returns the expected counts', () {
    final current = List.generate(5000, (i) => Note(id: 'id$i', updated: 20));
    final snapshot = NotesBackup.parse(
      backup(List.generate(10000, (i) => Note(id: 'id$i', updated: 10))),
    );
    final rows = snapshot.preview(current);
    expect(
      rows.where((r) => r.relation == BackupRelation.older),
      hasLength(5000),
    );
    expect(
      rows.where((r) => r.relation == BackupRelation.newNote),
      hasLength(5000),
    );
  });
}
