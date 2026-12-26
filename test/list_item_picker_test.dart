import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'editor_list_selection_test.dart' show item;
import 'editor_cross_block_selection_test.dart' show fieldFor;
import 'editor_spell_menu_test.dart' show rightClickWord;

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('Choose nonadjacent list items, delete, undo redo ($platform)', (tester) async {
      final phone = platform == TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = phone ? const Size(390,844) : const Size(1200,900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final lib = Library()..autoCorrect = false;
      addTearDown(lib.dispose);
      final note = Note(id:'pick-list', title:'List', blocks:[
        item('first', 'Keep first', 'number'),
        item('remove-one', 'Remove this', 'number')
            ..['marks'] = [{'a':0,'b':6,'s':'bold'}],
        item('unchanged', 'Leave task checked', 'check'),
        item('unticked', 'Remove unchecked task', 'check')
            ..['marks'] = [{'a':0,'b':6,'s':'url:https://example.test/'}],
        item('last','Keep last','bullet'),
      ]);
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:platform),
          home:Scaffold(body:NoteEditor(note:note, lib:lib, changed:(){}))));
      final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
      final before = jsonEncode(note.blocks);
      final field = fieldFor(editor, note.blocks[1]);
      if (phone) {
        await tester.longPress(field);
        await tester.pumpAndSettle();
      } else {
        await rightClickWord(tester, field, 0, 6);
      }
      final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(find.byType(AdaptiveTextSelectionToolbar));
      toolbar.buttonItems!.singleWhere((b) => b.label=='Select items…').onPressed!();
      await tester.pumpAndSettle();
      final other = find.byKey(const ValueKey('pick-list-item-unticked'));
      await tester.tap(other);
      await tester.pumpAndSettle();
      expect(find.text('Selected: 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('selected-item-marker-unchanged')), findsNothing);
      expect(note.blocks[3]['done'], false, reason:'picking is not ticking');
      expect(note.blocks[2]['done'], true);
      expect(jsonEncode(note.blocks), before);
      if (phone) {
        await tester.tap(find.byKey(const ValueKey('delete-selected-list-items')));
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      }
      await tester.pumpAndSettle();
      expect(note.blocks.map((b)=>b['id']), ['first','unchanged','last']);
      expect(note.blocks[1]['done'], true);
      expect(find.byKey(const ValueKey('delete-selected-list-items')), findsNothing);
      expect(editor.focus('unchanged').hasFocus, true);
      expect(editor.controller(note.blocks[1]).selection.baseOffset,0);

      editor.undo();
      await tester.pumpAndSettle();
      expect(jsonEncode(note.blocks), before);
      editor.redo();
      await tester.pumpAndSettle();
      expect(note.blocks.map((b)=>b['id']), ['first','unchanged','last']);
      expect(tester.takeException(), isNull);
    }, variant:TargetPlatformVariant({platform}));
  }

  testWidgets('Android selection can be cancelled or deselected without changes', (tester) async {
    final lib = Library()..autoCorrect=false;
    addTearDown(lib.dispose);
    final note = Note(id:'cancel-pick', title:'List', blocks:[
      item('one','First','bullet'), item('two','Second','bullet'),
    ]);
    await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:TargetPlatform.android),
        home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){}))));
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    await tester.longPress(fieldFor(editor,note.blocks.first));
    await tester.pumpAndSettle();
    tester.widget<AdaptiveTextSelectionToolbar>(find.byType(AdaptiveTextSelectionToolbar))
        .buttonItems!.singleWhere((b)=>b.label=='Select items…').onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pick-list-item-one')));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('delete-selected-list-items'))).onPressed,null);
    await tester.tap(find.byTooltip('Clear selection'));
    await tester.pumpAndSettle();
    expect(note.blocks.map((b)=>b['text']), ['First','Second']);
    expect(find.byKey(const ValueKey('pick-list-item-one')), findsNothing);
  });
  testWidgets('Android narrow whole-list selection has explicit Delete and undo', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320,800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final lib = Library()..autoCorrect=false;
    addTearDown(lib.dispose);
    final note = Note(id:'delete-range-mobile', title:'List', blocks:[
      item('one','First','bullet'), item('two','Second','bullet'),
      item('three','Third','bullet'),
    ]);
    await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:TargetPlatform.android),
        home:Scaffold(body:NoteEditor(note:note, lib:lib, changed:(){}))));
    final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
    final first=fieldFor(editor,note.blocks.first);
    final last=fieldFor(editor,note.blocks.last);
    final gesture=await tester.startGesture(
      tester.getRect(first).centerLeft+const Offset(12,0),
      kind:PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds:650));
    await gesture.moveTo(tester.getRect(last).centerRight-const Offset(2,0),
      timeStamp:const Duration(milliseconds:650));
    await tester.pumpAndSettle();
    await gesture.up(timeStamp:const Duration(milliseconds:680));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Delete selection'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete selection'));
    await tester.pumpAndSettle();
    expect(note.blocks.single['text'],'');
    expect(note.blocks.single['list'],isNull);
    editor.undo();
    await tester.pumpAndSettle();
    expect(note.blocks.map((b)=>b['text']),['First','Second','Third']);
    expect(tester.takeException(),isNull);
  });

}
