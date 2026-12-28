import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/voice_capture.dart';
import 'package:folio/ui/theme.dart';
import 'voice_note_test.dart' show FakeVoice;

class LevelVoice extends FakeVoice {
  double? level;
  @override
  double? get captureAmplitude => level;
}

void main() {
  testWidgets('only bounded actual samples: silence, peak, missing, reset', (
    tester,
  ) async {
    final backend = LevelVoice()..level = 0;
    var allowed = true;
    final controller = VoiceCaptureController(
      backend: backend,
      isAllowed: () => allowed,
    );
    addTearDown(controller.dispose);
    expect(await controller.start(), true);
    expect(controller.levels, [0.0]);
    expect(controller.hasSignalLevel, true);
    backend.level = .75;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.levels, [0.0, .75]);
    backend.level = 2;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.levels.last, 1.0);
    for (var i = 0; i < 10; i++) {
      backend.level = i / 10;
      await tester.pump(const Duration(milliseconds: 260));
    }
    expect(controller.levels.length, VoiceCaptureController.maxLevels);
    expect(controller.levels.last, .9);
    backend.level = null;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.hasSignalLevel, false);
    backend.level = double.nan;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.levels, isEmpty);
    backend.level = .2;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.levels, [.2]);
    allowed = false;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.levels, isEmpty);
    expect(controller.phase, VoiceCapturePhase.idle);
    allowed = true;
    expect(await controller.start(), true);
    expect(controller.hasSignalLevel, true);
    expect(await controller.finish(), isNotNull);
    expect(controller.levels, isEmpty);
    expect(await controller.start(), true);
    backend.recording = false;
    backend.ready = true;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.phase, VoiceCapturePhase.ready);
    expect(controller.levels, isEmpty);
    await controller.cancel();
  });

  for (final (dark, scale) in [(false, 1.0), (true, 2.0)]) {
    testWidgets(
      '224dp compact real wave follows custom primary dark=$dark scale=$scale',
      (tester) async {
        final backend = LevelVoice()..level = 0;
        final controller = VoiceCaptureController(
          backend: backend,
          isAllowed: () => true,
        );
        addTearDown(controller.dispose);
        final theme = ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xff3f845c),
            brightness: dark ? Brightness.dark : Brightness.light,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 224,
                  child: VoiceCapturePanel(
                    controller: controller,
                    translate: (en, _) => en,
                    onCancel: () {},
                    onStop: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        expect(await controller.start(), true);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-signal-wave')), findsOneWidget);
        final silence = tester.widget<AnimatedContainer>(
          find.byKey(const ValueKey('voice-level-0')),
        );
        expect(silence.constraints?.maxHeight, 3.0);
        expect(
          (silence.decoration as BoxDecoration).color,
          FolioTheme.accentStrokeColor(
            theme,
            theme.colorScheme.surfaceContainerHigh,
          ),
        );
        backend.level = .8;
        await tester.pump(const Duration(milliseconds: 260));
        await tester.pumpAndSettle();
        final peak = tester.widget<AnimatedContainer>(
          find.byKey(const ValueKey('voice-level-1')),
        );
        expect(peak.constraints?.maxHeight, 15.0);
        controller.lock();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          tester
              .getSize(find.byKey(const ValueKey('voice-capture-panel')))
              .width,
          lessThanOrEqualTo(224),
        );
        expect(
          tester
              .getSize(find.byKey(const ValueKey('voice-capture-panel')))
              .height,
          lessThanOrEqualTo(54),
        );
        backend.level = null;
        await tester.pump(const Duration(milliseconds: 260));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('voice-signal-wave')), findsNothing);
        expect(find.byKey(const ValueKey('voice-hold-time')), findsOneWidget);
        await controller.cancel();
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'live waveform follows six presets, Natural Tones seeds and custom HEX in both modes',
    (tester) async {
      final backend = LevelVoice()..level = .6;
      final controller = VoiceCaptureController(
        backend: backend,
        isAllowed: () => true,
      );
      addTearDown(controller.dispose);
      expect(await controller.start(locked: true), true);
      for (final dark in [false, true]) {
        for (final accent in [
          'amber',
          'sage',
          'blue',
          'plum',
          'coral',
          'slate',
          '#D0A05A',
          '#91AD83',
          '#709CAA',
          '#A08DA9',
          '#C58F73',
          '#94988D',
          '#B5228E',
        ]) {
          final theme = FolioTheme.build(dark: dark, accentId: accent);
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              themeAnimationDuration: Duration.zero,
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 224,
                    child: VoiceCapturePanel(
                      controller: controller,
                      translate: (en, _) => en,
                      onCancel: () {},
                      onStop: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final wave = tester.widget<VoiceSignalWave>(
            find.byType(VoiceSignalWave),
          );
          final expected = FolioTheme.accentStrokeColor(
            theme,
            theme.colorScheme.surfaceContainerHigh,
          );
          expect(wave.color, expected, reason: '$accent dark=$dark');
          expect(
            FolioTheme.contrastRatio(
              wave.color,
              theme.colorScheme.surfaceContainerHigh,
            ),
            greaterThanOrEqualTo(3),
          );
          expect(tester.takeException(), isNull);
        }
      }
      await controller.cancel();
      await tester.pumpAndSettle();
    },
  );
}
