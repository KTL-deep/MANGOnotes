import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:folio/ui/focus_workspace.dart';
import 'package:folio/ui/mango_outline.dart';
import 'package:folio/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Finder logo() => find.byWidgetPredicate(
  (w) => w is CustomPaint && w.painter is MangoOutlinePainter,
);

Color expectedStroke(ThemeData theme, Color background) {
  final cs = theme.colorScheme;
  if (FolioTheme.contrastRatio(cs.primary, background) >= 3) return cs.primary;
  final token = theme.textButtonTheme.style?.foregroundColor?.resolve(
    const <WidgetState>{},
  );
  if (token != null && FolioTheme.contrastRatio(token, background) >= 3)
    return token;
  if (FolioTheme.contrastRatio(cs.onSurface, background) >= 3)
    return cs.onSurface;
  return FolioTheme.contrastingOnColor(background);
}

Widget logoFixture(ThemeData theme, bool phone, GlobalKey boundary) {
  final side = phone ? 30.0 : 25.0;
  return MaterialApp(
    theme: theme,
    themeAnimationDuration: Duration.zero,
    home: Center(
      child: RepaintBoundary(
        key: boundary,
        child: SizedBox.square(
          dimension: side,
          child: FocusBrand(phone: phone),
        ),
      ),
    ),
  );
}

