import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/release_update_checker.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:folio/platform.dart';
import 'package:folio/ui/theme.dart';

import 'release_update_checker_test.dart' show Fixture, release, jsonResponse;

class _Library extends Library {
  _Library(String locale) {
    language = locale;
    autoCorrect = false;
    notes.add(Note(id: 'update-synthetic', title: 'Keep this note'));
  }
  @override
  Future<void> preference(String key, String value) async {}
  @override
  void changed(Note note) => notifyListeners();
}

Finder key(String name) => find.byKey(ValueKey(name));
Future<void> tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Closing before delayed startup never requests network; failure is silent',
    (tester) async {
      final lib = _Library('en');
      addTearDown(lib.dispose);
      final f = Fixture();
      await tester.pumpWidget(
        MaterialApp(
          home: app.Home(lib: lib, updateChecker: f.checker(everyLaunch: true)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      expect(f.requests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      expect(f.requests, isEmpty);
      final g = Fixture();
      g.response = () async => throw StateError('offline');
      await tester.pumpWidget(
        MaterialApp(
          home: app.Home(lib: lib, updateChecker: g.checker(everyLaunch: true)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(g.requests, hasLength(1));
      expect(key('release-update-notice'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      g.assertClosed();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final phone in [false, true]) {
    testWidgets(
      'Dark approved centered notice actual render phone=$phone',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = phone
            ? const Size(390, 844)
            : const Size(1200, 820);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        if (Platform.environment['MANGO_UPDATE_QA'] == '1') {
          final inter = FontLoader('MangoInter')
            ..addFont(rootBundle.load('assets/editor_fonts/Inter.ttf'));
          await inter.load();
          final icons = FontLoader('MaterialIcons')
            ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
          await icons.load();
        }
        final lib = _Library('ru');
        addTearDown(lib.dispose);
        final f = Fixture();
        f.response = () async => jsonResponse({
          ...release('v1.13.0'),
          'body':
              '- Улучшено форматирование заметок\n- Удобное редактирование таблиц\n- Исправлены вложенные списки\n- Улучшена стабильность приложения',
        });
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: FolioTheme.build(dark: true, accentId: 'amber'),
              home: app.Home(
                lib: lib,
                updateChecker: f.checker(everyLaunch: true),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(f.requests, isEmpty);
        await tester.pump(const Duration(seconds: 4));
        expect(f.requests, isEmpty);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(f.requests, hasLength(1));
        expect(key('release-update-notice'), findsOneWidget);
        expect(find.text('Что нового'), findsOneWidget);
        expect(find.text('Улучшена стабильность приложения'), findsNothing);
        final rect = tester.getRect(key('release-update-notice'));
        expect(rect.center.dx, closeTo(tester.view.physicalSize.width / 2, 1));
        if (Platform.environment['MANGO_UPDATE_QA'] == '1') {
          await tester.runAsync(() async {
            final render =
                boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await render.toImage();
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            File(
              'build/mango-update-${phone ? 'android' : 'windows'}.png',
            ).writeAsBytesSync(data!.buffer.asUint8List());
            image.dispose();
          });
        }
        await tap(tester, find.text('Что нового'));
        expect(find.text('Улучшена стабильность приложения'), findsOneWidget);
        await tap(tester, key('release-update-dismiss'));
        expect(key('release-update-notice'), findsNothing);
        expect(f.settings[ReleaseUpdateChecker.dismissedKey], isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        f.assertClosed();
      },
      variant: TargetPlatformVariant.only(
        phone ? TargetPlatform.android : TargetPlatform.windows,
      ),
    );
  }

  testWidgets(
    'New release waits until existing modal closes',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final lib = _Library('en');
      addTearDown(lib.dispose);
      final f = Fixture();
      final pending = Completer<ReleaseHttpResponse>();
      f.response = () => pending.future;
      await tester.pumpWidget(
        MaterialApp(
          theme: FolioTheme.build(dark: false, accentId: lib.accent),
          home: app.Home(lib: lib, updateChecker: f.checker(everyLaunch: true)),
        ),
      );
      await tester.pumpAndSettle();
      final ctx = tester.element(key('workspace-more-menu'));
      unawaited(
        showDialog<void>(
          context: ctx,
          builder: (_) => const AlertDialog(content: Text('Existing modal')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      pending.complete(jsonResponse(release('v1.13.0')));
      await tester.pumpAndSettle();
      expect(find.text('Existing modal'), findsOneWidget);
      expect(key('release-update-notice'), findsNothing);
      Navigator.of(tester.element(find.text('Existing modal'))).pop();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(key('release-update-notice'), findsOneWidget);
      await tap(tester, key('release-update-dismiss'));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      f.assertClosed();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final (platform, phone, locale) in [
    (TargetPlatform.windows, false, 'en'),
    (TargetPlatform.android, true, 'ru'),
  ]) {
    testWidgets(
      'Real Home startup notice and About update controls $platform',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = phone
            ? const Size(320, 844)
            : const Size(1200, 820);
        tester.platformDispatcher.textScaleFactorTestValue = phone ? 1.5 : 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final lib = _Library(locale);
        addTearDown(lib.dispose);
        final f = Fixture();
        final checker = f.checker(everyLaunch: true);
        final urls = <String>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockDecodedMessageHandler(Native.channel, (raw) async {
          final call = jsonDecode(raw!) as Map<String, dynamic>;
          if (call['method'] == 'openUrl') {
            urls.add(call['args']['url'] as String);
            return jsonEncode({'value': true});
          }
          return jsonEncode({'value': null});
        });
        addTearDown(
          () => messenger.setMockDecodedMessageHandler(Native.channel, null),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: FolioTheme.build(dark: false, accentId: lib.accent),
            home: app.Home(lib: lib, updateChecker: checker),
          ),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(f.requests, hasLength(1));
        expect(key('release-update-notice'), findsOneWidget);
        expect(
          find.text(
            locale == 'ru' ? 'Доступно обновление' : 'Update available',
          ),
          findsOneWidget,
        );
        expect(find.text('v1.13.0'), findsOneWidget);
        if (phone) {
          await tap(tester, key('release-update-dismiss'));
          expect(urls, isEmpty);
        } else {
          await tap(tester, key('release-update-open'));
          expect(urls, [
            'https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.13.0',
          ]);
        }
        expect(key('release-update-notice'), findsNothing);
        expect(f.settings[ReleaseUpdateChecker.dismissedKey], isNull);
        // Same release is not shown again in this session, including new checks.
        await tester.pump(const Duration(seconds: 3));
        expect(key('release-update-notice'), findsNothing);
        await tap(
          tester,
          key(phone ? 'folders-more-menu' : 'workspace-more-menu'),
        );
        await tap(
          tester,
          find.text(locale == 'ru' ? 'Настройки' : 'Settings').first,
        );
        expect(key('settings-dialog'), findsOneWidget);
        expect(key('release-update-settings'), findsNothing);
        expect(key('release-update-automatic'), findsNothing);
        expect(key('release-auto-install-toggle'), findsNothing);
        expect(key('release-update-check'), findsNothing);
        expect(f.requests, hasLength(1));
        expect(lib.notes.single.title, 'Keep this note');
        expect(tester.takeException(), isNull);
        Navigator.of(tester.element(key('settings-dialog'))).pop();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        f.assertClosed();
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }
}
