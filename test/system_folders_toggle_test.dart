import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;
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

class _DelayedLibrary extends _Library {
  final pending = <Completer<void>>[];
  final completed = <String>[];

  @override
  Future<void> preference(String key, String value) async {
    if (key != 'showSystemFolders') return;
    writes.add(value);
    final gate = Completer<void>();
    pending.add(gate);
    await gate.future;
    completed.add(value);
    showSystemFolders = value != 'false';
    notifyListeners();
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
  for (final phone in [false, true]) {
    testWidgets(
      'System folder divider has no popup ${phone ? "touch" : "hover"}',
      (tester) async {
        debugDefaultTargetPlatformOverride = phone
            ? TargetPlatform.android
            : TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(phone ? 390 : 1280, 900);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final lib = _Library();
        addTearDown(lib.dispose);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        final toggle = _k('system-folders-toggle');
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        expect(
          find.ancestor(of: toggle, matching: find.byType(Tooltip)),
          findsNothing,
        );
        final label = find.ancestor(
          of: toggle,
          matching: find.byWidgetPredicate(
            (w) =>
                w is Semantics &&
                w.properties.label == 'System folders' &&
                w.properties.button == true,
          ),
        );
        expect(label, findsOneWidget);
        if (phone) {
          final touch = await tester.startGesture(tester.getCenter(toggle));
          await tester.pump(const Duration(seconds: 2));
          expect(find.text('Hide system folders'), findsNothing);
          expect(find.text('Show system folders'), findsNothing);
          await touch.cancel();
        } else {
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: tester.getCenter(toggle));
          await tester.pump(const Duration(seconds: 2));
          expect(find.text('Hide system folders'), findsNothing);
          expect(find.text('Show system folders'), findsNothing);
          await mouse.removePointer();
        }
        await tester.pumpAndSettle();
        await _tap(tester, toggle);
        expect(lib.showSystemFolders, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }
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

  for (final (width, scale, phone) in [
    (320.0, 2.0, true),
    (1280.0, 1.5, false),
  ]) {
    testWidgets(
      'Real Home divider reverses smoothly, blocks hidden rows, and scales only pill $width/$scale',
      (tester) async {
        debugDefaultTargetPlatformOverride = phone
            ? TargetPlatform.android
            : TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 1000);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final lib = _Library();
        addTearDown(lib.dispose);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        final toggle = _k('system-folders-toggle');
        final pill = _k('system-folders-handle');
        final reveal = _k('system-folders-reveal');
        final pinned = _k('sidebar-nav-${SystemFolders.pinned}');
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        final hitSize = tester.getSize(toggle);
        final restingPill = tester.getRect(pill);
        final start = tester.getSize(reveal).height;
        expect(start, greaterThan(0));
        expect(restingPill.size, const Size(30, 4));
        final gesture = await tester.startGesture(
          tester.getRect(toggle).centerLeft + const Offset(24, 0),
          kind: phone ? PointerDeviceKind.touch : PointerDeviceKind.mouse,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.getRect(pill).width, lessThan(restingPill.width));
        expect(tester.getRect(pill).center, restingPill.center);
        expect(tester.getSize(toggle), hitSize);
        expect(tester.getSize(reveal).height, start);
        await gesture.cancel();
        await tester.pumpAndSettle();
        expect(tester.getRect(pill).size, restingPill.size);
        expect(lib.writes, isEmpty);

        await tester.tap(toggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final mid = tester.getSize(reveal).height;
        expect(mid, greaterThan(0));
        expect(mid, lessThan(start));
        expect(pinned, findsOneWidget);
        expect(
          find.ancestor(
            of: pinned,
            matching: find.byWidgetPredicate(
              (w) => w is ExcludeFocus && w.excluding,
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: pinned,
            matching: find.byWidgetPredicate(
              (w) => w is ExcludeSemantics && w.excluding,
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: pinned,
            matching: find.byWidgetPredicate(
              (w) => w is IgnorePointer && w.ignoring,
            ),
          ),
          findsOneWidget,
        );
        expect(pinned.hitTestable(), findsNothing);
        expect(
          tester
              .widget<Opacity>(
                find
                    .descendant(of: reveal, matching: find.byType(Opacity))
                    .first,
              )
              .opacity,
          inExclusiveRange(0, 1),
        );
        await tester.tap(toggle);
        await tester.pump();
        expect(tester.getSize(reveal).height, closeTo(mid, 1));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.getSize(reveal).height, greaterThan(mid));
        expect(pinned.hitTestable(), findsNothing);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(reveal, findsNothing);
        expect(pinned, findsNothing);
        expect(lib.writes, ['false', 'true', 'false']);
        await tester.tap(toggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.getSize(reveal).height, inExclusiveRange(0, start));
        await tester.pumpAndSettle();
        expect(tester.getSize(reveal).height, closeTo(start, .01));
        expect(tester.getSize(toggle), hitSize);
        expect(tester.getRect(pill).size, restingPill.size);
        expect(lib.writes, ['false', 'true', 'false', 'true']);
        expect(
          find.ancestor(
            of: pinned,
            matching: find.byWidgetPredicate(
              (w) => w is ExcludeFocus && w.excluding,
            ),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'Reduced motion immediately hides and re-opens rows without animation',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 900);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final lib = _Library();
      addTearDown(lib.dispose);
      await tester.pumpWidget(app.Folio(lib: lib));
      await tester.pumpAndSettle();
      final toggle = _k('system-folders-toggle');
      final reveal = _k('system-folders-reveal');
      final pinned = _k('sidebar-nav-${SystemFolders.pinned}');
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      final expandedHeight = tester.getSize(reveal).height;
      await tester.tap(toggle);
      await tester.pump();
      expect(pinned, findsNothing);
      expect(reveal, findsNothing);
      await tester.tap(toggle);
      await tester.pump();
      expect(pinned, findsOneWidget);
      expect(tester.getSize(reveal).height, expandedHeight);
      expect(
        tester
            .widget<AnimatedScale>(_k('system-folders-handle-scale'))
            .duration,
        Duration.zero,
      );
      expect(lib.writes, ['false', 'true']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Rapid taps reverse optimistically during delayed persistence and failures roll back',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final lib = _DelayedLibrary();
      addTearDown(lib.dispose);
      await tester.pumpWidget(app.Folio(lib: lib));
      await tester.pumpAndSettle();
      final toggle = _k('system-folders-toggle');
      final reveal = _k('system-folders-reveal');
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      final full = tester.getSize(reveal).height;
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(lib.writes, ['false']);
      expect(lib.showSystemFolders, true);
      final mid = tester.getSize(reveal).height;
      expect(mid, lessThan(full));
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(lib.writes, ['false']);
      expect(tester.getSize(reveal).height, greaterThan(mid));
      lib.pending[0].complete();
      await tester.pumpAndSettle();
      expect(lib.writes, ['false', 'true']);
      expect(lib.completed, ['false']);
      expect(tester.getSize(reveal).height, full);
      lib.pending[1].complete();
      await tester.pumpAndSettle();
      expect(lib.completed, ['false', 'true']);
      expect(lib.showSystemFolders, true);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(reveal, findsNothing);
      lib.pending[2].completeError(StateError('Synthetic write failure'));
      await tester.pumpAndSettle();
      expect(lib.showSystemFolders, true);
      expect(tester.getSize(reveal).height, full);
      expect(lib.writes, ['false', 'true', 'false']);
      expect(find.textContaining('Synthetic write failure'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    },
  );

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
