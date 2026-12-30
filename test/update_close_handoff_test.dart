import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/automatic_update_controller.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/platform.dart';
import 'package:folio/ui/theme.dart';
import 'automatic_update_settings_test.dart' as fixture;
import 'release_update_checker_test.dart' show Fixture;

void main() {
  testWidgets(
    'Real Home refuses update exit during modal or syncing; echoes fresh nonce only after durable quiescence',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final lib = Library()
        ..language = 'en'
        ..autoCorrect = false;
      addTearDown(lib.dispose);
      final b = fixture.FakeAutomatic()
        ..capability = AutomaticUpdateKind.windowsPortable;
      final prefs = {AutomaticUpdateController.enabledKey: 'true'};
      final auto = AutomaticUpdateController(
        backend: b,
        manualOnly: true,
        readSetting: (k) async => prefs[k],
        writeSetting: (k, v) async {
          prefs[k] = v;
        },
      );
      final check = Fixture().checker(everyLaunch: true);
      final replies = <Map<String, dynamic>>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockDecodedMessageHandler(Native.channel, (raw) async {
        final call = jsonDecode(raw!) as Map<String, dynamic>;
        if (call['method'] == 'closeReply')
          replies.add(Map<String, dynamic>.from(call['args'] as Map));
        return jsonEncode({'value': true});
      });
      addTearDown(
        () => messenger.setMockDecodedMessageHandler(Native.channel, null),
      );
      Future<void> event(Map<String, dynamic> data) async {
        await messenger.handlePlatformMessage(
          Native.channel.name,
          Native.channel.codec.encodeMessage(jsonEncode(data)),
          (_) {},
        );
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: FolioTheme.build(dark: false, accentId: lib.accent),
          home: app.Home(
            lib: lib,
            updateChecker: check,
            automaticUpdateController: auto,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(auto.allowAutomaticInstallOnExit, false);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('release-update-open')));
      await tester.pumpAndSettle();
      expect(auto.allowAutomaticInstallOnExit, true);
      // Close Ready notice without revoking this exact verified stage.
      await tester.tap(find.byKey(const ValueKey('release-update-open')));
      await tester.pumpAndSettle();
      expect(auto.allowAutomaticInstallOnExit, true);
      lib.syncing = true;
      await event({'event': 'closing', 'updateCloseToken': 'syncing'});
      expect(replies.last, {
        'ready': true,
        'updateCloseToken': 'syncing',
        'allowAutomaticUpdate': false,
      });
      expect(lib.updateHandoffActive, false);
      lib.syncing = false;
      await tester.tap(find.byKey(const ValueKey('workspace-more-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings').first);
      await tester.pumpAndSettle();
      await event({'event': 'closing', 'updateCloseToken': 'modal'});
      expect(replies.last['allowAutomaticUpdate'], false);
      expect(lib.updateHandoffActive, false);
      Navigator.of(
        tester.element(find.byKey(const ValueKey('settings-dialog'))),
      ).pop();
      await tester.pumpAndSettle();
      await event({'event': 'closing', 'updateCloseToken': 'safe-exit'});
      expect(replies.last, {
        'ready': true,
        'updateCloseToken': 'safe-exit',
        'allowAutomaticUpdate': true,
      });
      expect(lib.updateHandoffActive, true);
      await event({'event': 'updateCloseAborted'});
      expect(lib.updateHandoffActive, false);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
