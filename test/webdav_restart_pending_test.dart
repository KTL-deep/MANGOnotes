import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/webdav_incremental.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('reopen derives Android pending only from committed active V2 profile', () async {
    final dir = await Directory.systemTemp.createTemp('folio-reopen');
    addTearDown(() => dir.delete(recursive: true));
    final saved = Note(id: 'demo', title: 'previous');
    final current = Note(id: 'demo', title: 'offline change');
    final locked = Note(id: 'locked', title: 'Protected')..locked = true;
    final folder = Folder(id: 'notes', name: 'Notes', order: -1000);
    const uri = 'https://example.test/private/sync-v2.folio';
    final wanted = 'webDavV2:${davDigest(utf8.encode(jsonEncode([uri, 'me'])))}';
    final settings = <String, String>{
      'webDavUrl': uri,
      'webDavUser': 'me',
      'webDavPassCipher': 'synthetic ciphertext',
      'webDavSyncOnStartup': 'false',
    };
    void baseline(Note note) {
      settings[wanted] = jsonEncode({
        'n:demo': davRecordDigest(portableNote(note.json())),
        'f:notes': davRecordDigest(folder.json()),
      });
    }
    baseline(saved);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler<String>(Native.channel, (data) async {
      final op = jsonDecode(data!) as Map;
      final sql = (op['args'] as Map)['sql'] as String?;
      final value = switch (op['method']) {
        'unprotectSecret' => 'fake app password',
        'dbQuery' => switch (sql) {
          'PRAGMA user_version' => ['2'],
          "SELECT payload FROM records WHERE kind='note'" => [
            jsonEncode(current.json()), jsonEncode(locked.json()),
          ],
          "SELECT payload FROM records WHERE kind='folder'" => [jsonEncode(folder.json())],
          _ when sql?.startsWith('SELECT value FROM settings WHERE id=') == true =>
            [if (settings[sql!.split("'")[1]] case final s?) s],
          _ => <String>[],
        },
        _ => true,
      };
      return jsonEncode({'value': value});
    });
    addTearDown(() => messenger.setMockDecodedMessageHandler(Native.channel, null));

    Future<(bool, bool, int?)> reopen(bool android) async {
      final lib = Library(androidDav: android);
      try {
        await lib.open(directory: dir.path);
        return (lib.hasUnsyncedWebDavChanges, lib.syncPending, lib.lastSyncedAt);
      } finally {
        lib.dispose();
      }
    }

    expect(await reopen(true), (true, false, null)); // Recovered without network.
    expect(await reopen(false), (false, false, null)); // Desktop untouched.
    baseline(current);
    expect(await reopen(true), (false, false, null)); // A locked note is ignored.
    settings[wanted] = '[]';
    expect(await reopen(true), (false, false, null)); // Don't block startup.
    baseline(saved);
    settings['webDavUser'] = 'another';
    expect(await reopen(true), (false, false, null)); // Never reuse another user baseline.
  });
}
