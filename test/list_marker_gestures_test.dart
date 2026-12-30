import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'editor_list_selection_test.dart' show item;

void main() {
  testWidgets('Android hold marker, hold range end, toggle nonadjacent, delete and undo', (t) async {
    final lib = Library()..autoCorrect = false;
    addTearDown(lib.dispose);
    final note = Note(id:'gestures', title:'List', blocks:[
      item('a','Start','bullet'), item('b','Nested','number')..['indent']=1,
      item('c','Task','check'), item('d','Keep','number'), item('e','Last','bullet'),
    ]);
    await t.pumpWidget(MaterialApp(theme:ThemeData(platform:TargetPlatform.android),
      home:Scaffold(body:NoteEditor(note:note, lib:lib, changed:(){}))));
    Finder marker(String id) => find.byKey(ValueKey('pick-marker-$id'));
    Finder row(String id) => find.byKey(ValueKey('pick-list-item-$id'));
    final done = note.blocks[2]['done'];
    await t.tap(marker('c')); await t.pumpAndSettle();
    expect(note.blocks[2]['done'], !done);
    final previous = jsonEncode(note.blocks);
    await t.longPress(marker('c')); await t.pumpAndSettle();
    expect(note.blocks[2]['done'], !done);
    expect(find.text('Selected: 1'), findsOneWidget);
    await t.longPress(row('a')); await t.pumpAndSettle();
    expect(find.text('Selected: 3'), findsOneWidget);
    await t.tap(row('e')); await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('delete-selected-list-items'))); await t.pumpAndSettle();
    expect(note.blocks.map((b)=>b['id']), ['d']);
    t.state<NoteEditorState>(find.byType(NoteEditor)).undo(); await t.pumpAndSettle();
    expect(jsonEncode(note.blocks), previous);
  }, variant:TargetPlatformVariant({TargetPlatform.android}));
}
