import 'dart:ui' show SemanticsAction;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/compact_settings_switch.dart';
import 'package:folio/ui/theme.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final dark in [false, true]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        testWidgets('Compact switch $platform dark=$dark scale=$scale', (
          tester,
        ) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(
            platform == TargetPlatform.android ? 320 : 900,
            600,
          );
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          const key = ValueKey('test-switch');
          var value = false;
          var enabled = true;
          var calls = 0;
          late StateSetter update;
          final semantics = tester.ensureSemantics();
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: FolioTheme.build(
                  dark: dark,
                  accentId: '#0378EA',
                ).copyWith(platform: platform),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: Scaffold(
                  body: StatefulBuilder(
                    builder: (_, setState) {
                      update = setState;
                      return Column(
                        children: [
                          CompactSettingsSwitch(
                            key: key,
                            title: const Text(
                              'Синхронизация после редактирования',
                            ),
                            value: value,
                            onChanged: enabled
                                ? (v) => update(() {
                                    value = v;
                                    calls++;
                                  })
                                : null,
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final tile = find.byKey(key);
            final native = find.descendant(
              of: tile,
              matching: find.byType(Switch),
            );
            final transform = find.descendant(
              of: tile,
              matching: find.byType(Transform),
            );
            expect(tester.widget<Switch>(native).value, false);
            expect(
              tester.widget<Transform>(transform.first).transform.entry(0, 0),
              closeTo(.76, .001),
            );
            expect(
              tester.widget<Transform>(transform.first).transformHitTests,
              false,
            );
            expect(
              tester.getSize(tile).height,
              greaterThanOrEqualTo(
                platform == TargetPlatform.android ? 48 : 36,
              ),
            );
            final data = tester.getSemantics(tile).getSemanticsData();
            expect(data.label, contains('Синхронизация после редактирования'));
            expect(data.flagsCollection.isEnabled.toBoolOrNull(), true);
            expect(data.flagsCollection.isToggled.toBoolOrNull(), false);
            expect(data.hasAction(SemanticsAction.tap), true);
            // Both the label and the original full-size native hit area work.
            await tester.tap(find.text('Синхронизация после редактирования'));
            await tester.pumpAndSettle();
            expect(value, true);
            await tester.tap(native);
            await tester.pumpAndSettle();
            expect(value, false);
            expect(calls, 2);
            update(() => enabled = false);
            await tester.pumpAndSettle();
            expect(tester.widget<Switch>(native).onChanged, isNull);
            await tester.tap(tile);
            await tester.pumpAndSettle();
            expect(calls, 2);
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        });
      }
    }
  }
}
