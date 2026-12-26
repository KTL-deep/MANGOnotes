import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor.dart';
import 'package:folio/editor/rich_text_utils.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/io/note_exporter.dart';
import 'editor_cross_block_selection_test.dart' show paragraph;

void main() {
  test('red palette replaces pink while legacy marks render and export unchanged', () {
    expect(RichTextCatalog.highlights.map((h)=>h.markKey),contains('hl:red'));
    expect(RichTextCatalog.highlights.map((h)=>h.markKey),isNot(contains('hl:pink')));
    expect(RichTextCatalog.resolveHighlight('hl:pink'),const Color(0x52f472b6));
    expect(RichTextCatalog.resolveHighlight('hl:red'),const Color(0x52ef4444));
    final note=Note(id:'colors',blocks:[paragraph('p','Pink Red')..['marks']=[
      {'a':0,'b':4,'s':'hl:pink'},{'a':5,'b':8,'s':'hl:red'},
    ]]);
    final html=NoteExporter.toHtml(note);
    expect(html,contains('f472b6'));
    expect(html,contains('ef4444'));
  });
  for(final platform in [TargetPlatform.windows,TargetPlatform.android]) {
    testWidgets('Remove highlight preserves neighbors and link/bold with one undo ($platform)', (tester) async {
      final lib=Library()..autoCorrect=false;
      addTearDown(lib.dispose);
      final b=paragraph('color','abcdefghij')..['marks']=[
        {'a':0,'b':10,'s':'hl:pink'},
        {'a':2,'b':8,'s':'bold'},
        {'a':2,'b':8,'s':'url:https://example.test'},
      ];
      final note=Note(id:'remove-highlight',title:'Color',blocks:[b]);
      await tester.pumpWidget(MaterialApp(theme:ThemeData(platform:platform),
        home:Scaffold(body:NoteEditor(note:note,lib:lib,changed:(){}))));
      final editor=tester.state<NoteEditorState>(find.byType(NoteEditor));
      final c=editor.controller(b);
      editor.focus('color').requestFocus();
      await tester.pumpAndSettle();
      c.selection=const TextSelection(baseOffset:3,extentOffset:7);
      await tester.pumpAndSettle();
      final palette=find.byKey(const ValueKey('focus-highlight'));
      await tester.ensureVisible(palette);
      await tester.tap(palette);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('btn-hl:red')),findsOneWidget);
      expect(find.byKey(const ValueKey('btn-hl:pink')),findsNothing);
      final remove=find.byKey(const ValueKey('remove-highlight'));
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(c.text,'abcdefghij');
      expect(c.marks,unorderedEquals([
        {'a':0,'b':3,'s':'hl:pink'}, {'a':7,'b':10,'s':'hl:pink'},
        {'a':2,'b':8,'s':'bold'}, {'a':2,'b':8,'s':'url:https://example.test'},
      ]));
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['marks'],contains(equals({'a':0,'b':10,'s':'hl:pink'})));
      editor.redo();
      await tester.pumpAndSettle();
      expect(note.blocks.first['marks'],contains(equals({'a':7,'b':10,'s':'hl:pink'})));
      expect(tester.takeException(),isNull);
    },variant:TargetPlatformVariant({platform}));
  }
}
