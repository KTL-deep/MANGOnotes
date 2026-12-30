import 'package:flutter/foundation.dart' show ValueKey;
import 'package:folio/models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'editor_quote_input_test.dart' show openQuote;

void main() {
  for (final phone in [false,true]) {
    testWidgets('Typed wiki alias and external link render natively: phone=$phone',(t) async {
      final note=Note(id:'source',title:'Fixture',blocks:[
        {'id':'text','type':'text','text':'','marks':<dynamic>[]}
      ]);
      final editor=await openQuote(t,note,phone:phone);
      editor.lib.notes.add(Note(id:'target',title:'Смета',blocks:[]));
      final c=editor.controller(note.blocks.first);
      Future<void> type(String text) async {
        for(final char in text.split('')){
          final current=c.text+char;
          t.testTextInput.updateEditingValue(TextEditingValue(text:current,
              selection:TextSelection.collapsed(offset:current.length)));
          await t.pump();
        }
      }
      await type('[[Смета|Бюджет]]');
      expect(c.text,'Бюджет');
      expect(c.marks.single['s'],'note:target');
      await type(' [Сайт](https://example.org)');
      expect(c.text,'Бюджет Сайт');
      expect(c.marks.last['s'],'url:https://example.org');
      expect(note.blocks.single['text'],'Бюджет Сайт');
      await type(' [[См');
      final chip=find.byKey(const ValueKey('link-suggest-target'));
      expect(chip,findsOneWidget);
      await t.ensureVisible(chip);
      await t.tap(chip);
      await t.pumpAndSettle();
      expect(c.text,'Бюджет Сайт Смета ');
      expect(c.marks.last['s'],'note:target|auto');
      expect(t.takeException(),isNull);
    },variant:TargetPlatformVariant.only(phone?TargetPlatform.android:TargetPlatform.windows));
  }
}
