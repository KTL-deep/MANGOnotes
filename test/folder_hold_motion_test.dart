import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/data/smart_folder_rules.dart';
import 'package:folio/editor.dart';

class _Folders extends Library {
  _Folders() {
    language = 'en';
    defaultGroupBy = 'none';
    autoCorrect = false;
    folders.addAll([
      Folder(id: 'parent', name: 'Parent', order: 1),
      Folder(id: 'child', name: 'Child', parent: 'parent', order: 1),
      Folder(id: 'target', name: 'Target', order: 2),
      Folder(
        id: 'smart',
        name: 'Smart',
        order: 3,
        rule: SmartFolderRule(
          match: SmartMatchMode.all,
          conditions: [
            SmartCondition(type: SmartConditionType.tag, value: '#test'),
          ],
        ).encode(),
      ),
    ]);
    notes.addAll([
      Note(id: 'parent-note', title: 'Keep parent note', folder: 'parent'),
      Note(id: 'child-note', title: 'Keep child note', folder: 'child'),
    ]);
  }
  @override
  Future<void> folderSave(Folder f) async => notifyListeners();
  @override
  void changed(Note note) => notifyListeners();
  @override
  Future<void> preference(String key, String value) async {}
}

Finder key(String key) => find.byKey(ValueKey(key));
Finder row(String id) => key('sidebar-nav-$id');
Finder slot(String id, int index) => key('folder-slot-$id-$index');

Future<_Folders> open(
  WidgetTester tester, {
  double scale = 1,
  double dpr = 1,
}) async {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = Size(320 * dpr, 960 * dpr);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final lib = _Folders();
  addTearDown(lib.dispose);
  await tester.pumpWidget(app.Folio(lib: lib));
  await tester.pumpAndSettle();
  return lib;
}

