import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/data/note_collaboration.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'update handoff refuses active sync or failed saving, blocks network until release',
    () async {
      final lib = Library();
      addTearDown(lib.dispose);
      lib.syncing = true;
      expect(lib.beginUpdateHandoff(), false);
      lib.syncing = false;
      lib.saveFailed = true;
      expect(lib.beginUpdateHandoff(), false);
      lib.saveFailed = false;
      expect(lib.beginUpdateHandoff(), true);
      expect(lib.updateHandoffActive, true);
      expect(lib.beginUpdateHandoff(), false);
      await HttpOverrides.runZoned(
        () async {
          await lib.sync('https://example.invalid/sync', 'fixture', 'fixture');
          await lib.syncSilent();
          await lib.syncActiveProvider();
        },
        createHttpClient: (_) =>
            throw StateError('Update handoff must not start network'),
      );
      expect(lib.syncing, false);
      lib.endUpdateHandoff();
      expect(lib.updateHandoffActive, false);
      expect(lib.beginUpdateHandoff(), true);
      lib.endUpdateHandoff();
    },
  );
  test(
    'collaboration handoff prevents new actions until work resumes',
    () async {
      final lib = Library();
      addTearDown(lib.dispose);
      final c = NoteCollaboration(lib, onIssue: (_, _) {}, onChanged: (_) {});
      addTearDown(c.dispose);
      expect(await c.beginUpdateHandoff(), true);
      expect(await c.beginUpdateHandoff(), false);
      final note = lib.create();
      await expectLater(
        c.share(note, Uri.parse('https://example.invalid'), 'fixture'),
        throwsStateError,
      );
      c.endUpdateHandoff();
      expect(await c.beginUpdateHandoff(), true);
      c.endUpdateHandoff();
    },
  );
}