void main() {
  final colors = [
    ...FolioTheme.accents.map((p) => p.id),
    '#FFFFFF',
    '#000000',
    '#F7E5CB',
    '#0000FF',
    '#00FF00',
    '#FF0000',
  ];
  for (final phone in [false, true]) {
    testWidgets(
      'Outline follows every preset/custom theme and retains accessible $phone size',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final boundary = GlobalKey();
          for (final dark in [false, true]) {
            for (final color in colors) {
              final theme = FolioTheme.build(dark: dark, accentId: color);
              await tester.pumpWidget(logoFixture(theme, phone, boundary));
              await tester.pumpAndSettle();
              expect(logo(), findsOneWidget);
              expect(tester.getSize(logo()), Size.square(phone ? 30 : 25));
              final actual =
                  (tester.widget<CustomPaint>(logo()).painter
                          as MangoOutlinePainter)
                      .strokeColor;
              final background = phone
                  ? theme.colorScheme.surface
                  : theme.colorScheme.surfaceContainerLow;
              expect(
                actual,
                expectedStroke(theme, background),
                reason: '$color dark=$dark phone=$phone',
              );
              expect(
                FolioTheme.contrastRatio(actual, background),
                greaterThanOrEqualTo(3),
                reason: '$color dark=$dark phone=$phone',
              );
              expect(actual.a, 1.0);
              if (color == 'amber' && !dark) {
                expect(actual, const Color(0xff805000));
                expect(actual, isNot(theme.colorScheme.primary));
              } else {
                expect(actual, theme.colorScheme.primary);
              }
              expect(find.bySemanticsLabel('MANGOnotes'), findsOneWidget);
              expect(find.text('MANGOnotes'), findsNothing);
            }
          }
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'Transparent outline actual $phone raster has visible opaque strokes, empty interior and safe margin',
      (tester) async {
        final theme = FolioTheme.build(dark: false, accentId: 'blue');
        final boundary = GlobalKey();
        await tester.pumpWidget(logoFixture(theme, phone, boundary));
        await tester.pumpAndSettle();
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          for (final pixelRatio in [2.0, 3.0]) {
            final img = await render.toImage(pixelRatio: pixelRatio);
            final data = (await img.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final w = img.width, h = img.height;
            expect(w, (phone ? 30 : 25) * pixelRatio);
            expect(h, w);
            int alphaAt(int x, int y) => data.getUint8(4 * (y * w + x) + 3);
            // All four outer edges are transparent: no stroke clipping or fill.
            for (var x = 0; x < w; x++) {
              expect(alphaAt(x, 0), 0);
              expect(alphaAt(x, h - 1), 0);
            }
            for (var y = 0; y < h; y++) {
              expect(alphaAt(0, y), 0);
              expect(alphaAt(w - 1, y), 0);
            }
            // Body interior (SVG coordinate 96,117) and corners show through.
            expect(alphaAt((w * .50).floor(), (h * .65).floor()), 0);
            expect(alphaAt((w * .15).floor(), (h * .15).floor()), 0);
            var visible = 0, solid = 0, colorMatch = 0;
            final argb = theme.colorScheme.primary.toARGB32();
            for (var i = 0; i < w * h; i++) {
              final a = data.getUint8(4 * i + 3);
              if (a > 0) visible++;
              if (a >= 250) {
                solid++;
                final r = data.getUint8(4 * i),
                    g = data.getUint8(4 * i + 1),
                    b = data.getUint8(4 * i + 2);
                if ((r - ((argb >> 16) & 255)).abs() <= 2 &&
                    (g - ((argb >> 8) & 255)).abs() <= 2 &&
                    (b - (argb & 255)).abs() <= 2)
                  colorMatch++;
              }
            }
            expect(visible, greaterThan(w * h * .025));
            expect(visible, lessThan(w * h * .45));
            expect(solid, greaterThan(10));
            expect(colorMatch, greaterThanOrEqualTo((solid * .90).floor()));
            img.dispose();
          }
        });
      },
    );
  }

  testWidgets('Actual logo preview capture (optional file)', (tester) async {
    final key = GlobalKey();
    final capture = Platform.environment['MANGO_LOGO_CAPTURE'] == '1';
    // Flutter test uses the square-glyph Ahem font unless a real local
    // font is loaded; the optional synthetic image remains legible.
    bool previewFont = false;
    if (capture && Platform.isWindows) {
      final winFont = File(r'C:\Windows\Fonts\segoeui.ttf');
      if (await tester.runAsync(winFont.exists) == true) {
        final bytes = await tester.runAsync(winFont.readAsBytes);
        final loader = FontLoader('MangoPreviewUI')
          ..addFont(Future.value(ByteData.sublistView(bytes!)));
        await loader.load();
        previewFont = true;
      }
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: key,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final dark in [false, true])
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final accent in [
                        'amber',
                        'blue',
                        '#000000',
                        '#FFFFFF',
                      ])
                        Theme(
                          data: FolioTheme.build(dark: dark, accentId: accent),
                          child: Builder(
                            builder: (context) {
                              final theme = Theme.of(context);
                              return Container(
                                width: 110,
                                height: 90,
                                color: theme.colorScheme.surface,
                                padding: const EdgeInsets.all(8),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const SizedBox.square(
                                      dimension: 30,
                                      child: FocusBrand(phone: true),
                                    ),
                                    const SizedBox(height: 8),
                                    if (previewFont)
                                      Text(
                                        accent,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontFamily: 'MangoPreviewUI',
                                          decoration: TextDecoration.none,
                                          fontWeight: FontWeight.normal,
                                          color: theme.colorScheme.onSurface,
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final dark in [false, true])
                      Theme(
                        data: FolioTheme.build(dark: dark, accentId: 'amber'),
                        child: Builder(
                          builder: (context) {
                            final cs = Theme.of(context).colorScheme;
                            return Container(
                              width: 220,
                              height: 45,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerLow,
                                border: Border(
                                  bottom: BorderSide(color: cs.outlineVariant),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const SizedBox.square(
                                    dimension: 25,
                                    child: FocusBrand(),
                                  ),
                                  const Spacer(),
                                  for (var i = 0; i < 3; i++)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 3),
                                      child: Container(
                                        width: 3,
                                        height: 3,
                                        decoration: BoxDecoration(
                                          color: cs.onSurfaceVariant,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(logo(), findsNWidgets(10));
    expect(tester.takeException(), isNull);
    if (capture) {
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = await boundary.toImage(pixelRatio: 3);
        final data = (await img.toByteData(format: ui.ImageByteFormat.png))!;
        final file = File('build/logo-qa-preview.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
        img.dispose();
      });
    }
  });
}
