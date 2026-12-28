import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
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

  test('Natural tones retain exact approved swatches and accessible theme tokens', () {
    // Approved comparison image order: Mango, Sage, Blue, Lavender, Coral, Graphite.
    const expected = [
      ('amber', 0xffd0a05a, 0xff7d6036, 0xffd0a05a),
      ('sage', 0xff91ad83, 0xff5a6b51, 0xff92ae84),
      ('blue', 0xff709caa, 0xff4c6a74, 0xff87acb8),
      ('plum', 0xffa08da9, 0xff6e6175, 0xffb0a0b8),
      ('coral', 0xffc58f73, 0xff825e4c, 0xffcb9b82),
      ('slate', 0xff94988d, 0xff656760, 0xffa4a79e),
    ];
    expect(FolioTheme.accents.map((a) => a.id), expected.map((a) => a.$1));
    expect(AccentHex.presetIds, expected.map((a) => a.$1).toSet());
    for (final (id, seed, light, darkToken) in expected) {
      final accent = FolioTheme.resolveAccent(id);
      expect(accent.seed, Color(seed));
      expect(accent.lightPrimary, Color(light));
      expect(accent.darkPrimary, Color(darkToken));
      final seedOn = FolioTheme.contrastingOnColor(accent.seed);
      expect(FolioTheme.contrastRatio(seedOn, accent.seed), greaterThanOrEqualTo(4.5));
      for (final dark in [false, true]) {
        final theme = FolioTheme.build(dark: dark, accentId: id);
        final cs = theme.colorScheme;
        expect(cs.primary, Color(dark ? darkToken : light));
        expect(cs.onPrimary, dark ? Colors.black : Colors.white);
        expect(FolioTheme.contrastRatio(cs.primary, cs.onPrimary), greaterThanOrEqualTo(4.5));
        for (final surface in [cs.surface, cs.surfaceContainerLowest, cs.surfaceContainerLow,
            cs.surfaceContainer, cs.surfaceContainerHigh, cs.surfaceContainerHighest]) {
          expect(FolioTheme.contrastRatio(cs.primary, surface), greaterThanOrEqualTo(4.65 - .01),
              reason: '$id dark=$dark surface=$surface');
          expect(FolioTheme.accentStrokeColor(theme, surface), cs.primary);
        }
        expect(theme.textButtonTheme.style!.foregroundColor!.resolve({}), cs.primary);
        expect(theme.outlinedButtonTheme.style!.foregroundColor!.resolve({}), cs.primary);
        expect(cs.surfaceTint, Colors.transparent);
      }
    }
  });

  for (final width in [320.0, 360.0, 390.0, 430.0]) {
    for (final scale in [1.0, 1.3, 1.5, 2.0]) {
      testWidgets('One entire Android palette row $width dp / text $scale', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 850);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final lib = _Library()
          ..language = 'en'
          ..customAccentHex = '#ABCDEF';
        addTearDown(lib.dispose);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        await tap(tester, key('folders-more-menu'));
        await tap(tester, find.text('Settings').first);
        final row = key('accent-color-row');
        final buttons = [
          for (final option in FolioTheme.accents) key('accent-' + option.id),
          key('accent-custom'),
        ];
        for (final dark in [false, true]) {
          await lib.preference('theme', dark ? 'dark' : 'light');
          await tester.pumpAndSettle();
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          final bounds = tester.getRect(row);
          expect(bounds.left, greaterThanOrEqualTo(0));
          expect(bounds.right, lessThanOrEqualTo(width));
          final rects = buttons.map(tester.getRect).toList();
          for (var i = 0; i < buttons.length; i++) {
            final rect = rects[i];
            expect(rect.top, closeTo(rects.first.top, .01));
            expect(rect.bottom, closeTo(rects.first.bottom, .01));
            expect(rect.left, greaterThanOrEqualTo(bounds.left - .01));
            expect(rect.right, lessThanOrEqualTo(bounds.right + .01));
            expect(rect.height, 48);
            expect(rect.width, greaterThanOrEqualTo(40));
            expect(buttons[i].hitTestable(), findsOneWidget);
            if (i > 0) {
              expect(rect.left, greaterThanOrEqualTo(rects[i - 1].right - .01));
            }
            final tip = find.ancestor(
              of: buttons[i],
              matching: find.byType(Tooltip),
            );
            expect(tip, findsOneWidget);
            final semantic = find.ancestor(
              of: buttons[i],
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.button == true,
              ),
            );
            expect(semantic, findsOneWidget);
            expect(
              tester.widget<Semantics>(semantic).properties.label,
              isNotEmpty,
            );
          }
          // No horizontal scrolling or per-option ensureVisible is used.
          for (var i = 0; i < 6; i++) {
            await tester.tap(buttons[i]);
            await tester.pumpAndSettle();
            expect(lib.accent, FolioTheme.accents[i].id);
            final semantic = find.ancestor(
              of: buttons[i],
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.selected == true,
              ),
            );
            expect(semantic, findsOneWidget);
            expect(
              swatch(tester, 'accent-custom-swatch'),
              const Color(0xffabcdef),
            );
          }
          await tester.tap(buttons.last);
          await tester.pumpAndSettle();
          expect(key('custom-accent-dialog'), findsOneWidget);
          await tap(tester, key('custom-accent-confirm'));
          expect(lib.accent, '#ABCDEF');
          expect(tester.takeException(), isNull);
        }
        Navigator.of(tester.element(key('settings-dialog'))).pop();
        await tester.pumpAndSettle();
        expect(key('settings-dialog'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }

  for (final (width, scale, menu) in [
    (1280.0, 1.0, 'workspace-more-menu'),
    (360.0, 1.0, 'folders-more-menu'),
    (320.0, 2.0, 'folders-more-menu'),
  ]) {
    testWidgets('Natural tone selector exact seeds and action colors $width / $scale', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 850);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final lib = _Library()..language = 'ru'..customAccentHex = '#ABCDEF';
      addTearDown(lib.dispose);
      await tester.pumpWidget(app.Folio(lib: lib));
      await tester.pumpAndSettle();
      await tap(tester, key(menu));
      await tap(tester, find.text('Настройки').first);
      expect(key('settings-dialog'), findsOneWidget);
      for (final dark in [false, true]) {
        await lib.preference('theme', dark ? 'dark' : 'light');
        await tester.pumpAndSettle();
        for (final preset in FolioTheme.accents) {
          final option = key('accent-${preset.id}');
          expect(option, findsOneWidget);
          await tap(tester, option);
          final outer = find.descendant(of: option,
              matching: find.byWidgetPredicate((w) => w is Container &&
                  w.decoration is BoxDecoration &&
                  (w.decoration as BoxDecoration).shape == BoxShape.circle));
          expect(outer, findsOneWidget);
          expect((tester.widget<Container>(outer).decoration as BoxDecoration).color, preset.seed);
          final check = find.descendant(of: option, matching: find.byIcon(Icons.check));
          expect(check, findsOneWidget);
          expect(tester.widget<Icon>(check).color, FolioTheme.contrastingOnColor(preset.seed));
          expect(lib.accent, preset.id);
          expect(Theme.of(tester.element(key('settings-dialog'))).colorScheme.primary,
              dark ? preset.darkPrimary : preset.lightPrimary);
          expect(settingsLogoStroke(tester), dark ? preset.darkPrimary : preset.lightPrimary);
          expect(lib.customAccentHex, '#ABCDEF');
          expect(swatch(tester, 'accent-custom-swatch'), const Color(0xffabcdef));
        }
      }
      expect(key('accent-custom'), findsOneWidget);
      Navigator.of(tester.element(key('settings-dialog'))).pop();
      await tester.pumpAndSettle();
      expect(key('settings-dialog'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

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
        expect(amberStroke, const Color(0xff7d6036));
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
