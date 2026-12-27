import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/sync/google_drive_auth.dart';
import 'package:folio/data/google_drive_api.dart';
import 'package:folio/data/google_drive_diagnostics.dart';
import 'package:folio/ui/google_drive_settings.dart';
import 'package:folio/platform.dart';

class _Availability extends GoogleDriveAuth {
  _Availability(this.reason);
  final DriveAuthAvailabilityReason reason;
  @override
  Future<DriveAuthAvailability> availability() async =>
      DriveAuthAvailability(reason);
}

class _DesktopAvailability extends _Availability {
  _DesktopAvailability() : super(DriveAuthAvailabilityReason.ready);
  String? saved, imported;
  @override
  bool get supportsDesktopClientSecret => true;
  @override
  Future<void> saveDesktopClientSecret(String secret) async {
    saved = secret;
  }

  @override
  Future<void> importDesktopClientConfiguration(String contents) async {
    imported = contents;
  }

  @override
  Future<void> clearDesktopClientSecret() async {
    saved = null;
  }
}

void main() {
  test('Drive diagnostic removes raw exceptions and untrusted phase names', () {
    final raw = 'https://secret.example/access?token=private-note';
    expect(
      googleDriveDiagnostic(Exception(raw), russian: false),
      'Google Drive operation failed. [sync · LOCAL]',
    );
    expect(
      googleDriveDiagnostic(
        DriveApiException(403, raw, null, raw),
        russian: false,
      ),
      'Google Drive request failed. [sync · HTTP 403]',
    );
  });

  testWidgets(
    'Sync failure in actual settings exposes only safe stage and code',
    (tester) async {
      final auth = _Availability(DriveAuthAvailabilityReason.ready);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: GoogleDriveSettings(
                russian: true,
                auth: auth,
                account: const DriveAccount('fake-id', 'fake@example.test'),
                active: true,
                otherProviderActive: false,
                syncing: false,
                syncOnStartup: true,
                syncOnEdit: true,
                onConnect:
                    ({
                      required bool chooseAccount,
                      required Future<bool> Function(DriveAccount)
                      confirmAccount,
                    }) async {},
                onDisconnect: () async {},
                onActivate: () async {},
                onSync: () async {
                  throw const DriveApiException(
                    503,
                    'https://secret.invalid/?token=private',
                    null,
                    'object/upload-multipart',
                  );
                },
                onPreferences:
                    ({bool? syncOnStartup, bool? syncOnEdit}) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('drive-sync')));
      await tester.tap(find.byKey(const ValueKey('drive-sync')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('[object/upload-multipart · HTTP 503]'),
        findsOneWidget,
      );
      expect(find.textContaining('secret.invalid'), findsNothing);
      expect(find.textContaining('token=private'), findsNothing);
    },
  );

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets(
      'Drive setup confirms actual account before activation ($scale)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 840);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        var activated = 0, connections = 0;
        final openedLinks = <String>[];
        final auth = _Availability(DriveAuthAvailabilityReason.ready);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: GoogleDriveSettings(
                  russian: true,
                  auth: auth,
                  openUrl: (url) async {
                    openedLinks.add(url);
                    return true;
                  },
                  account: null,
                  active: false,
                  otherProviderActive: true,
                  syncing: false,
                  syncOnStartup: true,
                  syncOnEdit: true,
                  onConnect:
                      ({
                        required bool chooseAccount,
                        required Future<bool> Function(DriveAccount)
                        confirmAccount,
                      }) async {
                        connections++;
                        expect(chooseAccount, true);
                        if (await confirmAccount(
                          const DriveAccount('id', 'actual@example.test'),
                        ))
                          activated++;
                      },
                  onDisconnect: () async {},
                  onActivate: () async {},
                  onSync: () async {},
                  onPreferences:
                      ({bool? syncOnStartup, bool? syncOnEdit}) async {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(connections, 0);
        expect(openedLinks, isEmpty);
        final privacy = find.byKey(const ValueKey('drive-privacy-policy'));
        expect(tester.getSize(privacy).height, greaterThanOrEqualTo(48));
        await tester.tap(privacy);
        await tester.pumpAndSettle();
        expect(openedLinks, [
          'https://ktl-deep.github.io/MANGOnotes/privacy.html',
        ]);
        expect(connections, 0);
        await tester.tap(find.byKey(const ValueKey('drive-connect')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.textContaining('actual@example.test'), findsOneWidget);
        expect(find.textContaining('не удаляются'), findsOneWidget);
        expect(activated, 0);
        await tester.tap(find.byKey(const ValueKey('drive-confirm-cancel')));
        await tester.pumpAndSettle();
        expect(activated, 0);
        await tester.tap(find.byKey(const ValueKey('drive-connect')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.byKey(const ValueKey('drive-confirm-apply')));
        await tester.pumpAndSettle();
        expect(activated, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('No Google config or services: disabled connect and no calls', (
    tester,
  ) async {
    for (final reason in [
      DriveAuthAvailabilityReason.notConfigured,
      DriveAuthAvailabilityReason.playServicesUnavailable,
    ]) {
      var connects = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GoogleDriveSettings(
              key: ValueKey(reason),
              russian: true,
              auth: _Availability(reason),
              account: null,
              active: false,
              otherProviderActive: false,
              syncing: false,
              syncOnStartup: false,
              syncOnEdit: false,
              onConnect:
                  ({
                    required bool chooseAccount,
                    required Future<bool> Function(DriveAccount) confirmAccount,
                  }) async {
                    connects++;
                  },
              onDisconnect: () async {},
              onActivate: () async {},
              onSync: () async {},
              onPreferences: ({bool? syncOnStartup, bool? syncOnEdit}) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('drive-unavailable')), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('drive-connect')))
            .onPressed,
        isNull,
      );
      expect(connects, 0);
      expect(tester.takeException(), isNull);
    }
  });
  testWidgets(
    'Desktop missing client configuration prompts local obscured input only after error',
    (tester) async {
      final auth = _DesktopAvailability();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: GoogleDriveSettings(
                russian: true,
                auth: auth,
                account: null,
                active: false,
                otherProviderActive: false,
                syncing: false,
                syncOnStartup: false,
                syncOnEdit: false,
                onConnect:
                    ({
                      required bool chooseAccount,
                      required Future<bool> Function(DriveAccount)
                      confirmAccount,
                    }) async {
                      throw const DriveAuthException(
                        DriveAuthCode.desktopClientSecret,
                        phase: DriveAuthPhase.tokenExchange,
                        httpStatus: 400,
                        oauthFailure: DriveOAuthFailure.missingClientSecret,
                      );
                    },
                onDisconnect: () async {},
                onActivate: () async {},
                onSync: () async {},
                onPreferences:
                    ({bool? syncOnStartup, bool? syncOnEdit}) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('drive-desktop-secret-configure')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('drive-connect')));
      await tester.pumpAndSettle();
      final configure = find.byKey(
        const ValueKey('drive-desktop-secret-configure'),
      );
      expect(configure, findsOneWidget);
      expect(
        find.textContaining('tokenExchange · HTTP 400 · missingClientSecret'),
        findsOneWidget,
      );
      await tester.tap(configure);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final input = find.byKey(const ValueKey('drive-desktop-secret-input'));
      expect(tester.widget<TextField>(input).obscureText, true);
      await tester.enterText(input, 'synthetic-client-secret');
      await tester.tap(find.byKey(const ValueKey('drive-desktop-secret-save')));
      await tester.pumpAndSettle();
      expect(auth.saved, 'synthetic-client-secret');
      expect(find.text('synthetic-client-secret'), findsNothing);
      final json = jsonEncode({
        'installed': {
          'client_id': '123-qa.apps.googleusercontent.com',
          'client_secret': 'synthetic-json-secret',
        },
      });
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockDecodedMessageHandler(Native.channel, (raw) async {
        expect(jsonDecode(raw!)['method'], 'pick');
        return jsonEncode({
          'value': {
            'name': 'fake-desktop.json',
            'data': base64Encode(utf8.encode(json)),
          },
        });
      });
      addTearDown(
        () => messenger.setMockDecodedMessageHandler(Native.channel, null),
      );
      await tester.tap(find.byKey(const ValueKey('drive-connect')));
      await tester.pumpAndSettle();
      await tester.tap(configure);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(
        find.byKey(const ValueKey('drive-desktop-secret-import')),
      );
      await tester.pumpAndSettle();
      expect(auth.imported, json);
      expect(find.textContaining('synthetic-json-secret'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
