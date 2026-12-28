import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/theme.dart';
import 'package:folio/data/smart_folder_rules.dart';

class _ListFixture extends Library {
  _ListFixture(bool compact, bool grouped, bool dark) {
    language='en';
    theme=dark?'dark':'light';
    compactNoteList=compact;
    defaultGroupBy=grouped?'date':'none';
    autoCorrect=false;
    final now=DateTime.now().millisecondsSinceEpoch;
    notes.addAll([
      Note(id:'pinned',title:'Pinned title',pinned:true,updated:now,
        blocks:[{'id':'p','type':'text','text':'Pinned preview'}]),
      Note(id:'today1',title:'First title',updated:now-1000,
        blocks:[{'id':'t1','type':'text','text':'First preview'}]),
      Note(id:'today2',title:'Second title',updated:now-2000,
        blocks:[{'id':'t2','type':'text','text':'Second preview'}]),
      Note(id:'old',title:'Old title',updated:now-86400000*3,
        blocks:[{'id':'o','type':'text','text':'Old preview'}]),
    ]);
  }
  @override
  void changed(Note note)=>notifyListeners();
  @override
  Future<void> preference(String key,String value) async {}
}

Finder key(String name)=>find.byKey(ValueKey(name));

Future<double> measure(WidgetTester tester, TargetPlatform platform,
    {required bool compact,required bool grouped,required bool dark}) async {
  debugDefaultTargetPlatformOverride=platform;
  final lib=_ListFixture(compact,grouped,dark)..accent=dark?'#00FF00':'#FF0000';
  addTearDown(lib.dispose);
  await tester.pumpWidget(app.Folio(key:ValueKey(platform),lib:lib));
  await tester.pumpAndSettle();
  await tester.tap(key('sidebar-nav-all'));
  await tester.pumpAndSettle();
  final row=key('swipe-today2');
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  final bounds=tester.getRect(row);
  expect(bounds.height,greaterThanOrEqualTo(48));
  for(final value in ['Second title','Second preview']) {
    final text=find.descendant(of:row,matching:find.text(value));
    expect(text,findsOneWidget);
    final rect=tester.getRect(text);
    expect(rect.top,greaterThanOrEqualTo(bounds.top-.1));
    expect(rect.bottom,lessThanOrEqualTo(bounds.bottom+.1));
  }
  final previewFinder=find.descendant(of:row,matching:find.text('Second preview'));
  final previewColor=tester.widget<Text>(previewFinder).style!.color!;
  final rowPaint=tester.widget<AnimatedContainer>(find.descendant(of:row,
      matching:find.byWidgetPredicate((w)=>w is AnimatedContainer &&
          w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color!=null)).first);
  final bg=(rowPaint.decoration as BoxDecoration).color!;
  final colors=Theme.of(tester.element(previewFinder)).colorScheme;
  expect(FolioTheme.contrastRatio(previewColor,bg),greaterThanOrEqualTo(4.5));
  expect(FolioTheme.contrastRatio(previewColor,bg),
      lessThan(FolioTheme.contrastRatio(colors.onSurfaceVariant,bg)));
  final date=MaterialLocalizations.of(tester.element(row)).formatMediumDate(
      DateTime.fromMillisecondsSinceEpoch(lib.notes[2].updated));
  final dateFinder=find.descendant(of:row,matching:find.text(date));
  expect(dateFinder,findsOneWidget);
  expect(tester.getRect(dateFinder).bottom,lessThanOrEqualTo(bounds.bottom+.1));
  if(grouped) {
    expect(key('note-group-surface-today2'),findsOneWidget);
    expect(key('note-group-header-today1'),findsOneWidget);
    expect(key('note-group-header-pinned'),findsOneWidget);
  }
  expect(tester.takeException(),isNull);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  debugDefaultTargetPlatformOverride=null;
  return bounds.height;
}

