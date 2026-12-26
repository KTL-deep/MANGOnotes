import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/library.dart';
import 'package:folio/models.dart';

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
  final lib=_ListFixture(compact,grouped,dark);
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
      for(final compact in [false,true]) {
        for(final grouped in [false,true]) {
          final old=await measure(tester,TargetPlatform.windows,compact:compact,grouped:grouped,dark:scale>1);
          final mobile=await measure(tester,TargetPlatform.android,compact:compact,grouped:grouped,dark:scale>1);
          // The narrow-desktop branch keeps the exact pre-change phone
          // paddings. Both are real workspace renders at the same width/scale.
          debugPrint('NOTES_DENSITY scale=$scale compact=$compact grouped=$grouped before=$old after=$mobile reduction=${((old-mobile)/old*100).toStringAsFixed(1)}%');
          expect(mobile,lessThan(old-5));
          if(scale==1 && !compact) expect(mobile/old,lessThan(.84));
        }
      }
    });
  }
}
