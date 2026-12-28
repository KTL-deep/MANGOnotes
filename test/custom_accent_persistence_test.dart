import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/database.dart';
import 'package:folio/library.dart';
import 'package:folio/platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'local SQLite keeps presets, confirmed HEX, last custom and partial-profile migration',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'folio-custom-accent',
      );
      final sqlite = NoteDatabase();
      await sqlite.open(directory.path, searchOnly: true);
      await sqlite.execute(
        'ATTACH DATABASE ${NoteDatabase.quote('${directory.path}/test.sqlite')} AS disk',
      );
      await sqlite.execute('PRAGMA user_version=2');
      await sqlite.execute(
        'CREATE TABLE IF NOT EXISTS disk.records (id TEXT PRIMARY KEY, kind TEXT, payload TEXT)',
      );
      await sqlite.execute(
        'CREATE TABLE IF NOT EXISTS disk.settings (id TEXT PRIMARY KEY, value TEXT)',
      );
      await sqlite.execute(
        'CREATE TABLE IF NOT EXISTS disk.attachments (rel_path TEXT)',
      );
      await sqlite.execute(
        'CREATE TABLE IF NOT EXISTS disk.recent_notes (note_id TEXT PRIMARY KEY, opened_at INTEGER)',
      );
      await sqlite.setting('accent', 'blue');
      final writes = <String>[];
      var failWrite = false;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockDecodedMessageHandler<String>(Native.channel, (
        data,
      ) async {
        final op = jsonDecode(data!) as Map;
        final sql = (op['args'] as Map)['sql'] as String?;
        Object? value = true;
        switch (op['method']) {
          case 'dbQuery':
            value = await sqlite.query(sql!);
          case 'dbExec':
            if (sql!.startsWith('INSERT OR REPLACE INTO settings VALUES') &&
                sql.contains("'customAccentHex'")) {
              writes.add(sql);
              if (failWrite) return '{"error":"synthetic local write failure"}';
            }
            await sqlite.execute(
              sql.replaceFirst(
                RegExp(r'^CREATE TABLE IF NOT EXISTS '),
                'CREATE TABLE IF NOT EXISTS disk.',
              ),
            );
        }
        return jsonEncode({'value': value});
      });
      var lib = Library();
      Future<void> restart() async {
        lib.dispose();
        lib = Library();
        await lib.open(directory: directory.path);
      }

      try {
        await lib.open(directory: directory.path);
        expect(lib.showSystemFolders, isTrue);
        expect(await sqlite.getSetting('showSystemFolders'), isNull);
        await lib.preference('showSystemFolders', 'false');
        await restart();
        expect(lib.showSystemFolders, isFalse);
        await lib.preference('showSystemFolders', 'true');
        await restart();
        expect(lib.showSystemFolders, isTrue);
        await sqlite.setting('showSystemFolders', 'legacy-unknown');
        await restart();
        expect(lib.showSystemFolders, isTrue);
        expect(lib.accent, 'blue'); // pre-feature setting is unchanged
        expect(lib.customAccentHex, isNull);
        expect(writes, isEmpty);
        // Older saved IDs (not their former color values) remain stable.
        for (final id in ['amber','blue','sage','plum','coral','slate']) {
          await sqlite.setting('accent', id);
          await restart();
          expect(lib.accent, id);
          expect(await sqlite.getSetting('accent'), id);
          expect(lib.customAccentHex, isNull);
          expect(writes, isEmpty);
        }
        await sqlite.setting('accent', 'blue');
        await restart();

        await expectLater(lib.setCustomAccent('oops'), throwsArgumentError);
        expect(writes, isEmpty);
        await lib.setCustomAccent('  abCd12 ');
        expect(lib.accent, '#ABCD12');
        expect(lib.customAccentHex, '#ABCD12');
        expect(
          writes.single,
          contains("('accent','#ABCD12'),('customAccentHex','#ABCD12')"),
        );
        expect(await sqlite.getSetting('accent'), '#ABCD12');
        expect(await sqlite.getSetting('customAccentHex'), '#ABCD12');
        failWrite = true;
        await expectLater(lib.setCustomAccent('#000000'), throwsStateError);
        expect(lib.accent, '#ABCD12');
        expect(lib.customAccentHex, '#ABCD12');
        expect(await sqlite.getSetting('accent'), '#ABCD12');
        expect(await sqlite.getSetting('customAccentHex'), '#ABCD12');
        failWrite = false;
        await restart();
        expect(lib.accent, '#ABCD12');
        expect(lib.customAccentHex, '#ABCD12');
        await lib.preference('theme', 'dark');
        await lib.preference('accent', 'sage');
        await restart();
        expect(lib.theme, 'dark');
        expect(lib.accent, 'sage');
        expect(lib.customAccentHex, '#ABCD12');
        await lib.preference('accent', lib.customAccentHex!);
        expect(lib.accent, '#ABCD12');
        // A partial profile containing an older raw active HEX is rehydrated
        // and the remembered swatch survives subsequently selecting a preset.
        await sqlite.setting('accent', 'fedcba');
        await sqlite.execute("DELETE FROM settings WHERE id='customAccentHex'");
        await lib.reloadFromDisk();
        expect(lib.accent, '#FEDCBA');
        expect(lib.customAccentHex, '#FEDCBA');
        await lib.preference('accent', 'coral');
        await restart();
        expect(lib.accent, 'coral');
        expect(lib.customAccentHex, '#FEDCBA');
        // A malformed local value cannot break theme resolution on launch.
        await sqlite.setting('accent', 'oops');
        await sqlite.setting('customAccentHex', '#11223344');
        await restart();
        expect(lib.accent, 'amber');
        expect(lib.customAccentHex, isNull);
        expect(lib.notes, isEmpty);
      } finally {
        lib.dispose();
        messenger.setMockDecodedMessageHandler(Native.channel, null);
        sqlite.close();
        await directory.delete(recursive: true);
      }
    },
    skip: !Platform.isLinux,
  );
}
