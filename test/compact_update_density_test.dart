import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/automatic_update_controller.dart';
import 'package:folio/ui/compact_settings_switch.dart';
import 'package:folio/ui/release_update_widgets.dart';
import 'package:folio/ui/theme.dart';
import 'automatic_update_settings_test.dart'
    show FakeAutomatic, controller, key, latest;
import 'release_update_checker_test.dart' show Fixture;

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      'Update controls match compact settings and wrap at 320dp / 200% $platform',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final b = FakeAutomatic()
          ..capability = platform == TargetPlatform.android
              ? AutomaticUpdateKind.androidArm64
              : AutomaticUpdateKind.windowsSetup;
        b.pending = Completer<bool>();
        final c = controller(b, {});
        final f = Fixture();
        final checker = f.checker();
        addTearDown(c.dispose);
        addTearDown(checker.dispose);
        await c.start();
        await checker.start();
        c.observeRelease(latest());
        final theme = FolioTheme.build(
          dark: true,
          accentId: 'amber',
        ).copyWith(platform: platform);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(
                ctx,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    CompactSettingsSwitch(
                      key: const ValueKey('reference'),
                      title: const Text('Reference'),
                      value: true,
                      onChanged: (_) {},
                    ),
                    ReleaseUpdateSettings(
                      checker: checker,
                      automatic: c,
                      translate: (_, ru) => ru,
                      openRelease: (_) async {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Finder scale(String k) =>
            find.descendant(of: key(k), matching: find.byType(Transform));
        final ref = scale('reference');
        expect(ref, findsOneWidget);
        for (final k in [
          'release-update-automatic',
          'release-auto-install-toggle',
        ]) {
          expect(key(k), findsOneWidget);
          expect(
            tester.widget<CompactSettingsSwitch>(key(k)),
            isA<CompactSettingsSwitch>(),
          );
          expect(
            tester.widget<Transform>(scale(k)).transform,
            tester.widget<Transform>(ref).transform,
          );
          expect(
            tester.getSize(key(k)).height,
            greaterThanOrEqualTo(platform == TargetPlatform.android ? 48 : 36),
          );
        }
        expect(
          tester
              .widget<CompactSettingsSwitch>(key('release-auto-install-toggle'))
              .value,
          isFalse,
        );
        expect(b.prepares, 0);
        await tester.ensureVisible(key('release-auto-install-toggle'));
        await tester.tap(key('release-auto-install-toggle'));
        await tester.pump();
        expect(c.phase, AutomaticUpdatePhase.downloading);
        expect(key('release-auto-progress'), findsOneWidget);
        expect(key('release-auto-cancel'), findsOneWidget);
        expect(b.installs, 0);
        b.pending!.complete(true);
        await tester.pumpAndSettle();
        expect(c.phase, AutomaticUpdatePhase.ready);
        expect(b.installs, 0);
        expect(key('release-auto-progress'), findsNothing);
        if (platform == TargetPlatform.android) {
          b.installResult = AutomaticInstallResult.permissionRequired;
          await tester.ensureVisible(key('release-auto-install'));
          await tester.tap(key('release-auto-install'));
          await tester.pumpAndSettle();
          expect(key('release-auto-install-settings'), findsOneWidget);
          expect(b.installs, 1);
          await tester.ensureVisible(key('release-auto-install-settings'));
          await tester.tap(key('release-auto-install-settings'));
          await tester.pumpAndSettle();
          expect(b.settings, 1);
          expect(b.installs, 1);
        } else {
          expect(c.allowAutomaticInstallOnExit, isTrue);
          expect(key('release-auto-install'), findsNothing);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        f.assertClosed();
      },
    );
  }
  testWidgets(
    'Failure has retry and one official release action even after a manual check',
    (tester) async {
      final b = FakeAutomatic()..reject = true;
      final c = controller(b, {AutomaticUpdateController.enabledKey: 'true'});
      final f = Fixture();
      final checker = f.checker();
      final opened = <String>[];
      await c.start();
      await checker.start();
      c.observeRelease(latest());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReleaseUpdateSettings(
              checker: checker,
              automatic: c,
              translate: (en, _) => en,
              openRelease: (r) async {
                opened.add(r.url.toString());
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(c.phase, AutomaticUpdatePhase.failed);
      expect(key('release-auto-retry'), findsOneWidget);
      expect(key('release-auto-fallback'), findsOneWidget);
      await tester.tap(key('release-update-check'));
      await tester.pumpAndSettle();
      expect(key('release-auto-fallback'), findsNothing);
      expect(key('release-update-manual-open'), findsOneWidget);
      expect(find.text('View official release'), findsOneWidget);
      await tester.tap(key('release-update-manual-open'));
      await tester.pumpAndSettle();
      expect(opened, [latest().url.toString()]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      checker.dispose();
      f.assertClosed();
    },
  );
  final captureDir = Platform.environment['MANGO_UPDATE_CAPTURE_DIR'];
  testWidgets(
    'Capture actual compact update settings using synthetic backend',
    (tester) async {
      final loader = FontLoader('MangoCapture');
      for (final file in ['segoeui.ttf', 'segoeuib.ttf'])
        loader.addFont(
          Future.value(
            ByteData.sublistView(
              File('C:/Windows/Fonts/$file').readAsBytesSync(),
            ),
          ),
        );
      await loader.load();
      final icons = FontLoader('MaterialIcons');
      icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
      for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
        final width = platform == TargetPlatform.android ? 390.0 : 480.0;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 420);
        final b = FakeAutomatic()
          ..capability = platform == TargetPlatform.android
              ? AutomaticUpdateKind.androidArm64
              : AutomaticUpdateKind.windowsSetup;
        final c = controller(b, {});
        final f = Fixture();
        final checker = f.checker();
        await c.start();
        await checker.start();
        final base = FolioTheme.build(dark: true, accentId: 'sage');
        final theme = base.copyWith(
          platform: platform,
          textTheme: base.textTheme.apply(fontFamily: 'MangoCapture'),
        );
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: RepaintBoundary(
                  key: boundary,
                  child: ColoredBox(
                    color: theme.colorScheme.surface,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Обновления',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          ReleaseUpdateSettings(
                            checker: checker,
                            automatic: c,
                            translate: (_, ru) => ru,
                            openRelease: (_) async {},
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          File(
            '$captureDir/update-${platform.name}.png',
          ).writeAsBytesSync(data!.buffer.asUint8List());
          image.dispose();
        });
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        c.dispose();
        checker.dispose();
        f.assertClosed();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
    skip: captureDir == null,
  );
}
