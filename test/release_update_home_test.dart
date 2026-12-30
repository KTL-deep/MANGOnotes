import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/compact_settings_switch.dart';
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
        final checker = f.checker();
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
        expect(f.requests, hasLength(1));
        expect(key('release-update-notice'), findsOneWidget);
        expect(
          find.text(
            locale == 'ru'
                ? 'Доступно обновление Mango 1.13.0'
                : 'Mango 1.13.0 is available',
          ),
          findsOneWidget,
        );
        await tap(tester, key('release-update-open'));
        expect(urls, [
          'https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.13.0',
        ]);
        await tap(tester, key('release-update-dismiss'));
        expect(key('release-update-notice'), findsNothing);
        expect(f.settings[ReleaseUpdateChecker.dismissedKey], '1.13.0');
        await tap(
          tester,
          key(phone ? 'folders-more-menu' : 'workspace-more-menu'),
        );
        await tap(
          tester,
          find.text(locale == 'ru' ? 'Настройки' : 'Settings').first,
        );
        expect(key('settings-dialog'), findsOneWidget);
        final toggle = key('release-update-automatic');
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        expect(tester.widget<CompactSettingsSwitch>(toggle).value, true);
        await tap(tester, toggle);
        expect(tester.widget<CompactSettingsSwitch>(toggle).value, false);
        expect(f.settings[ReleaseUpdateChecker.enabledKey], 'false');
        final manual = key('release-update-check');
        await tap(tester, manual);
        expect(f.requests, hasLength(2));
        expect(key('release-update-manual-result'), findsOneWidget);
        expect(key('release-update-manual-open'), findsOneWidget);
        await tap(tester, key('release-update-manual-open'));
        expect(urls, hasLength(2));
        expect(
          urls.last,
          'https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.13.0',
        );
        f.response = () async => jsonResponse(release('v1.12.6'));
        await tap(tester, manual);
        expect(
          find.text(
            locale == 'ru'
                ? 'У вас актуальная версия'
                : 'You have the latest version',
          ),
          findsOneWidget,
        );
        expect(key('release-update-manual-open'), findsNothing);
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
