import 'package:folio/ui/compact_settings_switch.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/database.dart';
import 'package:folio/library.dart';
import 'package:folio/platform.dart';

import 'webdav_settings_test.dart' show button, panel, tap;

const _url = 'https://cloud.example/notes/sync-v2.folio';

class _Library extends Library {
  int checks = 0, syncs = 0;
  @override
  Future<WebDavCheckResult> testWebDavConnection(String endpoint, String user, String password) async {
    checks++;
    throw StateError('Unexpected check.');
  }
  @override
  Future<void> sync(String endpoint, String user, String password) async {
    syncs++;
    expect((endpoint, user, password), (_url, 'saved', 'saved-pass'));
  }
}

void main() {
  testWidgets('saved switches survive close/reopen without a WebDAV request', (tester) async {
    late Directory dir;
    late NoteDatabase sqlite;
    // Construct the save queue in the widget test's clock zone. Only SQLite
    // startup and the isolate that loads notes need the real asynchronous zone.
    var lib = _Library();
    final dbWrites = <String>[];
    Completer<void>? blockPreferenceWrite;
    bool rejectPreferenceWrite = false;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler<String>(Native.channel, (data) async {
      final op = jsonDecode(data!) as Map;
      final sql = (op['args'] as Map)['sql'] as String?;
      Object? value = true;
      switch (op['method']) {
        case 'dbQuery':
          value = await sqlite.query(sql!);
        case 'dbExec':
          final isPreference = sql!.startsWith('INSERT OR REPLACE INTO settings VALUES');
          if (isPreference) {
            dbWrites.add(sql);
            final pending = blockPreferenceWrite;
            if (pending != null) await pending.future;
            if (rejectPreferenceWrite) return '{"error":"synthetic SQLite write failure"}';
          }
          await sqlite.execute(sql.replaceFirst(
            RegExp(r'^CREATE TABLE IF NOT EXISTS '), 'CREATE TABLE IF NOT EXISTS disk.',
          ));
        case 'unprotectSecret':
          expect((op['args'] as Map)['data'], 'sealed-test');
          value = 'saved-pass';
        case 'protect':
          fail('Changing automatic sync should never re-seal credentials.');
      }
      return jsonEncode({'value': value});
    });
    addTearDown(() => messenger.setMockDecodedMessageHandler(Native.channel, null));

    Future<void> open({bool seed = false}) async {
      sqlite = NoteDatabase();
      await sqlite.open(dir.path, searchOnly: true); // Linux SQLite FFI bridge.
      await sqlite.execute('ATTACH DATABASE ${NoteDatabase.quote('${dir.path}/test.sqlite')} AS disk');
      await sqlite.execute('PRAGMA user_version=2');
      await sqlite.execute('CREATE TABLE IF NOT EXISTS disk.records (id TEXT PRIMARY KEY, kind TEXT, payload TEXT)');
      await sqlite.execute('CREATE TABLE IF NOT EXISTS disk.settings (id TEXT PRIMARY KEY, value TEXT)');
      await sqlite.execute('CREATE TABLE IF NOT EXISTS disk.attachments (rel_path TEXT)');
      await sqlite.execute('CREATE TABLE IF NOT EXISTS disk.recent_notes (note_id TEXT PRIMARY KEY, opened_at INTEGER)');
      if (seed) {
        for (final (key, value) in [
          ('webDavUrl', _url),
          ('webDavUser', 'saved'),
          ('webDavPassCipher', 'sealed-test'),
        ]) {
          await sqlite.setting(key, value);
        }
      }
      await lib.open(directory: dir.path);
    }

    final edit = button('webdav-sync-edit'), startup = button('webdav-sync-startup');
    bool checked(Finder target) => tester.widget<CompactSettingsSwitch>(target).value;

    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('folio-auto-pref');
      addTearDown(() => dir.delete(recursive: true));
      await open(seed: true);
    });
    try {
      await tester.pumpWidget(panel(lib));
      expect(checked(startup), true);
      expect(checked(edit), false);
      await tap(tester, edit);
      expect(checked(edit), true);
      expect(lib.checks + lib.syncs, 0);

      // Close the settings before SQLite acknowledges the second switch change.
      blockPreferenceWrite = Completer<void>();
      await tester.ensureVisible(startup);
      await tester.pumpAndSettle();
      await tester.tap(startup);
      await tester.pump();
      expect(checked(startup), false);
      expect(tester.widget<CompactSettingsSwitch>(startup).onChanged, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      blockPreferenceWrite.complete();
      blockPreferenceWrite = null;
      await lib.flush();
      expect(lib.checks + lib.syncs, 0);
      expect(dbWrites, [
        "INSERT OR REPLACE INTO settings VALUES ('webDavSyncOnEdit','true')",
        "INSERT OR REPLACE INTO settings VALUES ('webDavSyncOnStartup','false')",
      ]);
      lib.dispose();
      sqlite.close();
      lib = _Library();
      await tester.runAsync(() => open());
      await tester.pumpWidget(panel(lib));
      expect(checked(startup), false);
      expect(checked(edit), true);
      expect(lib.checks + lib.syncs, 0);

      lib.create();
      expect(lib.syncPending, true);
      await tester.pump(const Duration(milliseconds: 2499));
      expect(lib.syncs, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(lib.syncs, 1);
      await lib.flush();

      // A failed preference write must neither lie about its value nor
      // disable an existing preference. The next local write can be retried.
      rejectPreferenceWrite = true;
      await tap(tester, edit);
      expect(checked(edit), true);
      expect(find.textContaining('Could not save this sync preference'), findsOneWidget);
      rejectPreferenceWrite = false;

      lib.create();
      expect(lib.syncPending, true);
      await tap(tester, edit);
      expect(checked(edit), false);
      expect(lib.syncPending, false); // Turning off cancels an already queued edit.
      await tester.pump(const Duration(seconds: 3));
      expect(lib.syncs, 1);
      await lib.flush();
      await tester.pumpWidget(const SizedBox.shrink());
      lib.dispose();
      sqlite.close();
      lib = _Library();
      await tester.runAsync(() => open());
      await tester.pumpWidget(panel(lib));
      expect(checked(edit), false);
      expect(checked(startup), false);
      expect(lib.checks + lib.syncs, 0);
      expect(await sqlite.getSetting('webDavUrl'), _url);
      expect(await sqlite.getSetting('webDavUser'), 'saved');
      expect(await sqlite.getSetting('webDavPassCipher'), 'sealed-test');
    } finally {
      lib.dispose();
      sqlite.close();
    }
  }, skip: !Platform.isLinux);
}
