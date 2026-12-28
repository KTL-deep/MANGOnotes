import 'dart:io';
import 'dart:ui' as ui;
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const screenshotText = 'Тест оформления MANGOnotes';
const richText =
    'Тест оформления MANGOnotes, длинный заголовок с буквами ф и g и смешанным текстом';

Map<String, dynamic> richBlock(String id, String text, String style) => {
  'id': id,
  'type': 'text',
  'text': text,
  'marks': [
    {'a': 0, 'b': text.length, 's': style},
  ],
};

Future<void> loadSegoe(WidgetTester tester) async {
  if (!Platform.isWindows) return;
  final file = File(r'C:\Windows\Fonts\segoeui.ttf');
  if (await tester.runAsync(file.exists) != true) return;
  final bytes = await tester.runAsync(file.readAsBytes);
  final font = FontLoader('Segoe UI')
    ..addFont(Future.value(ByteData.sublistView(bytes!)));
  await font.load();
}

Future<NoteEditorState> openFixture(
  WidgetTester tester,
  Note note,
  GlobalKey boundary, {
  required double width,
  required double scale,
  bool dark = true,
  String accent = 'blue',
  TargetPlatform platform = TargetPlatform.android,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final lib = Library()
    ..language = 'ru'
    ..autoCorrect = false;
  addTearDown(lib.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: FolioTheme.build(
        dark: dark,
        accentId: accent,
      ).copyWith(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: RepaintBoundary(
          key: boundary,
          child: NoteEditor(note: note, lib: lib, changed: () {}),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.state<NoteEditorState>(find.byType(NoteEditor));
}

Finder field(TextEditingController c) =>
    find.byWidgetPredicate((w) => w is TextField && w.controller == c);
RenderEditable renderOf(WidgetTester tester, Finder f) => tester
    .state<EditableTextState>(
      find.descendant(of: f, matching: find.byType(EditableText)),
    )
    .renderEditable;

Future<void> capture(WidgetTester tester, GlobalKey key, String phase) async {
  if (Platform.environment['MANGO_TITLE_CAPTURE'] != phase) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 2);
    final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!;
    final file = File('build/title-line-height-$phase.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      flush: true,
    );
    img.dispose();
  });
}

/// Group real glyph selection boxes into visual lines, not hard line breaks.
/// Ensure the largest glyph boxes on each adjacent line do not touch.
int verifyLines(
  WidgetTester tester,
  Finder f,
  String value,
  double scale,
  String label, {
  required double fontSize,
}) {
  final render = renderOf(tester, f);
  final rows = <double, Rect>{};
  for (var i = 0; i < value.length; i++) {
    if (value[i].trim().isEmpty) continue;
    final boxes = render.getBoxesForSelection(
      TextSelection(baseOffset: i, extentOffset: i + 1),
    );
    for (final box in boxes) {
      final caret = render.getLocalRectForCaret(TextPosition(offset: i)).top;
      final key = (caret * 100).round() / 100;
      final rect = box.toRect();
      rows[key] = rows[key]?.expandToInclude(rect) ?? rect;
    }
  }
  final order = rows.keys.toList()..sort();
  final metrics = [for (final y in order) rows[y]!];
  final gaps = [
    for (var i = 1; i < metrics.length; i++)
      metrics[i].top - metrics[i - 1].bottom,
  ];
  // Flutter selection boxes include line leading, so edges can meet (or be
  // subpixel-adjacent after rounding) even when real glyph ink is separated.
  // Actual caret-line advance must scale with the marked font, not base 17sp.
  print(
    'LINE_METRICS $label scale=$scale rows='
    '${metrics.map((r) => [r.top, r.bottom]).toList()} caret=$order gaps=$gaps',
  );
  expect(
    metrics.length,
    greaterThanOrEqualTo(2),
    reason: '$label must wrap visually',
  );
  final advances = [
    for (var i = 1; i < order.length; i++) order[i] - order[i - 1],
  ];
  expect(
    advances,
    everyElement(greaterThanOrEqualTo(1.10 * fontSize * scale - 1)),
    reason:
        '$label advance must honor actual $fontSize sp glyphs, rounding <=1dp',
  );
  expect(
    advances,
    everyElement(lessThanOrEqualTo(1.23 * fontSize * scale + 1)),
    reason: '$label keeps a compact line rhythm for its marked font',
  );
  expect(
    gaps,
    everyElement(greaterThanOrEqualTo(-1.0)),
    reason:
        '$label selection line boxes cannot overlap beyond rounding tolerance',
  );
  return metrics.length;
}

/// Pixel-level measurement of the actual rendered H1, separate from the
/// selection boxes which include leading. The approved Cyrillic/Latin text
/// has no independent dotted glyph components, so ink runs are visual lines.
Future<void> verifyInkGap(
  WidgetTester tester,
  GlobalKey boundaryKey,
  Finder f, {
  required int expectedRows,
}) async {
  final origin = tester.getTopLeft(find.byKey(boundaryKey));
  final rect = tester.getRect(f).shift(-origin);
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final img = await boundary.toImage(pixelRatio: 2);
    final data = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final x0 = (rect.left * 2).floor().clamp(0, img.width - 1);
    final x1 = (rect.right * 2).ceil().clamp(0, img.width);
    final y0 = (rect.top * 2).floor().clamp(0, img.height - 1);
    final y1 = (rect.bottom * 2).ceil().clamp(0, img.height);
    final runs = <({int start, int end})>[];
    int? start;
    for (var y = y0; y < y1; y++) {
      var ink = 0;
      for (var x = x0; x < x1; x++) {
        final p = 4 * (y * img.width + x);
        if (data.getUint8(p + 3) > 200 &&
            data.getUint8(p) > 180 &&
            data.getUint8(p + 1) > 180 &&
            data.getUint8(p + 2) > 180)
          ink++;
      }
      if (ink >= 2) {
        start ??= y;
      } else if (start != null) {
        runs.add((start: start, end: y - 1));
        start = null;
      }
    }
    if (start != null) runs.add((start: start, end: y1 - 1));
    img.dispose();
    // Require two substantial glyph-ink bands, not isolated tiny marks.
    final actual = runs.where((r) => r.end - r.start + 1 >= 8).toList();
    // Font and fallback metrics determine the number of wrapped lines. The
    // independent caret/layout check already verifies that every line has a
    // compact advance; here, ensure every expected line has separated ink.
    expect(expectedRows, greaterThanOrEqualTo(2));
    expect(
      actual,
      hasLength(expectedRows),
      reason: 'discrete H1 ink bands: $runs',
    );
    final gaps = [
      for (var i = 1; i < actual.length; i++)
        actual[i].start - actual[i - 1].end - 1,
    ];
    print('H1 actual ink gaps at 2x: $gaps px, bands=$actual, field=$y0..$y1');
    expect(
      gaps,
      everyElement(greaterThanOrEqualTo(4)),
      reason: 'every pair of visible text lines must be separated',
    );
    expect(
      actual.first.start,
      greaterThan(y0),
      reason: 'first glyph line is not clipped at top',
    );
    expect(
      actual.last.end,
      lessThan(y1 - 1),
      reason: 'last glyph line is not clipped at bottom',
    );
  });
}

