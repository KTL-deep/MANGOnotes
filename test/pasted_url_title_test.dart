import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/editor/link_utils.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';
import 'editor_cross_block_selection_test.dart' show paragraph;

void main() {
  const url='https://example.test/article';
  // The actual Windows host uses the native rich clipboard even when the
  // widget simulates Android. Supply both transport fixtures without opening
  // the real user's clipboard (and leave attachment reads empty).
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockDecodedMessageHandler(Native.channel, (message) async {
        final request=jsonDecode(message!);
        return jsonEncode({'value':request['method']=='readClipboardRich'
          ? {'text':url,'html':null} : null});
      });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockDecodedMessageHandler(Native.channel,null);
  });
  for(final platform in [TargetPlatform.windows,TargetPlatform.android]) {
    testWidgets('Bare pasted URL resolves title in one undoable inline edit ($platform)', (tester) async {
      final lib=Library()..autoCorrect=false;
      addTearDown(lib.dispose);
      final b=paragraph('p','Keep ')..['marks']=[{'a':0,'b':5,'s':'bold'}];
      final note=Note(id:'paste',title:'Title',blocks:[b,paragraph('other','Unchanged')]);
      final result=Completer<String?>();
      final requests=<String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,(call)async {
        if(call.method=='Clipboard.getData')return {'text':url};
        return null;
      });
      addTearDown(()=>tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,null));
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:platform),
        home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){},
          linkTitleLookup:(raw){requests.add(raw);return result.future;}))));
      final editor=tester.state<NoteEditorState>(find.byType(NoteEditor));
      editor.focus('p').requestFocus();
      await tester.pumpAndSettle();
      final c=editor.controller(b);
      c.selection=const TextSelection.collapsed(offset:5);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(c.text,'Keep $url');
      expect(requests,[url]);
      expect(LinkUtils.extractBlockLinks(b).single.url,url);
      expect(b['type'],'text');
      result.complete('Example article');
      await tester.pumpAndSettle();
      expect(c.text,'Keep Example article');
      expect(c.marks.any((m)=>m['s']=='bold' && m['a']<=5 && m['b']>=20),true);
      final link=LinkUtils.extractBlockLinks(b).single;
      expect(link.displayText,'Example article');
      expect(link.url,url);
      expect(note.blocks.last['text'],'Unchanged');
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'],'Keep ');
      expect(LinkUtils.extractBlockLinks(note.blocks.first),isEmpty);
      editor.redo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'],'Keep Example article');
      expect(LinkUtils.extractBlockLinks(note.blocks.first).single.url,url);
    },variant:TargetPlatformVariant({platform}));
  }

  for(final source in ['toolbar-empty','toolbar-existing','ime-empty','ime-existing']) {
    testWidgets('Android clipboard entry point resolves pasted URL: $source', (tester) async {
      final lib=Library()..autoCorrect=false;
      addTearDown(lib.dispose);
      final initial=source.endsWith('existing')?'Prefix ':'';
      final b=paragraph('p',initial);
      final note=Note(id:'paste-ui',title:'Title',blocks:[b,paragraph('other','Unchanged')]);
      final result=Completer<String?>();
      final requests=<String>[];
      final messenger=tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform,(call)async {
        if(call.method=='Clipboard.getData')return {'text':url};
        if(call.method=='Clipboard.hasStrings')return {'value':true};
        return null;
      });
      addTearDown(()=>messenger.setMockMethodCallHandler(SystemChannels.platform,null));
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:TargetPlatform.android),
        home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){},
          linkTitleLookup:(raw){requests.add(raw);return result.future;}))));
      final editor=tester.state<NoteEditorState>(find.byType(NoteEditor));
      final c=editor.controller(b);
      final field=find.byWidgetPredicate((w)=>w is TextField&&w.controller==c);
      await tester.tap(field);
      await tester.pumpAndSettle();
      c.selection=TextSelection.collapsed(offset:initial.length);
      await tester.pump();
      if(source.startsWith('toolbar')) {
        final editable=tester.state<EditableTextState>(find.descendant(
          of:field,matching:find.byType(EditableText)));
        editable.showToolbar();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Paste'));
      } else {
        tester.testTextInput.updateEditingValue(TextEditingValue(
          text:'$initial$url',
          selection:TextSelection.collapsed(offset:initial.length+url.length),
        ));
      }
      await tester.pumpAndSettle();
      expect(c.text,'$initial$url');
      expect(requests,[url]);
      expect(LinkUtils.extractBlockLinks(b).single.url,url);
      // Cursor-only movement must not abandon an otherwise valid title lookup.
      c.selection=const TextSelection.collapsed(offset:0);
      result.complete('Example title');
      await tester.pumpAndSettle();
      expect(c.text,'${initial}Example title');
      expect(c.selection.extentOffset,0);
      expect(LinkUtils.extractBlockLinks(b).single.displayText,'Example title');
      expect(LinkUtils.extractBlockLinks(b).single.url,url);
      expect(note.blocks.last['text'],'Unchanged');
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['text'],initial);
    },variant:const TargetPlatformVariant({TargetPlatform.android}));
  }

  for(final stale in [false,true]) {
    testWidgets('Offline or concurrent editor change keeps raw clickable URL (stale: $stale)', (tester) async {
      final lib=Library()..autoCorrect=false;
      addTearDown(lib.dispose);
      final b=paragraph('p','');
      final note=Note(id:'fallback',title:'Title',blocks:[b]);
      final result=Completer<String?>();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,(call)async {
        if(call.method=='Clipboard.getData')return {'text':url};
        return null;
      });
      addTearDown(()=>tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,null));
      await tester.pumpWidget(MaterialApp(home:Scaffold(body:NoteEditor(note:note,lib:lib,
        changed:(){},linkTitleLookup:(_)=>result.future))));
      final editor=tester.state<NoteEditorState>(find.byType(NoteEditor));
      editor.focus('p').requestFocus();
      await tester.pumpAndSettle();
      final c=editor.controller(b);
      final paste=editor.pasteWithMode('original',targetBlock:b);
      await tester.pumpAndSettle();
      expect(c.text,url);
      if(stale) {
        c.value=TextEditingValue(text:'$url changed',selection:TextSelection.collapsed(offset:url.length+8));
        await tester.pumpAndSettle();
      }
      result.complete(stale?'Late title':null);
      await paste;
      await tester.pumpAndSettle();
      expect(c.text,stale?'$url changed':url);
      expect(LinkUtils.extractBlockLinks(b).first.url,url);
    });
  }

  for(final protected in [false,true]) {
    testWidgets('IME never fetches incremental typing or protected note ($protected)', (tester) async {
      final lib=Library()..autoCorrect=false;
      addTearDown(lib.dispose);
      final b=paragraph('p','');
      final note=Note(id:'ime-safety',locked:protected,title:'Title',blocks:[b]);
      if(protected) lib.unlocked.add(note.id);
      var requests=0;
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:TargetPlatform.android),
        home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){},
          linkTitleLookup:(_)async {requests++;return 'Never';}))));
      final editor=tester.state<NoteEditorState>(find.byType(NoteEditor));
      editor.focus('p').requestFocus();
      await tester.pumpAndSettle();
      if(protected) {
        tester.testTextInput.updateEditingValue(TextEditingValue(
          text:url,selection:TextSelection.collapsed(offset:url.length)));
        await tester.pumpAndSettle();
      }else{
        for(var i=1;i<=url.length;i++) {
          tester.testTextInput.updateEditingValue(TextEditingValue(
            text:url.substring(0,i),selection:TextSelection.collapsed(offset:i)));
          await tester.pump();
        }
      }
      expect(requests,0);
      expect(b['text'],url);
      expect(LinkUtils.extractBlockLinks(b).single.url,url);
    },variant:const TargetPlatformVariant({TargetPlatform.android}));
  }

  testWidgets('Locked but unlocked editor never starts a network title lookup', (tester) async {
    final lib=Library()..autoCorrect=false;
    addTearDown(lib.dispose);
    final b=paragraph('p','');
    final note=Note(id:'protected',locked:true,title:'Protected',blocks:[b]);
    lib.unlocked.add(note.id);
    var requests=0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,(call)async {
      if(call.method=='Clipboard.getData')return {'text':url};
      return null;
    });
    addTearDown(()=>tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,null));
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:NoteEditor(note:note,lib:lib,
      changed:(){},linkTitleLookup:(_)async{requests++;return 'Do not fetch';}))));
    final editor=tester.state<NoteEditorState>(find.byType(NoteEditor));
    final paste=editor.pasteWithMode('original',targetBlock:b);
    await tester.pumpAndSettle();
    await paste;
    expect(requests,0);
    expect(b['text'],url);
    expect(LinkUtils.extractBlockLinks(b).single.url,url);
  });
}
