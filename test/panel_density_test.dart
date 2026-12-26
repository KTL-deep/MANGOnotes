import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;

void main() {
  for (final (platform, size) in [
    (TargetPlatform.windows, const Size(1280, 900)),
    (TargetPlatform.android, const Size(320, 740)),
    (TargetPlatform.android, const Size(420, 900)),
  ]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('Settings at ${platform.name} ${size.width} scale $scale', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final lib = Library()
          ..language = 'ru'
          ..theme = 'dark'
          ..webDavUrl = 'https://cloud.example/notes/sync-v2.folio'
          ..webDavUser = 'demo'
          ..webDavPassword = 'synthetic'
          ..webDavSyncOnStartup = false;
        addTearDown(lib.dispose);
        final path = Platform.environment['MANGO_CAPTURE_DIR'];
        if (path != null && scale == 1 && size.width != 320) {
          for (final family in ['Roboto', 'Segoe UI', 'Ahem']) {
            final loader = FontLoader(family);
            for (final name in [
              'Roboto_400Regular.ttf',
              'Roboto_700Bold.ttf',
            ]) {
              final bytes = File(
                '/usr/share/fonts/truetype/artifacts/roboto/$name',
              ).readAsBytesSync();
              loader.addFont(Future.value(ByteData.sublistView(bytes)));
            }
            await loader.load();
          }
          final icons = FontLoader('MaterialIcons');
          icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
          await icons.load();
        }
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            ValueKey(
              platform == TargetPlatform.windows
                  ? 'workspace-more-menu'
                  : 'folders-more-menu',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Настройки').first);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settings-dialog')), findsOneWidget);
        expect(tester.takeException(), isNull);
        Future<void> capture(String name) async {
          if (path == null || scale != 1 || size.width == 320) return;
          await tester.runAsync(() async {
            final boundary =
                app.captureKey.currentContext!.findRenderObject()
                    as RenderRepaintBoundary;
            final im = await boundary.toImage(pixelRatio: 1.5);
            final bytes = await im.toByteData(format: ui.ImageByteFormat.png);
            await File(
              '$path/${platform.name}-$name.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            im.dispose();
          });
        }

        await capture('appearance');
        final url = find.byKey(const ValueKey('webdav-url-input'));
        await tester.ensureVisible(url);
        await tester.pumpAndSettle();
        expect(url.hitTestable(), findsOneWidget);
        await capture('sync');
        for (final key in [
          'webdav-user-input',
          'webdav-password-input',
          'webdav-sync-startup',
          'webdav-sync-edit',
        ]) {
          final f = find.byKey(ValueKey(key));
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          expect(f.hitTestable(), findsOneWidget);
          if (platform == TargetPlatform.android &&
              key.startsWith('webdav-sync')) {
            expect(tester.getSize(f).height, greaterThanOrEqualTo(48));
          }
          expect(tester.takeException(), isNull);
        }
        Navigator.of(
          tester.element(find.byKey(const ValueKey('settings-dialog'))),
        ).pop();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = null;
        expect(tester.takeException(), isNull);
      });
    }
  }
}
