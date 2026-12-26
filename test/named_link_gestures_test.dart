import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/editor/link_utils.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'editor_cross_block_selection_test.dart' show paragraph,fieldFor;
import 'editor_list_selection_test.dart' show renderOf;

Finder key(String name)=>find.byKey(ValueKey(name));

void main() {
  for(final platform in [TargetPlatform.windows,TargetPlatform.android]) {
    testWidgets('First click moves caret, repeat/modified click opens, hold or right click edits ($platform)', (tester) async {
      final phone=platform==TargetPlatform.android;
      final lib=Library()..autoCorrect=false;
      addTearDown(lib.dispose);
      final target=Note(id:'target',title:'Internal');
      lib.notes.add(target);
      final b=paragraph('named','Before Internal and Website https://example.test')
        ..['marks']=[
          {'a':7,'b':15,'s':LinkUtils.encodeNoteLink('target',autoTitle:true)},
          {'a':7,'b':15,'s':'bold'},
          {'a':20,'b':27,'s':'url:https://example.test/actual'},
          {'a':20,'b':27,'s':'italic'},
        ];
      final note=Note(id:'host',title:'Source',blocks:[b,paragraph('other','Unchanged')]);
      final opened=<String>[];
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:platform),
        home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){},
          onNavigateToNote:(id,{sectionBlockId})=>opened.add(id)))));
      final editor=tester.state<NoteEditorState>(find.byType(NoteEditor));
      final field=fieldFor(editor,b);
      Offset point(int from,int to) {
        final render=renderOf(tester,field);
        final rect=render.getBoxesForSelection(TextSelection(baseOffset:from,extentOffset:to)).first.toRect();
        return render.localToGlobal(rect.center);
      }
      Future<void> click(Offset p) async {
        final g=await tester.createGesture(kind:phone?PointerDeviceKind.touch:PointerDeviceKind.mouse);
        await g.down(p);
        await g.up();
        await tester.pump();
      }
      Future<void> editAt(Offset p) async {
        if(phone) {
          final g=await tester.createGesture(kind:PointerDeviceKind.touch);
          await g.down(p);
          await tester.pump(const Duration(milliseconds:650));
          await g.up();
        } else {
          final g=await tester.createGesture(kind:PointerDeviceKind.mouse,buttons:kSecondaryButton);
          await g.down(p);await g.up();
          await tester.pumpAndSettle();
          await tester.tap(find.text('Edit link…'));
        }
        await tester.pumpAndSettle();
      }
      final first=point(7,15);
      await click(first);
      await tester.pump(const Duration(seconds:1));
      await tester.pumpAndSettle();
      expect(key('link-dialog'),findsNothing);
      expect(opened,isEmpty);
      expect(key('link-chip-named-7-target'),findsNothing);
      final caret=editor.controller(b).selection;
      expect(caret.isCollapsed,true);
      expect(caret.extentOffset,inInclusiveRange(7,15));
      // Going to unrelated text disarms navigation; a first tap is inert again.
      await click(point(0,6));
      await tester.pump(const Duration(milliseconds:600));
      await click(first);
      await tester.pump(const Duration(milliseconds:600));
      expect(opened,isEmpty);
      expect(key('link-dialog'),findsNothing);
      if(phone) {
        await click(first);
      }else{
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await click(first);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      await tester.pumpAndSettle();
      expect(opened,['target']);
      expect(key('link-dialog'),findsNothing);
      expect(note.blocks.first['text'],'Before Internal and Website https://example.test');
      expect(note.blocks.last['text'],'Unchanged');

      // A drag beginning on the link is a selection, never an activation.
      final beforeDrag=opened.length;
      final gesture=await tester.createGesture(kind:phone
          ?PointerDeviceKind.touch:PointerDeviceKind.mouse);
      await gesture.down(point(7,15));
      if(phone) await tester.pump(const Duration(milliseconds:600));
      await gesture.moveTo(point(0,6));
      await tester.pump(const Duration(milliseconds:100));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(opened.length,beforeDrag);
      expect(key('link-dialog'),findsNothing);
      final editableState=tester.state<EditableTextState>(find.descendant(
        of:field,matching:find.byType(EditableText)));
      editableState.hideToolbar();
      await tester.pump();

      // Deleting the target changes only visual status, not the mark or text.
      target.deleted=DateTime.now().millisecondsSinceEpoch;
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:platform),
        home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){},
          onNavigateToNote:(id,{sectionBlockId})=>opened.add(id)))));
      await tester.pumpAndSettle();
      bool brokenStyle=false;
      (renderOf(tester,field).text as TextSpan).visitChildren((span) {
        if(span is TextSpan && span.text=='Internal' &&
            span.style?.decoration?.contains(TextDecoration.lineThrough)==true &&
            span.style?.fontWeight==FontWeight.w700) brokenStyle=true;
        return true;
      });
      expect(brokenStyle,true);
      expect(LinkUtils.extractBlockLinks(note.blocks.first).first.noteId,'target');
      final broken=point(7,15);
      if(phone) {
        await click(point(0,6));
        await tester.pump(const Duration(milliseconds:600));
        await click(broken);
        await tester.pump(const Duration(milliseconds:600));
        await click(broken);
      }else{
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await click(broken);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      await tester.pumpAndSettle();
      expect(find.text('Restore & Open'),findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      target.deleted=null;
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:platform),
        home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){},
          onNavigateToNote:(id,{sectionBlockId})=>opened.add(id)))));
      await tester.pumpAndSettle();

      // Named external URL opens the editing dialog with actual target URL.
      final external=point(20,27);
      await click(external);
      await tester.pump(const Duration(milliseconds:600));
      expect(key('link-dialog'),findsNothing);
      await editAt(external);
      expect(key('link-dialog'),findsOneWidget);
      expect((tester.widget<TextField>(key('link-url-input'))).controller!.text,
        'https://example.test/actual');
      await tester.enterText(key('link-text-input'),'Web');
      await tester.tap(key('link-save-btn'));
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'],'Before Internal and Web https://example.test');
      expect(note.blocks.first['marks'],containsAll([
        {'a':20,'b':23,'s':'italic'},
        {'a':20,'b':23,'s':'url:https://example.test/actual'},
      ]));
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'],'Before Internal and Website https://example.test');
      editor.redo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'],'Before Internal and Web https://example.test');

      // Raw URL uses the same direct interaction, with no intermediate chip.
      final updatedBlock=note.blocks.first;
      final rawField=fieldFor(editor,updatedBlock);
      final raw=LinkUtils.extractBlockLinks(updatedBlock).last;
      final rawRender=renderOf(tester,rawField);
      final rawBox=rawRender.getBoxesForSelection(TextSelection(baseOffset:raw.start,extentOffset:raw.end)).first;
      final rawPoint=rawRender.localToGlobal(rawBox.toRect().center);
      await click(rawPoint);
      await tester.pump(const Duration(milliseconds:600));
      expect(key('link-dialog'),findsNothing);
      await editAt(rawPoint);
      expect(raw.isNamed,false);
      expect(key('link-dialog'),findsOneWidget);
      expect(key('link-chip-named-${raw.start}-${raw.url}'),findsNothing);
      Navigator.of(tester.element(key('link-dialog'))).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(),isNull);
    },variant:TargetPlatformVariant({platform}));
  }

  testWidgets('Legacy inline link edits on hold and opens on a subsequent tap', (tester) async {
    final lib=Library()..autoCorrect=false;
    addTearDown(lib.dispose);
    final target=Note(id:'target',title:'Linked card');
    lib.notes.add(target);
    final note=Note(id:'card-host',title:'Host',blocks:[
      {'id':'card','type':'link','display':'compact',
       'noteId':'target','title':'Linked card','autoTitle':true},
    ]);
    final opened=<String>[];
    await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:TargetPlatform.android),
      home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){},
        onNavigateToNote:(id,{sectionBlockId})=>opened.add(id)))));
    final text=find.text('Linked card');
    await tester.tap(text);
    await tester.pump(const Duration(seconds:1));
    expect(key('link-dialog'),findsNothing);
    expect(opened,isEmpty);
    await tester.longPress(text);
    await tester.pumpAndSettle();
    expect(key('link-dialog'),findsOneWidget);
    Navigator.of(tester.element(key('link-dialog'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(text);
    await tester.pump(const Duration(seconds:1));
    expect(opened,isEmpty);
    await tester.tap(text);
    await tester.pumpAndSettle();
    expect(opened,['target']);
    expect(key('link-dialog'),findsNothing);
  });
}
