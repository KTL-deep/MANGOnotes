import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models.dart';
import 'editor_list_selection_test.dart' show ctrl;
import 'editor_markdown_paste_test.dart' show openEditor, both;

void main() {
  testWidgets('Real grid drag commits once, cancel is no-op, undo/redo restore widths',
    (tester) async {
      final note=Note(id:'resize-grid',title:'Synthetic');
      final editor=await openEditor(tester,note,clipboard:()=> 'A\tB\nC\tD');
      await ctrl(tester,LogicalKeyboardKey.keyV);
      Map<String,dynamic> table()=>note.blocks.singleWhere((b)=>b['type']=='table');
      final id=table()['id'];
      final boundary=find.byKey(ValueKey('tbl-grid-resize-$id-0'));
      final phone=Theme.of(tester.element(boundary)).platform==TargetPlatform.android;
      expect(table()['colWidths'],isNull);
      final original=tester.getCenter(boundary);
      final gesture=await tester.startGesture(original,kind:phone?PointerDeviceKind.touch:PointerDeviceKind.mouse);
      await gesture.moveBy(const Offset(30,0)); await tester.pump();
      await gesture.moveBy(const Offset(25,0)); await tester.pump();
      expect(table()['colWidths'],isNull,reason:'drag preview must not persist');
      await gesture.cancel(); await tester.pumpAndSettle();
      expect(table()['colWidths'],isNull);
      expect(tester.getCenter(boundary).dx,closeTo(original.dx,1));
      await tester.drag(boundary,const Offset(40,0),kind:phone?PointerDeviceKind.touch:PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      final changed=List.of(table()['colWidths'] as List);
      expect(changed,isNotEmpty);
      editor.undo(); await tester.pumpAndSettle();
      expect(table()['colWidths'],isNull);
      editor.redo(); await tester.pumpAndSettle();
      expect(table()['colWidths'],changed);
      expect(table()['cells'],[['A','B'],['C','D']]);
    },variant:both);
}
