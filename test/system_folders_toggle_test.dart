import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:folio/platform.dart';

class _Library extends Library {
  final writes = <String>[];
  _Library() {
    language = 'en';
    defaultGroupBy = 'none';
    autoCorrect = false;
    folders.add(Folder(id: 'work', name: 'Work'));
    notes.addAll([
      Note(
        id: 'pinned',
        title: 'Pinned fixture',
        folder: 'work',
        pinned: true,
        tags: '#example',
      ),
      Note(
        id: 'trash',
        title: 'Deleted fixture',
        folder: 'work',
        deleted: DateTime.now().millisecondsSinceEpoch,
      ),
    ]);
  }
  @override
  Future<void> preference(String key, String value) async {
    if (key == 'showSystemFolders') {
      writes.add(value);
      showSystemFolders = value != 'false';
      notifyListeners();
    }
  }
}

Finder _k(String name) => find.byKey(ValueKey(name));
const _lower = [
  SystemFolders.recent,
  SystemFolders.pinned,
  SystemFolders.imported,
  SystemFolders.checklist,
  SystemFolders.attachments,
  SystemFolders.deleted,
];

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  for (final (width, scale, phone) in [
    (320.0, 2.0, true),
    (390.0, 1.0, true),
    (1280.0, 1.5, false),
  ]) {
    testWidgets('Only lower system folders collapse and re-open $width/$scale', (
      tester,
    ) async {
      if (phone) debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final lib = _Library();
      addTearDown(lib.dispose);
      await tester.pumpWidget(app.Folio(lib: lib));
      await tester.pumpAndSettle();
      final toggle = _k('system-folders-toggle');
      expect(lib.showSystemFolders, isTrue);
      for (final id in _lower) {
        expect(_k('sidebar-nav-$id'), findsOneWidget);
      }
      final handle = _k('system-folders-handle');
      expect(tester.getSize(handle), const Size(30, 4));
      expect(tester.getSize(toggle).height, phone ? 30 : 24);
      await _tap(tester, _k('sidebar-nav-pinned'));
      expect(find.text('Pinned fixture'), findsOneWidget);
      if (phone) await _tap(tester, _k('back-to-folders'));
      // Tap the line well away from its pill. The whole divider is a button.
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      final bounds = tester.getRect(toggle);
      await tester.tapAt(bounds.centerLeft + const Offset(24, 0));
      await tester.pumpAndSettle();
      expect(lib.showSystemFolders, isFalse);
      expect(lib.writes, ['false']);
      for (final id in _lower) {
        expect(_k('sidebar-nav-$id'), findsNothing);
      }
      for (final id in [SystemFolders.all, SystemFolders.quickNotes, 'work']) {
        expect(_k('sidebar-nav-$id'), findsOneWidget);
      }
      expect(_k('sidebar-tag-#example'), findsOneWidget);
      final semantic = find.ancestor(
        of: toggle,
        matching: find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.expanded == false &&
              w.properties.button == true,
        ),
      );
      expect(semantic, findsOneWidget);
      expect(
        tester.getCenter(handle).dx,
        closeTo(tester.getCenter(toggle).dx, .01),
      );
      if (!phone) expect(find.text('Pinned fixture'), findsOneWidget);
      await _tap(tester, toggle);
      expect(lib.writes, ['false', 'true']);
      for (final id in _lower) {
        expect(_k('sidebar-nav-$id'), findsOneWidget);
      }
      // The pinned view is still selected; collapsing never chooses another view.
      final active = find.ancestor(
        of: _k('sidebar-nav-pinned'),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.selected == true &&
              w.properties.button == true,
        ),
      );
      expect(active, findsOneWidget);
      await _tap(tester, _k('sidebar-nav-deleted'));
      expect(find.text('Deleted fixture'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  test(
    'Persist device-only divider preference in actual Windows SQLite',
    () async {
      final dir = await Directory.systemTemp.createTemp('mango-divider-');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockDecodedMessageHandler(
        Native.channel,
        (raw) async => jsonEncode({'value': null}),
      );
      Library? lib;
      Future<Library> reopen() async {
        lib?.dispose();
        lib = Library();
        await lib!.open(directory: dir.path);
        return lib!;
      }

      try {
        var current = await reopen();
        expect(current.showSystemFolders, isTrue);
        expect(await current.db.getSetting('showSystemFolders'), isNull);
        final note = Note(id: 'keep', title: 'Keep this note');
        await current.db.put(note.id, 'note', note.json());
        await current.preference('showSystemFolders', 'false');
        expect(current.showSystemFolders, isFalse);
        current = await reopen();
        expect(current.showSystemFolders, isFalse);
        expect(current.notes.single.title, 'Keep this note');
        await current.preference('showSystemFolders', 'true');
        current = await reopen();
        expect(current.showSystemFolders, isTrue);
        expect(current.notes.single.title, 'Keep this note');
        await current.db.setting('showSystemFolders', 'old-unknown');
        current = await reopen();
        expect(current.showSystemFolders, isTrue);
      } finally {
        lib?.dispose();
        messenger.setMockDecodedMessageHandler(Native.channel, null);
        await dir.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
}
