import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/notes_backup.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';

class _Library extends Library {
  Set<String>? applied;

  @override
  Future<({int newNotes, int restoredCopies})> importBackup(
    NotesBackup archive, {
    Set<String> restoreCopies = const {},
  }) async {
    applied = restoreCopies;
    return (newNotes: 1, restoredCopies: restoreCopies.length);
  }
}

void main() {
  for (final (label, size) in [
    ('wide', const Size(1100, 780)),
    ('phone', const Size(360, 640)),
  ]) {
    testWidgets(
      'Settings import previews an archive before selecting copies: $label',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final current = Note(id: 'old', title: 'current one', updated: 20);
        final lib = _Library()..notes.add(current);
        addTearDown(lib.dispose);
        final data = base64Encode(
          utf8.encode(
            jsonEncode({
              'format': 'folio',
              'version': 1,
              'notes': [
                Note(id: 'old', title: 'older title', updated: 10).json(),
                Note(id: 'fresh', title: 'new one', updated: 10).json(),
              ],
              'folders': [],
            }),
          ),
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockDecodedMessageHandler<String>(Native.channel, (
          raw,
        ) async {
          if ((jsonDecode(raw!) as Map)['method'] == 'pick') {
            return jsonEncode({
              'value': {'name': 'BACKUP.FOLIO', 'data': data},
            });
          }
          return '{"value":null}';
        });
        addTearDown(
          () => messenger.setMockDecodedMessageHandler(Native.channel, null),
        );

        await tester.pumpWidget(MaterialApp(home: Home(lib: lib)));
        Future<void> startImport() async {
          await tester.tap(
            find.byKey(
              ValueKey(
                label == 'phone' ? 'folders-more-menu' : 'workspace-more-menu',
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Settings'));
          await tester.pumpAndSettle();
          final action = find.text('Import');
          await tester.ensureVisible(action);
          await tester.tap(action);
          await tester.pumpAndSettle();
        }

        await startImport();
        expect(tester.takeException(), isNull);
        expect(find.text('Preview backup'), findsOneWidget);
        expect(
          find.text('New: 1 · Older: 1 · Same time: 0 · Newer: 0'),
          findsOneWidget,
        );
        expect(lib.applied, isNull);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(lib.applied, isNull);
        expect(lib.notes, [current]);

        await startImport();
        await tester.tap(find.byKey(const ValueKey('backup-copy-old')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('apply-backup')));
        await tester.pumpAndSettle();
        expect(lib.applied, {'old'});
        expect(find.text('Added: 1 · Restored copies: 1'), findsOneWidget);
      },
    );
  }
}