void main() {
  for(final (scale,dpr) in [(1.0,1.0),(1.5,1.5),(2.0,2.0)]) {
    testWidgets('Android notes use less vertical space than unchanged narrow desktop metrics ($scale, $dpr)', (tester) async {
      tester.view.devicePixelRatio=dpr;
      tester.view.physicalSize=Size(320*dpr,1100*dpr);
      tester.platformDispatcher.textScaleFactorTestValue=scale;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(()=>debugDefaultTargetPlatformOverride=null);
      for(final grouped in [false,true]) {
        final sizes=<double>[];
        for(final compact in [false,true]) {
          final old=await measure(tester,TargetPlatform.windows,compact:compact,grouped:grouped,dark:scale>1);
          final mobile=await measure(tester,TargetPlatform.android,compact:compact,grouped:grouped,dark:scale>1);
          // The narrow-desktop branch keeps the exact pre-change phone
          // paddings. Both are real workspace renders at the same width/scale.
          debugPrint('NOTES_DENSITY scale=$scale compact=$compact grouped=$grouped before=$old after=$mobile reduction=${((old-mobile)/old*100).toStringAsFixed(1)}%');
          expect(mobile,lessThan(old-5));
          sizes.add(mobile);
        }
        expect(sizes[0],sizes[1],reason:'legacy standard/compact prefs must not change row density');
      }
    });
  }
  testWidgets('Compact rows and options across Android folders, smart, tags, search, pinned and trash', (tester) async {
    debugDefaultTargetPlatformOverride=TargetPlatform.android;
    tester.view.devicePixelRatio=2;
    tester.view.physicalSize=const Size(640,1800);
    tester.platformDispatcher.textScaleFactorTestValue=2;
    addTearDown(()=>debugDefaultTargetPlatformOverride=null);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final lib=_ListFixture(false,false,true);
    lib.folders.addAll([
      Folder(id:'work',name:'Work',order:1),
      Folder(id:'smart',name:'Smart',order:2,rule:SmartFolderRule(
        conditions:[SmartCondition(type:SmartConditionType.tag,value:'#test')],
      ).encode()),
    ]);
    final source=lib.notes.first;
    source.folder='work';
    source.tags='#test';
    final trash=Note(id:'trashed',title:'Trashed title',deleted:DateTime.now().millisecondsSinceEpoch,
      blocks:[{'id':'deleted-text','type':'text','text':'Trashed preview'}]);
    lib.notes.add(trash);
    addTearDown(lib.dispose);
    await tester.pumpWidget(app.Folio(lib:lib));
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
      expect(tester.takeException(),isNull,reason:'after tapping $f');
    }
    Future<void> toList(String id) async => tap(key('sidebar-nav-$id'));
    Future<void> back() async => tap(key('back-to-folders'));
    Future<double> checkRow(String id,String title) async {
      final tile=key('swipe-$id');
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      final height=tester.getSize(tile).height;
      expect(height,greaterThanOrEqualTo(48));
      expect(find.descendant(of:tile,matching:find.text(title)),findsOneWidget);
      await tap(key('list-more-menu'));
      expect(key('list-density-standard'),findsNothing);
      expect(key('list-density-compact'),findsNothing);
      expect(key('list-grouping'),findsNothing);
      expect(key('note-grouping-dialog'),findsOneWidget);
      Navigator.of(tester.element(key('note-grouping-dialog'))).pop();
      await tester.pumpAndSettle();
      return height;
    }
    await toList('all');
    final base=await checkRow(source.id,source.title);
    for(final view in ['pinned','work','smart']) {
      await back();
      await toList(view);
      expect(await checkRow(source.id,source.title),closeTo(base,5));
    }
    await back();
    await tap(key('sidebar-tag-#test'));
    expect(await checkRow(source.id,source.title),closeTo(base,5));
    await back();
    await tap(key('focus-launch-search'));
    await tester.enterText(key('focus-search'),'Pinned');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(key('swipe-pinned'),findsOneWidget);
    expect(await checkRow(source.id,source.title),closeTo(base,5));
    await back();
    await toList('deleted');
    final trashHeight=await checkRow(trash.id,trash.title);
    expect(trashHeight,closeTo(base,5));
    await tap(key('trash-delete-all'));
    expect(find.text('Delete all notes forever?'),findsOneWidget);
    await tap(find.text('Cancel'));
    expect(trash.deleted,isNotNull);
    await tap(key('swipe-trashed'));
    await tap(find.byTooltip('Delete permanently'));
    expect(find.text('Delete forever?'),findsOneWidget);
    await tap(find.text('Cancel'));
    expect(trash.purged,false);
    expect(trash.deleted,isNotNull);
    await tap(key('trash-note-restore'));
    expect(trash.deleted,isNull);
    expect(trash.purged,false);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride=null;
  });

}
