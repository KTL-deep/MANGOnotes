import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models.dart';
import 'package:folio/editor/list_table_utils.dart';
import 'package:folio/editor/table_clipboard.dart';
import 'package:folio/io/note_exporter.dart';
import 'editor_markdown_paste_test.dart' show openEditor, both;

void main() {
  testWidgets('Vertical alignment lays short fields at top/middle/bottom without altering row height; range undo/redo',
      (tester) async {
    final note=Note(id:'valign',title:'Synthetic',blocks:[
      {'id':'text','type':'text','text':'Before'},
      {'id':'grid','type':'table','cells':[
        ['A','B','Long\nline 2\nline 3\nline 4'],['X','Y','Z']],
        'cellStyles':{'0:0':{'align':'right','bold':true}}},
    ]);
    final ed=await openEditor(tester,note,clipboard:()=> '');
    Finder cell(int r,int c)=>find.byKey(ValueKey('grid-$r-$c'));
    Map<String,dynamic> table()=>note.blocks.singleWhere((b)=>b['id']=='grid');
    Future<void> choice(String menu,String label) async {
      await tester.tap(find.byKey(ValueKey('tbl-$menu-grid')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(cell(0,0)); await tester.tap(cell(0,0)); await tester.pumpAndSettle();
    final baseline=tester.getTopLeft(cell(0,0)).dy;
    final nextRow=tester.getTopLeft(cell(1,0)).dy;
    await choice('format','Align bottom');
    expect(tester.getTopLeft(cell(0,0)).dy,greaterThan(baseline));
    expect(tester.getTopLeft(cell(1,0)).dy,closeTo(nextRow,1));
    expect(TableUtils.cellStyle(table(),0,0),{'align':'right','bold':true,'verticalAlign':'bottom'});
    // Tap the empty top of a tall bottom-aligned cell: it must still be a
    // complete selection/editing target.
    await tester.tap(cell(0,1)); await tester.pumpAndSettle();
    await tester.tapAt(Offset(tester.getCenter(cell(0,0)).dx,baseline+2));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(find.descendant(of:cell(0,0),matching:find.byType(EditableText))).focusNode.hasFocus,isTrue);
    await choice('select','Select row');
    await choice('format','Align middle');
    for (final c in [0,1,2]) {
      expect(TableUtils.cellStyle(table(),0,c)['verticalAlign'],'middle');
    }
    expect(tester.getTopLeft(cell(0,1)).dy,greaterThan(baseline));
    expect(tester.getTopLeft(cell(1,0)).dy,closeTo(nextRow,1));
    ed.undo(); await tester.pumpAndSettle();
    expect(TableUtils.cellStyle(table(),0,0)['verticalAlign'],'bottom');
    expect(TableUtils.cellStyle(table(),0,1)['verticalAlign'],isNull);
    ed.redo(); await tester.pumpAndSettle();
    expect(TableUtils.cellStyle(table(),0,1)['verticalAlign'],'middle');
    await tester.tap(cell(0,1)); await tester.pumpAndSettle();
    await choice('format','Align top');
    expect(TableUtils.cellStyle(table(),0,1)['verticalAlign'],isNull);
    expect(tester.getTopLeft(cell(0,1)).dy,closeTo(baseline,1));
  },variant:both);
  test('PDF output with mixed vertical alignments is generated', () async {
    final note=Note(id:'pdf-valign',title:'Vertical alignment',blocks:[
      {'id':'grid','type':'table','cells':[
        ['TopMarker','MiddleMarker','BottomMarker','Line1\nLine2\nLine3\nLine4'],
      ], 'cellStyles':{'0:1':{'verticalAlign':'middle'},'0:2':{'verticalAlign':'bottom'}}},
    ]);
    final data=await NoteExporter.toPdfBytes(note);
    expect(String.fromCharCodes(data),startsWith('%PDF-'));
    final path=Platform.environment['MANGO_VALIGN_PDF'];
    if(path!=null) File(path).writeAsBytesSync(data);
  });
  test('HTML clipboard supports valign and CSS; GFM exports content safely', () {
    final imported=parseHtmlTable('<table><tr valign="bottom"><td style="vertical-align:middle;text-align:right"><b>A</b></td><td>B</td></tr><tr><td valign="top">C</td><td>D</td></tr></table>')!;
    expect(imported.cellStyles['0:0'],{'bold':true,'align':'right','verticalAlign':'middle'});
    expect(imported.cellStyles['0:1'],{'verticalAlign':'bottom'});
    expect(imported.cellStyles['1:0'],isNull);
    final html=TableUtils.exportHtml(imported.cells,cellStyles:imported.cellStyles);
    expect(html,contains('vertical-align:middle'));
    expect(html,contains('vertical-align:bottom'));
    final roundTrip=parseHtmlTable(html)!;
    expect(roundTrip.cells,imported.cells);
    expect(roundTrip.cellStyles['0:0']?['verticalAlign'],'middle');
    expect(roundTrip.cellStyles['0:1']?['verticalAlign'],'bottom');
    final note=Note(id:'export',title:'Table',blocks:[imported.toBlock(id:'grid')]);
    final markdown=NoteExporter.toMarkdown(note);
    expect(markdown,contains('**A**'));
    expect(markdown,contains('B'));
    expect(markdown,isNot(contains('vertical-align')));
  });
}
