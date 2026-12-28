import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/sync_provider_choice.dart';

void main() {
  testWidgets('Mango Voice offers saved WebDAV or local, never Drive', (tester) async {
    String? choice;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) => TextButton(
        onPressed: () async {
          choice = await showDialog<String>(
            context: context,
            builder: (_) => const SyncProviderChoiceDialog(
              russian: true,
              hasWebDavConfig: true,
            ),
          );
        },
        child: const Text('Open'),
      )),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('choose-google-drive-provider')), findsNothing);
    expect(find.textContaining('приостановлена'), findsOneWidget);
    expect(find.byKey(const ValueKey('choose-webdav-provider')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('choose-webdav-provider')));
    await tester.pumpAndSettle();
    expect(choice, 'webdav');
  });

  testWidgets('Archived provider is not offered; local only requires an explicit selection', (tester) async {
    String? choice;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) => TextButton(
        onPressed: () async {
          choice = await showDialog<String>(
            context: context,
            builder: (_) => const SyncProviderChoiceDialog(
              russian: false,
              hasWebDavConfig: false,
            ),
          );
        },
        child: const Text('Open'),
      )),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(choice, isNull);
    expect(find.text('Configure Nextcloud / WebDAV'), findsOneWidget);
    expect(find.byKey(const ValueKey('choose-google-drive-provider')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('choose-local-provider')));
    await tester.pumpAndSettle();
    expect(choice, 'none');
  });
}