void main() {
  const android = TargetPlatformVariant({TargetPlatform.android});
  for (final (scale, dpr) in [(1.0, 1.0), (1.5, 1.5), (2.0, 2.0)]) {
    testWidgets(
      'Folder hold and drift keep exact row bounds, open menu ($scale, $dpr)',
      (tester) async {
        final lib = await open(tester, scale: scale, dpr: dpr);
        await tester.ensureVisible(row('parent'));
        await tester.pumpAndSettle();
        final rects = {
          for (final id in ['parent', 'child', 'target', 'smart'])
            id: tester.getRect(row(id)),
        };
        final slotSize = tester.getSize(slot('root', 1));
        expect(slotSize.height, 10); // overlay, already present before drag
        // An early cancel is neither a tap nor a menu.
        var g = await tester.startGesture(tester.getCenter(row('parent')));
        await tester.pump(const Duration(milliseconds: 100));
        await g.cancel();
        await tester.pumpAndSettle();
        expect(key('folder-sheet-delete'), findsNothing);
        // Open immediately at threshold, with the original pointer still down.
        g = await tester.startGesture(tester.getCenter(row('parent')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(key('folder-sheet-delete'), findsNothing);
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pump(const Duration(milliseconds: 330));
        expect(key('folder-sheet-delete'), findsOneWidget);
        expect(key('folder-sheet-rename'), findsOneWidget);
        expect(key('folder-reorder-indicator'), findsNothing);
        // Minor drift or release does not convert an opened menu into a drag.
        await g.moveBy(const Offset(4, 3));
        await g.up();
        await tester.pumpAndSettle();
        expect(key('folder-sheet-delete'), findsOneWidget);
        expect(lib.folders.firstWhere((f) => f.id == 'parent').parent, isNull);
        Navigator.of(tester.element(key('folder-sheet-delete'))).pop();
        await tester.pumpAndSettle();
        for (final id in rects.keys) {
          expect(tester.getRect(row(id)), rects[id]);
        }
        expect(tester.getSize(slot('root', 1)), slotSize);
        expect(tester.takeException(), isNull);
      },
      variant: android,
    );
  }
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'Android explicit drag handle, stable bounds, cancel, nesting and reorder at scale $scale',
      (tester) async {
        final lib = await open(tester, scale: scale);
        final child = lib.folders.firstWhere((f) => f.id == 'child');
        Finder handle(String id) => key('folder-drag-handle-$id');
        await tester.ensureVisible(row('child'));
        await tester.pumpAndSettle();
        final initial = {
          for (final id in ['parent', 'child', 'target', 'smart'])
            id: tester.getRect(row(id)),
        };
        final gap = tester.getRect(slot('root', 1));
        expect(gap.height, 10);
        expect(tester.getSize(handle('child')).width, 48);
        expect(tester.getSize(handle('child')).height, 48);
        // Touching the handle and dragging initiates motion; no separate hold on body.
        var g = await tester.startGesture(tester.getCenter(handle('child')));
        await g.moveBy(const Offset(-35, 0));
        await tester.pumpAndSettle();
        for (final id in initial.keys) {
          expect(
            tester.getRect(row(id)),
            initial[id],
            reason: 'drag must not resize/move $id',
          );
        }
        expect(tester.getRect(slot('root', 1)), gap);
        // Hover the target center: nesting border must not add padding.
        await g.moveTo(tester.getCenter(row('target')));
        await tester.pumpAndSettle();
        for (final id in initial.keys) {
          expect(
            tester.getRect(row(id)),
            initial[id],
            reason: 'hover must not resize/move $id',
          );
        }
        await g.cancel();
        await tester.pumpAndSettle();
        expect(child.parent, 'parent');
        expect(tester.getRect(slot('root', 1)), gap);
        expect(key('folder-sheet-delete'), findsNothing);

        g = await tester.startGesture(tester.getCenter(handle('child')));
        await g.moveBy(const Offset(-35, 0));
        await tester.pumpAndSettle();
        await g.moveTo(tester.getCenter(row('target')));
        await tester.pumpAndSettle();
        await g.up();
        await tester.pumpAndSettle();
        expect(child.parent, 'target');
        expect(key('folder-sheet-delete'), findsNothing);

        // Reorder ordinary root siblings through a real overlay insertion target.
        final target = lib.folders.firstWhere((f) => f.id == 'target');
        g = await tester.startGesture(tester.getCenter(handle('target')));
        await g.moveBy(const Offset(-35, 0));
        await tester.pumpAndSettle();
        final root0 = tester.getRect(slot('root', 0));
        await g.moveTo(root0.center);
        await tester.pumpAndSettle();
        expect(key('folder-reorder-indicator'), findsOneWidget);
        expect(tester.getRect(slot('root', 0)), root0);
        await g.up();
        await tester.pumpAndSettle();
        expect(
          lib.childFolders(null).where((f) => f.id != 'notes').first,
          target,
        );
        expect(child.parent, 'target');
        expect(key('folder-reorder-indicator'), findsNothing);
        // A folder cannot be nested inside its own descendant.
        g = await tester.startGesture(tester.getCenter(handle('target')));
        await g.moveBy(const Offset(-35, 0));
        await tester.pumpAndSettle();
        await g.moveTo(tester.getCenter(row('child')));
        await tester.pumpAndSettle();
        await g.up();
        await tester.pumpAndSettle();
        expect(target.parent, isNull);
        expect(child.parent, 'target');
        // Final sibling overlay still represents the append position.
        await tester.ensureVisible(row('smart'));
        await tester.pumpAndSettle();
        g = await tester.startGesture(tester.getCenter(handle('target')));
        await g.moveBy(const Offset(-35, 0));
        await tester.pumpAndSettle();
        await g.moveTo(tester.getCenter(slot('root', 3)));
        await tester.pumpAndSettle();
        expect(key('folder-reorder-indicator'), findsOneWidget);
        await g.up();
        await tester.pumpAndSettle();
        expect(
          lib.childFolders(null).where((f) => f.id != 'notes').last,
          target,
        );
        expect(child.parent, 'target');
        expect(tester.takeException(), isNull);
      },
      variant: android,
    );
  }

  testWidgets(
    'Android normal tap, nested and smart menus, deletion confirmation keeps notes',
    (tester) async {
      final lib = await open(tester);
      await tester.ensureVisible(row('smart'));
      await tester.pumpAndSettle();
      await tester.longPress(row('smart'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Smart Folder…'), findsOneWidget);
      expect(find.text('Add subfolder'), findsNothing);
      Navigator.of(tester.element(key('folder-sheet-delete'))).pop();
      await tester.pumpAndSettle();
      await tester.ensureVisible(row('child'));
      await tester.pumpAndSettle();
      await tester.longPress(row('child'));
      await tester.pumpAndSettle();
      expect(find.text('Move to top level'), findsOneWidget);
      Navigator.of(tester.element(key('folder-sheet-delete'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(row('parent'));
      await tester.pumpAndSettle();
      expect(key('swipe-parent-note'), findsOneWidget);
      expect(find.byType(NoteEditor), findsNothing);
      await tester.tap(key('back-to-folders'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(row('parent'));
      await tester.pumpAndSettle();
      await tester.longPress(row('parent'));
      await tester.pumpAndSettle();
      await tester.tap(key('folder-sheet-delete'));
      await tester.pumpAndSettle();
      expect(find.text('Remove folder?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(lib.folders.firstWhere((f) => f.id == 'parent').removed, false);
      await tester.longPress(row('parent'));
      await tester.pumpAndSettle();
      await tester.tap(key('folder-sheet-delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(lib.folders.firstWhere((f) => f.id == 'parent').removed, true);
      expect(lib.folders.firstWhere((f) => f.id == 'child').removed, true);
      expect(
        lib.notes.every((n) => n.folder == 'notes' && n.deleted == null),
        true,
      );
      expect(tester.takeException(), isNull);
    },
    variant: android,
  );
}
