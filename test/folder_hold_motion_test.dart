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
      Folder(id:'parent', name:'Parent', order:1),
      Folder(id:'child', name:'Child', parent:'parent', order:1),
      Folder(id:'target', name:'Target', order:2),
      Folder(id:'smart', name:'Smart', order:3, rule:SmartFolderRule(
        match:SmartMatchMode.all,
        conditions:[SmartCondition(type:SmartConditionType.tag,value:'#test')],
      ).encode()),
    ]);
    notes.addAll([
      Note(id:'parent-note',title:'Keep parent note',folder:'parent'),
      Note(id:'child-note',title:'Keep child note',folder:'child'),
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

Future<_Folders> open(WidgetTester tester, {double scale=1, double dpr=1}) async {
  tester.view.devicePixelRatio=dpr;
  tester.view.physicalSize=Size(320*dpr, 960*dpr);
  tester.platformDispatcher.textScaleFactorTestValue=scale;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final lib=_Folders();
  addTearDown(lib.dispose);
  await tester.pumpWidget(app.Folio(lib:lib));
  await tester.pumpAndSettle();
  return lib;
}

void main() {
  const android = TargetPlatformVariant({TargetPlatform.android});
  for (final (scale,dpr) in [(1.0,1.0),(1.5,1.5),(2.0,2.0)]) {
    testWidgets('Folder hold and drift keep exact row bounds, open menu ($scale, $dpr)', (tester) async {
      final lib=await open(tester,scale:scale,dpr:dpr);
      await tester.ensureVisible(row('parent'));
      await tester.pumpAndSettle();
      final rects={for(final id in ['parent','child','target','smart'])
        id:tester.getRect(row(id))};
      expect(tester.getSize(slot('root',1)).height,0);
      final g=await tester.startGesture(tester.getCenter(row('parent')));
      await tester.pump(const Duration(milliseconds:330));
      await tester.pump(const Duration(milliseconds:260));
      for(final id in rects.keys) {
        expect(tester.getRect(row(id)),rects[id],reason:'hold must not move $id');
      }
      expect(tester.getSize(slot('root',1)).height,0);
      expect(key('folder-sheet-delete'),findsNothing);
      await g.moveBy(const Offset(4,3));
      await tester.pump(const Duration(milliseconds:200));
      expect(tester.getRect(row('target')),rects['target']);
      await g.up();
      await tester.pumpAndSettle();
      expect(key('folder-sheet-delete'),findsOneWidget);
      expect(key('folder-sheet-rename'),findsOneWidget);
      expect(lib.folders.firstWhere((f)=>f.id=='parent').parent,isNull);
      Navigator.of(tester.element(key('folder-sheet-delete'))).pop();
      await tester.pumpAndSettle();
      for(final id in rects.keys) {
        expect(tester.getRect(row(id)),rects[id]);
      }
      expect(tester.takeException(),isNull);
    }, variant:android);
  }
  testWidgets('Android drag only starts after motion; cancel does not move; nesting/reorder still works', (tester) async {
    final lib=await open(tester);
    final child=lib.folders.firstWhere((f)=>f.id=='child');
    await tester.ensureVisible(row('child'));
    await tester.pumpAndSettle();
    var g=await tester.startGesture(tester.getCenter(row('child')));
    await tester.pump(const Duration(milliseconds:330));
    expect(tester.getSize(slot('root',1)).height,0);
    await g.moveBy(const Offset(35,0));
    await tester.pumpAndSettle();
    expect(tester.getSize(slot('root',1)).height,18);
    await g.cancel();
    await tester.pumpAndSettle();
    expect(child.parent,'parent');
    expect(tester.getSize(slot('root',1)).height,0);
    expect(key('folder-sheet-delete'),findsNothing);

    g=await tester.startGesture(tester.getCenter(row('child')));
    await tester.pump(const Duration(milliseconds:330));
    await g.moveBy(const Offset(35,0));
    await tester.pumpAndSettle();
    await g.moveTo(tester.getCenter(row('target')));
    await tester.pumpAndSettle();
    await g.up();
    await tester.pumpAndSettle();
    expect(child.parent,'target');
    expect(key('folder-sheet-delete'),findsNothing);
    expect(tester.getSize(slot('root',1)).height,0);

    // Reorder ordinary root siblings through a real insertion target.
    final target=lib.folders.firstWhere((f)=>f.id=='target');
    g=await tester.startGesture(tester.getCenter(row('target')));
    await tester.pump(const Duration(milliseconds:330));
    await g.moveBy(const Offset(35,0));
    await tester.pumpAndSettle();
    await g.moveTo(tester.getCenter(slot('root',0)));
    await tester.pumpAndSettle();
    await g.up();
    await tester.pumpAndSettle();
    expect(lib.childFolders(null).where((f)=>f.id!='notes').first,target);
    expect(child.parent,'target');
    expect(tester.takeException(),isNull);
  },variant:android);

  testWidgets('Android normal tap, nested and smart menus, deletion confirmation keeps notes', (tester) async {
    final lib=await open(tester);
    await tester.ensureVisible(row('smart'));
    await tester.pumpAndSettle();
    await tester.longPress(row('smart'));
    await tester.pumpAndSettle();
    expect(find.text('Edit Smart Folder…'),findsOneWidget);
    expect(find.text('Add subfolder'),findsNothing);
    Navigator.of(tester.element(key('folder-sheet-delete'))).pop();
    await tester.pumpAndSettle();
    await tester.ensureVisible(row('child'));
    await tester.pumpAndSettle();
    await tester.longPress(row('child'));
    await tester.pumpAndSettle();
    expect(find.text('Move to top level'),findsOneWidget);
    Navigator.of(tester.element(key('folder-sheet-delete'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(row('parent'));
    await tester.pumpAndSettle();
    expect(key('swipe-parent-note'),findsOneWidget);
    expect(find.byType(NoteEditor),findsNothing);
    await tester.tap(key('back-to-folders'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(row('parent'));
    await tester.pumpAndSettle();
    await tester.longPress(row('parent'));
    await tester.pumpAndSettle();
    await tester.tap(key('folder-sheet-delete'));
    await tester.pumpAndSettle();
    expect(find.text('Remove folder?'),findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(lib.folders.firstWhere((f)=>f.id=='parent').removed,false);
    await tester.longPress(row('parent'));
    await tester.pumpAndSettle();
    await tester.tap(key('folder-sheet-delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(lib.folders.firstWhere((f)=>f.id=='parent').removed,true);
    expect(lib.folders.firstWhere((f)=>f.id=='child').removed,true);
    expect(lib.notes.every((n)=>n.folder=='notes' && n.deleted==null),true);
    expect(tester.takeException(),isNull);
  },variant:android);
}
