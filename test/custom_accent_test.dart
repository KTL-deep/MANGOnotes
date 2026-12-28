import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/accent_color.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/ui/theme.dart';
import 'package:folio/ui/mango_outline.dart';

class _Library extends Library {
  int customWrites = 0;
  @override
  Future<void> setCustomAccent(String raw) async {
    customWrites++;
    accent = customAccentHex = AccentHex.normalize(raw)!;
    notifyListeners();
  }

  @override
  Future<void> preference(String key, String value) async {
    switch (key) {
      case 'accent':
        accent = value;
      case 'theme':
        theme = value;
    }
    notifyListeners();
  }
}

Finder key(String name) => find.byKey(ValueKey(name));
Color settingsLogoStroke(WidgetTester tester) {
  final paint = find.descendant(
    of: key('settings-dialog'),
    matching: find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is MangoOutlinePainter,
    ),
  );
  return (tester.widget<CustomPaint>(paint).painter as MangoOutlinePainter)
      .strokeColor;
}

Future<void> tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Color swatch(WidgetTester tester, String name) =>
    (tester.widget<Container>(key(name)).decoration as BoxDecoration).color!;

void main() {
  test('HEX input is opaque, normalized, and rejects invalid values', () {
    expect(AccentHex.normalize('  aBcD01  '), '#ABCD01');
    expect(AccentHex.normalize('#abcdef'), '#ABCDEF');
    expect(AccentHex.argb('#000000'), 0xff000000);
    expect(AccentHex.argb('ffffff'), 0xffffffff);
    expect(AccentHex.fromArgb(0xff00aabb), '#00AABB');
    for (final invalid in [
      '',
      '#',
      '#123',
      '#12345678',
      '##123456',
      '#12345Z',
      '0x123456',
      '12 3456',
    ]) {
      expect(AccentHex.normalize(invalid), isNull, reason: invalid);
    }
  });

  test(
    'custom colors preserve raw swatch and contrast on all existing surfaces',
    () {
      final presets = FolioTheme.accents;
      expect(AccentHex.presetIds, presets.map((p) => p.id).toSet());
      for (final hex in [
        '#000000',
        '#FFFFFF',
        '#FFFF00',
        '#00FFFF',
        '#E7E9E1',
        '#393A35',
        '#FF0000',
        '#00FF00',
        '#0000FF',
        '#8D52A6',
        '#808080',
        '#010101',
        '#FDFDFD',
      ]) {
        final accent = FolioTheme.resolveAccent(hex);
        expect(accent.seed.toARGB32(), AccentHex.argb(hex));
        for (final dark in [false, true]) {
          final theme = FolioTheme.build(dark: dark, accentId: hex);
          final cs = theme.colorScheme;
          expect(cs.primary, dark ? accent.darkPrimary : accent.lightPrimary);
          for (final surface in [
            cs.surface,
            cs.surfaceContainerLow,
            cs.surfaceContainer,
            cs.surfaceContainerHigh,
            cs.surfaceContainerHighest,
            cs.surfaceContainerLowest,
          ]) {
            expect(
              FolioTheme.contrastRatio(cs.primary, surface),
              greaterThanOrEqualTo(4.5 - 1e-8),
              reason: '$hex dark=$dark surface=$surface',
            );
          }
          expect(
            FolioTheme.contrastRatio(cs.primary, cs.onPrimary),
            greaterThanOrEqualTo(4.5 - 1e-8),
          );
          expect(
            FolioTheme.contrastRatio(
              accent.seed,
              FolioTheme.contrastingOnColor(accent.seed),
            ),
            greaterThanOrEqualTo(4.5 - 1e-8),
          );
        }
      }
      for (final preset in presets) {
        expect(FolioTheme.resolveAccent(preset.id), same(preset));
      }
      expect(FolioTheme.resolveAccent('unknown').id, 'amber');
    },
  );

  for (final (width, scale, menu) in [
    (1280.0, 1.0, 'workspace-more-menu'),
    (360.0, 1.0, 'folders-more-menu'),
    (320.0, 2.0, 'folders-more-menu'),
  ]) {
    testWidgets(
      'Real settings custom color confirm/cancel/presets, $width px at $scale',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 850);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final lib = _Library()..language = 'ru';
        addTearDown(lib.dispose);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        await tap(tester, key(menu));
        await tap(tester, find.text('Настройки').first);
        expect(key('settings-dialog'), findsOneWidget);
        final amberStroke = settingsLogoStroke(tester);
        expect(amberStroke, const Color(0xff805000));
        await tap(tester, key('accent-custom'));
        expect(key('custom-accent-dialog'), findsOneWidget);
        await tester.enterText(key('custom-accent-input'), 'bad');
        await tester.pumpAndSettle();
        expect(
          tester.widget<FilledButton>(key('custom-accent-confirm')).onPressed,
          isNull,
        );
        expect(find.text('Неверный HEX'), findsOneWidget);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(key('custom-accent-dialog'), findsOneWidget);
        expect(lib.customWrites, 0);
        await tester.enterText(key('custom-accent-input'), 'abcdef');
        await tester.pumpAndSettle();
        expect(
          swatch(tester, 'custom-accent-preview'),
          const Color(0xffabcdef),
        );
        await tap(tester, key('custom-accent-cancel'));
        expect(lib.accent, 'amber');
        expect(lib.customAccentHex, isNull);
        expect(lib.customWrites, 0);
        await tap(tester, key('accent-custom'));
        await tester.enterText(key('custom-accent-input'), '#0033ff');
        await tester.pumpAndSettle();
        await tap(tester, key('custom-accent-confirm'));
        expect(lib.accent, '#0033FF');
        expect(lib.customAccentHex, '#0033FF');
        expect(lib.customWrites, 1);
        expect(
          Theme.of(tester.element(key('settings-dialog'))).colorScheme.primary,
          FolioTheme.resolveAccent('#0033FF').lightPrimary,
        );
        expect(
          settingsLogoStroke(tester),
          FolioTheme.resolveAccent('#0033FF').lightPrimary,
        );
        expect(settingsLogoStroke(tester), isNot(amberStroke));
        expect(swatch(tester, 'accent-custom-swatch'), const Color(0xff0033ff));
        await tap(tester, find.text('Тёмная').first);
        expect(lib.theme, 'dark');
        expect(
          Theme.of(tester.element(key('settings-dialog'))).colorScheme.primary,
          FolioTheme.resolveAccent('#0033FF').darkPrimary,
        );
        expect(
          settingsLogoStroke(tester),
          FolioTheme.resolveAccent('#0033FF').darkPrimary,
        );
        await tap(tester, key('accent-blue'));
        expect(lib.accent, 'blue');
        expect(
          settingsLogoStroke(tester),
          FolioTheme.resolveAccent('blue').darkPrimary,
        );
        expect(lib.customAccentHex, '#0033FF');
        expect(swatch(tester, 'accent-custom-swatch'), const Color(0xff0033ff));
        await tap(tester, key('accent-custom'));
        expect(
          tester.widget<TextField>(key('custom-accent-input')).controller!.text,
          '#0033FF',
        );
        await tap(tester, key('custom-accent-confirm'));
        expect(lib.accent, '#0033FF');
        expect(lib.theme, 'dark');
        expect(lib.customWrites, 2);
        expect(
          settingsLogoStroke(tester),
          FolioTheme.resolveAccent('#0033FF').darkPrimary,
        );
        Navigator.of(tester.element(key('settings-dialog'))).pop();
        await tester.pumpAndSettle();
        expect(key('settings-dialog'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
