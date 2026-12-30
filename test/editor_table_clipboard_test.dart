import 'package:folio/models.dart';
import 'package:folio/editor/table_block.dart';
import 'package:folio/editor/list_table_utils.dart';
import 'package:folio/editor/table_clipboard.dart';
import 'package:folio/io/markdown_importer.dart';
import 'package:folio/io/note_exporter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_list_selection_test.dart' show ctrl;
import 'editor_markdown_paste_test.dart' show openEditor, both;
import 'editor_ime_markdown_paste_test.dart' show bulkInput;
import 'editor_quote_input_test.dart' show openQuote;

const tsv = 'Name\tValue\tInfo\r\nRow\t"a""b\nc"\t\r\nMore\t5\t" x "';
final expected = [
  ['Name', 'Value', 'Info'],
  ['Row', 'a"b\nc', ''],
  ['More', '5', ' x '],
];
const tableHtml = '<table><tr><th>Name</th><th>Value</th><th>Info</th></tr>'
    '<tr><td>Row</td><td><b>a"b<br>c</b></td><td></td></tr>'
    '<tr><td>More</td><td style="text-align:right">5</td>'
    '<td style="white-space:pre-wrap"> x </td></tr></table>';

void main() {
  testWidgets('Clipboard table preserves paragraph selection and one undo',
      (tester) async {
    final note = Note(id:'table-selection', title:'Synthetic');
    final target = note.blocks.first..['text']='BeforeDeleteAfter';
    final ed = await openEditor(tester,note,clipboard:()=>tsv,html:()=>tableHtml);
    ed.controller(target).selection = const TextSelection(baseOffset:6,extentOffset:12);
    await ctrl(tester,LogicalKeyboardKey.keyV);
    expect(note.blocks.map((b)=>b['type']), ['text','table','text']);
    expect(note.blocks.first['text'],'Before');
    expect(note.blocks.last['text'],'After');
    expect(note.blocks[1]['cells'],expected);
    expect(note.blocks[1]['cellStyles']['1:1']['bold'],true);
    expect(note.blocks[1]['cellStyles']['2:1']['align'],'right');
    expect(find.byType(TableBlockWidget),findsOneWidget);
    ed.undo();
    await tester.pumpAndSettle();
    expect(note.blocks.single['text'],'BeforeDeleteAfter');
    ed.redo();
    await tester.pumpAndSettle();
    expect(note.blocks[1]['cells'],expected);
  }, variant:both);

  testWidgets('Clipboard TSV creates table, plain mode and malformed grid remain literal',
      (tester) async {
    var clipboard = tsv;
    final note = Note(id:'table-tsv', title:'Synthetic');
    final ed = await openEditor(tester,note,clipboard:()=>clipboard);
    await ctrl(tester,LogicalKeyboardKey.keyV);
    expect(note.blocks.where((b)=>b['type']=='table').single['cells'], expected);
    ed.undo();
    await tester.pumpAndSettle();
    await ed.pasteWithMode('plain',targetBlock:note.blocks.first);
    expect(note.blocks.single['text'],tsv);
    ed.undo();
    await tester.pumpAndSettle();
    clipboard = 'one\ttwo\nragged';
    ed.focus(note.blocks.first['id'] as String).requestFocus();
    await tester.pumpAndSettle();
    await ctrl(tester,LogicalKeyboardKey.keyV);
    expect(note.blocks.single['text'],clipboard);
    expect(note.blocks.single['type'],'text');
  }, variant:both);

  testWidgets('Unsupported HTML table with no plain flavor preserves exact source',
      (tester) async {
    const malformed='<table><tr><td colspan="2">A</td></tr></table><p>Outside</p>';
    final note=Note(id:'table-invalid',title:'Synthetic');
    await openEditor(tester,note,clipboard:()=>'',html:()=>malformed);
    await ctrl(tester,LogicalKeyboardKey.keyV);
    expect(note.blocks.single['text'],malformed);
    expect(note.blocks.single['type'],'text');
  },variant:both);

  testWidgets('Ctrl+V in existing table expands selected anchor and one undo',
      (tester) async {
    final note = Note(id:'table-existing',title:'Synthetic');
    final ed = await openEditor(tester,note,clipboard:()=>tsv,html:()=>tableHtml);
    await ctrl(tester,LogicalKeyboardKey.keyV);
    final table = note.blocks.where((b)=>b['type']=='table').single;
    final target = find.byKey(ValueKey('${table['id']}-1-1'));
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
    await ctrl(tester,LogicalKeyboardKey.keyV);
    expect(table['cells'],[
      ['Name','Value','Info',''],
      ['Row','Name','Value','Info'],
      ['More','Row','a"b\nc',''],
      ['','More','5',' x '],
    ]);
    ed.undo();
    await tester.pumpAndSettle();
    expect(note.blocks.where((b)=>b['type']=='table').single['cells'],expected);
  },variant:both);

  testWidgets('IME bulk TSV recognizes editable grid with exact paragraph boundaries',
      (tester) async {
    final note=Note(id:'table-ime',title:'Synthetic');
    note.blocks.first['text']='PrefixXXSuffix';
    final editor=await openQuote(tester,note,phone:true);
    editor.controller(note.blocks.first).selection=const TextSelection(baseOffset:6,extentOffset:8);
    await tester.pumpAndSettle();
    await bulkInput(tester,'Prefix${tsv}Suffix',6+tsv.length);
    expect(note.blocks.where((b)=>b['type']=='table').single['cells'],expected);
    expect(note.blocks.first['text'],'Prefix');
    expect(note.blocks.last['text'],'Suffix');
    editor.undo();
    await tester.pumpAndSettle();
    expect(note.blocks.single['text'],'PrefixXXSuffix');
  },variant:TargetPlatformVariant.only(TargetPlatform.android));

  test('Editable native table round-trips TSV, Markdown, HTML without losing cell contents',(){
    final cells=[
      ['Name','Flags','Path'],
      [' <x> & | ', 'a"b\r\nc\td', r'C:\work\**a**'],
      ['','line\n',''],
    ];
    final styles={
      '0:1':{'align':'right'},
      '1:1':{'align':'right','bold':true,'italic':true},
      '2:1':{'align':'right'},
    };
    final table=ClipboardTable(cells,styles).toBlock(id:'t');
    final note=Note(id:'roundtrip',title:'Synthetic',blocks:[table]);
    final text=TableUtils.exportTsv(cells);
    expect(parseTsvTable(text,requireGrid:false)!.cells,cells);
    final md=NoteExporter.toMarkdown(note);
    final imported=MarkdownImporter.parse(md).blocks.singleWhere((b)=>b['type']=='table');
    expect(imported['cells'],cells);
    expect(imported['cellStyles']['1:1'],styles['1:1']);
    final html=TableUtils.exportHtml(cells,cellStyles:styles);
    final fromHtml=parseHtmlTable(html,plainText:text);
    expect(fromHtml!.cells,cells);
    expect(fromHtml.cellStyles['1:1'],styles['1:1']);
  });

  test('Malformed and oversized grids do not modify an existing table',(){
    final table=ClipboardTable(expected).toBlock(id:'t');
    expect(TableUtils.pasteTsv(table,'one\ttwo\nragged'),false);
    expect(TableUtils.pasteTsv(table,'too\tmany',startRow:200),false);
    expect(table['cells'],expected);
  });
}
