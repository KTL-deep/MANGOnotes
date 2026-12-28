import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/platform.dart';

class _Library extends Library {
  _Library({required bool speech}) : super(androidSpeechFlavor: speech);
  int webDavCalls = 0;
  @override
  Future<void> sync(String endpoint, String user, String password) async {
    webDavCalls++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Real OS SQLite and app Library.open(), dedicated temporary profiles only.
  for (final speech in [false, true]) {
    test(
      'Archived Drive: startup, edit, manual, restart, explicit choice ($speech)',
      () async {
        var networkAttempts = 0;
        await HttpOverrides.runZoned(
          () async {
            final dir = await Directory.systemTemp.createTemp(
              'mango-archived-drive-test-',
            );
            final calls = <String>[];
            final messenger = TestDefaultBinaryMessengerBinding
                .instance
                .defaultBinaryMessenger;
            messenger.setMockDecodedMessageHandler(Native.channel, (raw) async {
              final method = jsonDecode(raw!)['method'] as String;
              calls.add(method);
              return jsonEncode({
                'value': method == 'unprotectSecret' ? 'synthetic-only' : null,
              });
            });
            _Library? live;
            Future<_Library> open() async {
              final lib = _Library(speech: speech);
              live = lib;
              await lib.open(directory: dir.path);
              return lib;
            }

            Future<void> close() async {
              await live?.flush();
              live?.dispose();
              live = null;
            }

            final settings = {
              'googleDriveAccountId': 'fixture',
              'googleDriveAccountEmail': 'x@example.invalid',
              'googleDriveFolderId': 'folder1',
              'googleDriveHasHistory': 'true',
              'googleDriveSyncOnStartup': 'true',
              'googleDriveSyncOnEdit': 'true',
              'webDavUrl': 'https://example.invalid/fixture',
              'webDavUser': 'test',
              'webDavPassCipher': 'fixture-bytes',
              'webDavSyncOnStartup': 'true',
              'webDavSyncOnEdit': 'true',
              'driveV1:fixture': 'preserve',
            };
            try {
              var lib = await open();
              expect(lib.googleDriveAvailable, isFalse);
              expect(lib.hasActiveSyncConfig, isFalse);
              final note = lib.create()..title = 'before upgrade';
              lib.changed(note);
              await lib.flush();
              for (final e in settings.entries) {
                await lib.db.setting(e.key, e.value);
              }
              await lib.db.setting('syncProvider', 'googleDrive');
              final seal = File.fromUri(
                dir.uri.resolve('.google-drive-auth.enc'),
              );
              await seal.writeAsBytes([5, 12, 8]);
              await close();
              lib = await open();
              expect(lib.syncProvider, 'none');
              expect(lib.syncProviderChoicePending, isTrue);
              expect(lib.activeSyncOnStartup, isFalse);
              expect(lib.activeSyncOnEdit, isFalse);
              await lib.syncSilent();
              await lib.syncActiveProvider();
              final edit = lib.notes.singleWhere((n) => n.id == note.id);
              edit.title = 'locally edited';
              lib.changed(edit);
              await lib.flush();
              expect(lib.syncPending, isFalse);
              await expectLater(
                lib.connectGoogleDrive(confirmAccount: (_) async => true),
                throwsStateError,
              );
              await expectLater(
                lib.setActiveSyncProvider('googleDrive'),
                throwsStateError,
              );
              await expectLater(lib.disconnectGoogleDrive(), throwsStateError);
              expect(lib.webDavCalls, 0);
              await close();
              lib = await open();
              expect(lib.syncProviderChoicePending, isTrue);
              expect(
                lib.notes.singleWhere((n) => n.id == note.id).title,
                'locally edited',
              );
              final selected = speech ? 'webdav' : 'none';
              await lib.setActiveSyncProvider(selected);
              await close();
              lib = await open();
              expect(lib.syncProvider, selected);
              expect(lib.syncProviderChoicePending, isFalse);
              await lib.syncSilent();
              expect(lib.webDavCalls, speech ? 1 : 0);
              for (final e in settings.entries) {
                expect(await lib.db.getSetting(e.key), e.value, reason: e.key);
              }
              expect(await seal.readAsBytes(), [5, 12, 8]);
              expect(
                calls.where(
                  (m) => m.toLowerCase().contains('google') || m == 'openUrl',
                ),
                isEmpty,
              );
            } finally {
              await close();
              messenger.setMockDecodedMessageHandler(Native.channel, null);
              await dir.delete(recursive: true);
            }
          },
          createHttpClient: (_) {
            networkAttempts++;
            throw StateError(
              'No outbound HTTP client is allowed for this fixture.',
            );
          },
        );
        expect(networkAttempts, 0);
      },
      skip: !Platform.isWindows,
    );
  }
}
