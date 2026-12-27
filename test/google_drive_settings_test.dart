import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/sync/google_drive_auth.dart';
import 'package:folio/ui/google_drive_settings.dart';

class _Availability extends GoogleDriveAuth {
  _Availability(this.reason);
  final DriveAuthAvailabilityReason reason;
  @override
  Future<DriveAuthAvailability> availability() async =>
      DriveAuthAvailability(reason);
}

void main() {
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
        final auth = _Availability(DriveAuthAvailabilityReason.ready);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: GoogleDriveSettings(
                  russian: true,
                  auth: auth,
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
}
