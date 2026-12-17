import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/tag_pill.dart';

void main() {
  test('Eight stable, legible tag tones for light and Graphite', () {
    final bases = <int>{};
    final darks = <int>{};
    for (var i = 0; i < 64; i++) {
      final light = TagColors.forTag('#$i', dark: false);
      final dark = TagColors.forTag('#$i', dark: true);
      bases.add(light.dot.toARGB32());
      darks.add(dark.dot.toARGB32());
      for (final tone in [light, dark]) {
        final l = tone.label.computeLuminance() + .05;
        final b = tone.background.computeLuminance() + .05;
        expect(l > b ? l / b : b / l, greaterThanOrEqualTo(4.5));
      }
    }
    expect(bases, {
      0xffb87a13,
      0xffcb6553,
      0xff668e62,
      0xff368985,
      0xff5278b9,
      0xff8468b4,
      0xffb26390,
      0xff737e8c,
    });
    expect(darks, {
      0xfff3c36a,
      0xffffada0,
      0xffb6dbaa,
      0xff9bdad2,
      0xffa8c6fb,
      0xffceb7f5,
      0xfff3afd4,
      0xffbcc7d5,
    });
    expect(
      TagColors.forTag('  #ПроЕкт ', dark: true),
      TagColors.forTag('проект', dark: true),
    );
  });

  for (final dark in [false, true]) {
    testWidgets('Tag dot, label, selection and removal (dark: $dark)', (
      tester,
    ) async {
      const tag = '#архитектура';
      final colors = TagColors.forTag(tag, dark: dark);
      var tapped = false;
      var removed = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 106,
                child: TagPill(
                  tag: tag,
                  selected: true,
                  onTap: () => tapped = true,
                  onRemove: () => removed = true,
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final text = find.text('архитектура');
      expect(tester.widget<Text>(text).style!.color, colors.label);
      expect(tester.widget<Text>(text).overflow, TextOverflow.ellipsis);
      final decorations = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(TagPill),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((widget) => widget.decoration)
          .whereType<BoxDecoration>();
      expect(
        decorations.any(
          (box) => box.shape == BoxShape.circle && box.color == colors.dot,
        ),
        isTrue,
      );
      final body = decorations.singleWhere(
        (box) => box.color == colors.background,
      );
      expect((body.border! as Border).top.color, colors.dot);
      await tester.tap(text);
      expect(tapped, isTrue);
      expect(removed, isFalse);
      tapped = false;
      await tester.tap(find.byIcon(Icons.close));
      expect(removed, isTrue);
      expect(tapped, isFalse);
    });
  }
}
