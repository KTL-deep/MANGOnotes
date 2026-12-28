import 'package:folio/models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_quote_input_test.dart' show openQuote;

void main() {
  for (final phone in [false, true]) {
    testWidgets(
      'Markdown input renders native marks on ${phone ? 'Android' : 'Windows'}',
      (tester) async {
        final note = Note(
          id: 'visual-inline',
          title: 'Visual inline fixture',
          blocks: [
            {'id': 'para', 'type': 'text', 'text': '', 'marks': <dynamic>[]},
          ],
        );
        final editor = await openQuote(tester, note, phone: phone);
        final ctrl = editor.controller(note.blocks.first);
        Future<void> type(
          String text, {
          TextRange composing = TextRange.empty,
        }) async {
          tester.testTextInput.updateEditingValue(
            TextEditingValue(
              text: text,
              selection: TextSelection.collapsed(offset: text.length),
              composing: composing,
            ),
          );
          await tester.pumpAndSettle();
        }

        for (final text in [
          '*',
          '**',
          '**b',
          '**bo',
          '**bol',
          '**bold',
          '**bold*',
        ]) {
          await type(text);
          expect(ctrl.text, text);
        }
        await type('**bold**');
        expect(ctrl.text, 'bold');
        expect(note.blocks.first['text'], 'bold');
        expect(ctrl.marks, [
          {'a': 0, 'b': 4, 's': 'bold'},
        ]);
        await type('bold ');
        await type('bold n');
        expect(ctrl.marks, [
          {'a': 0, 'b': 4, 's': 'bold'},
        ]);
        // Formatting selection uses the existing native controller, not markup.
        ctrl.selection = const TextSelection(baseOffset: 5, extentOffset: 6);
        ctrl.format('italic');
        await tester.pumpAndSettle();
        expect(ctrl.text, 'bold n');
        expect(
          ctrl.marks.any(
            (m) => m['a'] == 5 && m['b'] == 6 && m['s'] == 'italic',
          ),
          isTrue,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(
        phone ? TargetPlatform.android : TargetPlatform.windows,
      ),
    );
  }
}
