import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models.dart';
import 'editor_list_selection_test.dart' show ctrl;
import 'editor_markdown_paste_test.dart' show openEditor, both;

void main() {
  for (final flavor in ['toolbar', 'html', 'tsv', 'markdown']) {
    testWidgets('Divider directly before table via $flavor, with undo', (tester) async {
      final note = Note(id: 'divider-table-$flavor', title: 'Synthetic');
      note.blocks.first['text'] = 'Before';
      final ed = await openEditor(tester, note,
          clipboard: () => flavor == 'markdown' ? '| A | B |\n| --- | --- |\n| 1 | 2 |' : 'A\tB\n1\t2',
          html: () => flavor == 'html' ? '<table><tr><td>A</td><td>B</td></tr><tr><td>1</td><td>2</td></tr></table>' : null);
      ed.add('divider');
      await tester.pumpAndSettle();
      expect(note.blocks.map((b) => b['type']), ['text','divider','text']);
      if (flavor == 'toolbar') {
        ed.add('table');
        await tester.pumpAndSettle();
      } else {
        await ctrl(tester, LogicalKeyboardKey.keyV);
      }
      expect(note.blocks.map((b) => b['type']), ['text','divider','table','text']);
      expect(note.blocks.first['text'], 'Before');
      expect(note.blocks.last['text'], '');
      expect(ed.focus(note.blocks.last['id'] as String).hasFocus, isTrue);
      ed.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.map((b) => b['type']), ['text','divider','text']);
    }, variant: both);
  }
  testWidgets('Keep separate intentional blank line and later text', (tester) async {
    final note = Note(id: 'divider-blank', title: 'Synthetic', blocks: [
      {'type':'text','id':'lead','text':'Start','marks':<Map<String,dynamic>>[]},
      {'type':'text','id':'empty','text':'','marks':<Map<String,dynamic>>[]},
      {'type':'divider','id':'divider'},
      {'type':'text','id':'caret','text':'','marks':<Map<String,dynamic>>[]},
      {'type':'text','id':'tail','text':'Tail','marks':<Map<String,dynamic>>[]},
    ]);
    final ed = await openEditor(tester, note, clipboard: ()=>'');
    ed.focus('caret').requestFocus();
    await tester.pumpAndSettle();
    ed.add('table');
    await tester.pumpAndSettle();
    expect(note.blocks.map((b)=>b['type']), ['text','text','divider','table','text','text']);
    expect(note.blocks[1]['id'], 'empty');
    expect(note.blocks.last['text'], 'Tail');
  }, variant: both);
}

