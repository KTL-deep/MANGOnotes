import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/editor/selection_menu.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'editor_cross_block_selection_test.dart' show paragraph,fieldFor;
import 'editor_list_selection_test.dart' show renderOf;

Finder key(String name)=>find.byKey(ValueKey(name));

void main() {
  testWidgets('Android allowlist drops Petal, Process Text, Share and alternate custom paste', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:TargetPlatform.android),
      home:Builder(builder:(ctx){context=ctx;return const SizedBox();})));
    final items=[
      for(final type in ContextMenuButtonType.values) ContextMenuButtonItem(type:type,onPressed:(){}),
      for(final label in ['Petal Search','Petal Translate','Paste list'])
        ContextMenuButtonItem(label:label,onPressed:(){}),
    ];
    expect(documentSelectionItems(context,items).map((i)=>i.type),[
      ContextMenuButtonType.cut,ContextMenuButtonType.copy,ContextMenuButtonType.paste,
      ContextMenuButtonType.selectAll,ContextMenuButtonType.delete,
    ]);
  });

  for(final reduced in [false,true]) {
    testWidgets('Android selection toolbar hides for upward formatting menu and range survives ($reduced)', (tester) async {
      tester.view.devicePixelRatio=2;
      tester.view.physicalSize=const Size(640,1800);
      tester.platformDispatcher.textScaleFactorTestValue=2;
      tester.platformDispatcher.accessibilityFeaturesTestValue=FakeAccessibilityFeatures(disableAnimations:reduced);
      tester.view.viewInsets=const FakeViewPadding(bottom:600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      addTearDown(tester.view.resetViewInsets);
      final lib=Library()..autoCorrect=false;
      addTearDown(lib.dispose);
      final b=paragraph('p','Selected word')..['list']='bullet';
      final note=Note(id:'selection-menu',title:'Title',blocks:[b]);
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:TargetPlatform.android),
        home:Scaffold(resizeToAvoidBottomInset:true,body:NoteEditor(note:note,lib:lib,changed:(){}))));
      final editor=tester.state<NoteEditorState>(find.byType(NoteEditor));
      final field=fieldFor(editor,b);
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      final render=renderOf(tester,field);
      final box=render.getBoxesForSelection(const TextSelection(baseOffset:0,extentOffset:8)).first;
      await tester.longPressAt(render.localToGlobal(box.toRect().center));
      await tester.pumpAndSettle();
      final toolbar=tester.widget<AdaptiveTextSelectionToolbar>(find.byType(AdaptiveTextSelectionToolbar));
      expect(toolbar.buttonItems!.any((i)=>i.label=='Select list'),false);
      expect(toolbar.buttonItems!.any((i)=>i.label=='Select through…'),false);
      expect(toolbar.buttonItems!.any((i)=>i.label=='Select items…'),true);
      final c=editor.controller(b);
      final original=c.selection;
      expect(original.isCollapsed,false);
      await tester.ensureVisible(key('focus-highlight'));
      await tester.pumpAndSettle();
      await tester.tap(key('focus-highlight'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds:30));
      expect(find.byType(AdaptiveTextSelectionToolbar),findsNothing);
      final animation=key('format-menu-slide-up');
      if(!reduced) {
        expect(animation,findsOneWidget);
        expect(tester.widget<SlideTransition>(animation).position.value.dy,greaterThan(0));
      }else{
        expect(animation,findsNothing);
      }
      await tester.pumpAndSettle();
      expect(c.selection,original);
      if(!reduced)expect(tester.widget<SlideTransition>(animation).position.value.dy,0);
      final menu=key('bottom-up-format-menu');
      expect(tester.getRect(menu).bottom,lessThanOrEqualTo(tester.getRect(key('focus-highlight')).top));
      await tester.ensureVisible(key('btn-hl:red'));
      await tester.tap(key('btn-hl:red'));
      await tester.pumpAndSettle();
      expect(c.selection,original);
      expect(c.marks,contains(equals({'a':original.start,'b':original.end,'s':'hl:red'})));
      expect(c.text,'Selected word');
      expect(editor.focus('p').hasFocus,true);
      expect(tester.takeException(),isNull);
    });
  }
}
