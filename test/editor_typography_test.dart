import 'package:folio/models.dart';
import 'package:folio/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'editor_quote_input_test.dart' show openQuote;
import 'editor_visual_markdown_test.dart' show plain;

void main() {
  for (final dark in [false, true]) {
    test('All app typography inherits bundled Inter, dark=$dark', () {
      final theme = FolioTheme.build(dark: dark, accentId: 'amber');
      final text = theme.textTheme;
      expect(
        [
          text.displayLarge,
          text.displayMedium,
          text.displaySmall,
          text.headlineLarge,
          text.headlineMedium,
          text.headlineSmall,
          text.titleLarge,
          text.titleMedium,
          text.titleSmall,
          text.bodyLarge,
          text.bodyMedium,
          text.bodySmall,
          text.labelLarge,
          text.labelMedium,
          text.labelSmall,
        ].every((s) => s?.fontFamily == 'MangoInter'),
        isTrue,
      );
      expect(theme.tooltipTheme.textStyle?.fontFamily, 'MangoInter');
    });
  }
  for (final phone in [false, true]) {
    testWidgets(
      'Inter applies to note title and body, phone=$phone',
      (tester) async {
        final body = plain('font-body', 'Привет 123 Hello');
        final note = Note(
          id: 'font-note',
          title: 'Новая заметка',
          blocks: [body],
        );
        final editor = await openQuote(tester, note, phone: phone);
        final title = tester.widget<EditableText>(
          find.byWidgetPredicate(
            (w) => w is EditableText && w.controller.text == note.title,
          ),
        );
        final field = tester.widget<EditableText>(
          find.byWidgetPredicate(
            (w) =>
                w is EditableText &&
                identical(w.controller, editor.controller(body)),
          ),
        );
        expect(title.style.fontFamily, 'MangoInter');
        expect(field.style.fontFamily, 'MangoInter');
        await tester.runAsync(() async {
          expect(
            (await rootBundle.load(
              'assets/editor_fonts/Inter.ttf',
            )).lengthInBytes,
            greaterThan(100000),
          );
          expect(
            (await rootBundle.load(
              'assets/editor_fonts/Inter-Italic.ttf',
            )).lengthInBytes,
            greaterThan(100000),
          );
          expect(
            await rootBundle.loadString('assets/editor_fonts/OFL.txt'),
            contains('SIL OPEN FONT LICENSE'),
          );
        });
      },
      variant: TargetPlatformVariant.only(
        phone ? TargetPlatform.android : TargetPlatform.windows,
      ),
    );
  }
}
