import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/data/note_grouping.dart';

final fixtureFolders=[
  Folder(id:'aa',name:'Альфа',order:1),
  Folder(id:'zz',name:'Якорь',order:2),
  Folder(id:'nested',name:'Альфа',parent:'zz',order:1),
];

List<Note> fixtureNotes() {
  final date=DateTime(2026,12,23);
  int day(int n)=>DateTime(date.year,date.month,date.day+n,12).millisecondsSinceEpoch;
  return [
    Note(id:'p',title:'Закреплённая',pinned:true,created:day(4),updated:day(4),folder:'notes'),
    Note(id:'a',title:'Арбуз',tags:'#второй #альфа',folder:'nested',created:day(1),updated:day(3)),
    Note(id:'b',title:'Бета',tags:'#второй',folder:'aa',created:day(3),updated:day(1)),
    Note(id:'c',title:'Буква',tags:'#альфа',folder:'nested',created:day(2),updated:day(2)),
    Note(id:'d',title:'Яблоко',folder:'notes',created:day(0),updated:day(0)),
  ];
}

class _GroupingLibrary extends Library {
  _GroupingLibrary() {
    language='ru';
    autoCorrect=false;
    defaultGroupBy='none';
    this.folders.add(Folder(id:'work',name:'Работа'));
    notes.addAll(fixtureNotes().map((n)=>n..folder='work'));
  }
  @override
  Future<void> folderSave(Folder f) async => notifyListeners();
  @override
  void changed(Note note)=>notifyListeners();
  @override
  Future<void> preference(String key,String value) async {}
}

Finder key(String name)=>find.byKey(ValueKey(name));

void main() {
  test('all five criteria and both directions, pinned and missing keys', () {
    final cases=<NoteGroupingCriterion,(List<String>,List<String>)>{
      NoteGroupingCriterion.created:(['p','d','a','c','b'],['p','b','c','a','d']),
      NoteGroupingCriterion.updated:(['p','d','b','c','a'],['p','a','c','b','d']),
      NoteGroupingCriterion.title:(['p','a','b','c','d'],['p','d','c','b','a']),
      NoteGroupingCriterion.tag:(['p','a','c','b','d'],['p','b','c','a','d']),
      NoteGroupingCriterion.folder:(['p','b','a','c','d'],['p','c','a','b','d']),
    };
    for(final e in cases.entries) {
      for(final asc in [true,false]) {
        final sorted=orderGroupedNotes(fixtureNotes(),fixtureFolders,(criterion:e.key,ascending:asc));
        expect(sorted.map((n)=>n.id),asc?e.value.$1:e.value.$2,reason:'${e.key} $asc');
        expect(sorted.map((n)=>n.id).toSet().length,5);
      }
    }
    expect(primaryNoteTag(fixtureNotes()[1]),'#альфа');
    expect(folderGroupingLabel(fixtureFolders.last,fixtureFolders),'Якорь / Альфа');
    expect(noteGroupingFolder(fixtureNotes().last,fixtureFolders),isNull);
    final locked=Note(id:'locked',title:'SECRET',tags:'#secret',locked:true);
    expect(primaryNoteTag(locked),'');
    expect(noteInitial(locked),'');
    expect(visibleNoteTitle(locked),'');
  });

  test('legacy grouping maps correctly, without changing old rendering', () {
    final lib=Library();
    addTearDown(lib.dispose);
    lib.defaultGroupBy='none';
    lib.viewSorts['all']=(by:'title',asc:false);
    expect(lib.effectiveGroup('all'),'none');
    expect(lib.groupingForDialog('all'),(criterion:NoteGroupingCriterion.title,ascending:false));
    lib.viewGroups['all']='date';
    lib.viewSorts['all']=(by:'created',asc:true);
    expect(lib.groupingForDialog('all'),(criterion:NoteGroupingCriterion.created,ascending:true));
    lib.viewGroups['all']='tags';
    expect(lib.groupingForDialog('all'),(criterion:NoteGroupingCriterion.tag,ascending:true));
  });

  for(final phone in [false,true]) {
    testWidgets('One real grouping dialog applies all five choices in either direction ($phone)', (tester) async {
      debugDefaultTargetPlatformOverride=phone?TargetPlatform.android:TargetPlatform.windows;
      tester.view.devicePixelRatio=phone?2:1;
      tester.view.physicalSize=phone?const Size(640,1700):const Size(1440,1000);
      tester.platformDispatcher.textScaleFactorTestValue=phone?2:1;
      addTearDown(()=>debugDefaultTargetPlatformOverride=null);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final lib=_GroupingLibrary();
      addTearDown(lib.dispose);
      await tester.pumpWidget(app.Folio(lib:lib));
      await tester.pumpAndSettle();
      await tester.tap(key('sidebar-nav-work'));
      await tester.pumpAndSettle();
      Future<void> click(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }
      for(final criterion in NoteGroupingCriterion.values) {
        for(final asc in [true,false]) {
          final trigger = key('list-more-menu');
          final button = tester.widget<IconButton>(trigger);
          expect((button.icon as Icon).icon, Icons.sort_rounded);
          // Reentrant activation in the same frame cannot stack dialogs.
          button.onPressed!();
          button.onPressed!();
          await tester.pumpAndSettle();
          expect(key('list-grouping'), findsNothing);
          expect(key('menu-group-date'), findsNothing);
          expect(key('menu-group-tags'), findsNothing);
          expect(key('note-grouping-dialog'), findsOneWidget);
          for(final choice in NoteGroupingCriterion.values) {
            expect(key('group-criterion-${choice.name}'),findsOneWidget);
          }
          await click(key('group-criterion-${criterion.name}'));
          await click(key(asc?'group-order-asc':'group-order-desc'));
          await click(key('apply-note-grouping'));
          expect(lib.effectiveGroup('work'),criterion.name);
          expect(lib.effectiveSort('work').asc,asc);
          expect(lib.groupingForDialog('work'),(criterion:criterion,ascending:asc));
          final visible=lib.listVisible('work','');
          expect(visible.first.id,'p');
          // Check actual order of rendered cards (lazy rows may be offscreen).
          final rendered=<String>[];
          for(final n in visible) {
            final tile=key('swipe-${n.id}');
            if(tile.evaluate().isNotEmpty) rendered.add(n.id);
          }
          final positions=rendered.map((id)=>tester.getTopLeft(key('swipe-$id')).dy).toList();
          for(var j=1;j<positions.length;j++) expect(positions[j],greaterThan(positions[j-1]));
          expect(tester.takeException(),isNull);
        }
      }
      final beforeCancel = lib.groupingForDialog('work');
      await click(key('list-more-menu'));
      expect(key('note-grouping-dialog'), findsOneWidget);
      await click(key('group-criterion-created'));
      Navigator.of(tester.element(key('note-grouping-dialog'))).pop();
      await tester.pumpAndSettle();
      expect(key('note-grouping-dialog'), findsNothing);
      expect(lib.groupingForDialog('work'), beforeCancel);
      expect(lib.effectiveGroup('all'),'none',reason:'folder choices do not affect other views');
      final saved=Folder.from(lib.folders.first.json());
      expect(saved.groupBy,'folder');
      expect(saved.sortAsc,false);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride=null;
    });
  }
}
