import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/title_capitalization.dart';
import 'package:folio/models.dart';
import 'focus_editor_test.dart' show openEditor, paragraph;

void main() {
  test(
    'title formatter leaves active composition alone and capitalizes on commit',
    () {
      const formatter = TitleCapitalizationFormatter();
      const composed = TextEditingValue(
        text: 'ёж',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      expect(
        formatter.formatEditUpdate(TextEditingValue.empty, composed),
        composed,
      );
      final committed = formatter.formatEditUpdate(
        composed,
        composed.copyWith(composing: TextRange.empty),
      );
      expect(committed.text, 'Ёж');
      expect(committed.selection.baseOffset, 2);
      const pasted = TextEditingValue(
        text: '  «aPI» — тЕСТ',
        selection: TextSelection(
          baseOffset: 9,
          extentOffset: 2,
          isDirectional: true,
        ),
      );
      final result = formatter.formatEditUpdate(TextEditingValue.empty, pasted);
      expect(result.text, '  «API» — тЕСТ');
      expect(result.selection, pasted.selection);
      final legacy = const TextEditingValue(
        text: 'legacy',
        selection: TextSelection.collapsed(offset: 0),
      );
      expect(
        formatter
            .formatEditUpdate(
              legacy,
              legacy.copyWith(
                selection: const TextSelection.collapsed(offset: 3),
              ),
            )
            .text,
        'legacy',
      );
    },
  );

  for (final phone in [false, true]) {
    testWidgets(
      'explicit title only, Russian/English and paste, phone=$phone',
      (tester) async {
        final note = Note(
          id: 'title',
          title: 'старый импорт',
          blocks: [paragraph('body', 'текст без изменения')],
        );
        final editor = await openEditor(
          tester,
          note,
          size: phone ? const Size(360, 800) : const Size(1400, 900),
          platform: phone ? TargetPlatform.android : TargetPlatform.windows,
        );
        final title = find.byWidgetPredicate(
          (w) => w is TextField && w.controller == editor.title,
        );
        expect(editor.title.text, 'старый импорт');
        expect(note.title, 'старый импорт');
        await tester.enterText(title, '  «ёжик» и API');
        await tester.pumpAndSettle();
        expect(note.title, '  «Ёжик» и API');
        await tester.enterText(title, 'english MIXED');
        await tester.pumpAndSettle();
        expect(note.title, 'English MIXED');
        expect(editor.title.selection.baseOffset, 'English MIXED'.length);
        final field = find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.controller == editor.controller(note.blocks.first),
        );
        await tester.enterText(field, 'lowercase body');
        await tester.pumpAndSettle();
        expect(note.blocks.first['text'], 'lowercase body');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