void main() {
  testWidgets('Narrow H1 screenshot text keeps visual line separation', (
    tester,
  ) async {
    await loadSegoe(tester);
    final note = Note(
      id: 'wrapped-h1',
      title: 'Пример',
      blocks: [richBlock('h1', screenshotText, 'title')],
    );
    final key = GlobalKey();
    final editor = await openFixture(tester, note, key, width: 320, scale: 1);
    // Capture before the failing assertion; source can be compared after fix.
    await capture(tester, key, 'before');
    await capture(tester, key, 'after');
    final rows = verifyLines(
      tester,
      field(editor.controller(note.blocks.single)),
      screenshotText,
      1,
      'H1 screenshot',
      fontSize: 28,
    );
    await verifyInkGap(
      tester,
      key,
      field(editor.controller(note.blocks.single)),
      expectedRows: rows,
    );
  });

  for (final width in [320.0, 390.0, 760.0]) {
    for (final scale in [1.0, 1.3, 1.5, 2.0]) {
      for (final style in [
        'title',
        'heading',
        'subheading',
        'size:28',
        'size:32',
        'note-title',
      ]) {
        testWidgets(
          'Wrapped $style has safe line geometry at $width x $scale',
          (tester) async {
            await loadSegoe(tester);
            final desktop = width >= 700;
            final sample = desktop ? '$richText $richText' : richText;
            final note = Note(
              id: 'wrapped-$style',
              title: style == 'note-title' ? sample : 'Пример',
              blocks: [
                if (style == 'note-title')
                  {
                    'id': 'body',
                    'type': 'text',
                    'text': 'body',
                    'marks': <dynamic>[],
                  }
                else
                  richBlock('rich', sample, style),
              ],
            );
            final key = GlobalKey();
            final editor = await openFixture(
              tester,
              note,
              key,
              width: width,
              scale: scale,
              platform: desktop
                  ? TargetPlatform.windows
                  : TargetPlatform.android,
            );
            final controller = style == 'note-title'
                ? editor.title
                : editor.controller(note.blocks.single);
            verifyLines(
              tester,
              field(controller),
              sample,
              scale,
              '$style width=$width',
              fontSize: switch (style) {
                'title' => 28,
                'heading' => 24,
                'subheading' => 20,
                'size:28' => 28,
                'size:32' => 32,
                _ => desktop ? 40 : 30,
              },
            );
            expect(note.title, style == 'note-title' ? sample : 'Пример');
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final dark in [false, true]) {
    testWidgets(
      'Quote follows live preset/custom accents and neutral text; dark=$dark',
      (tester) async {
        final quote = {
          'id': 'quote',
          'type': 'text',
          'text': 'Цитата',
          'marks': <dynamic>[],
          'quote': true,
        };
        final plain = {
          'id': 'body',
          'type': 'text',
          'text': 'Обычный текст',
          'marks': <dynamic>[],
        };
        final note = Note(
          id: 'quote-accent',
          title: 'Пример',
          blocks: [plain, quote],
        );
        final lib = Library()
          ..language = 'ru'
          ..autoCorrect = false;
        addTearDown(lib.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 900);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        Color? previousBorder;
        for (final accent in [
          'amber',
          'blue',
          '#000000',
          '#FFFFFF',
          '#F7E5CB',
          '#0000FF',
        ]) {
          final theme = FolioTheme.build(dark: dark, accentId: accent);
          final cs = theme.colorScheme;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme.copyWith(platform: TargetPlatform.android),
              themeAnimationDuration: Duration.zero,
              home: Scaffold(
                body: NoteEditor(note: note, lib: lib, changed: () {}),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final editor = tester.state<NoteEditorState>(find.byType(NoteEditor));
          final q = find.byKey(const ValueKey('quote-quote'));
          final deco = tester.widget<Container>(q).decoration! as BoxDecoration;
          final tint = cs.primary.withValues(alpha: dark ? .14 : .09);
          final effective = Color.alphaBlend(tint, cs.surface);
          final border = (deco.border! as Border).left;
          expect(deco.color, tint, reason: '$accent quote background');
          expect(border.width, 4);
          expect(border.color, FolioTheme.accentStrokeColor(theme, effective));
          expect(
            FolioTheme.contrastRatio(border.color, effective),
            greaterThanOrEqualTo(3),
          );
          if (accent == 'blue') expect(border.color, isNot(previousBorder));
          previousBorder = border.color;
          expect(
            tester
                .widget<TextField>(field(editor.controller(plain)))
                .style!
                .color,
            cs.onSurface,
          );
          expect(
            tester
                .widget<TextField>(field(editor.controller(quote)))
                .style!
                .color,
            cs.onSurface.withValues(alpha: .88),
          );
          expect(
            FolioTheme.contrastRatio(
              Color.alphaBlend(cs.onSurface.withValues(alpha: .88), effective),
              effective,
            ),
            greaterThanOrEqualTo(4.5),
          );
          expect(note.blocks[1]['text'], 'Цитата');
          expect(note.blocks[1]['marks'], isEmpty);
        }
      },
    );
  }
}
