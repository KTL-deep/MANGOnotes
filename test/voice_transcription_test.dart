import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../lib/ui/voice_transcription.dart';
import '../lib/main_voice.dart' show buildVoiceLegalNotice;

void main() {
  testWidgets('Combined build displays GPL source and no-warranty notice', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      Scaffold(body: buildVoiceLegalNotice(context, (en, _) => en)))));
    await tester.tap(find.byKey(const ValueKey('asr-legal-notice')));
    await tester.pumpAndSettle();
    expect(find.textContaining('GNU GPLv3 or later'), findsOneWidget);
    expect(find.textContaining('no warranty'), findsOneWidget);
    expect(find.text('Source'), findsOneWidget);
    expect(find.text('GPLv3'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('Recognition is preview-only until explicit insertion', (tester) async {
    String? inserted;
    final result = Completer<String>();
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      Scaffold(body: TextButton(onPressed: () async {
        inserted = await showDialog<String>(context: context,
          builder: (_) => VoiceTranscriptionDialog(
            loadData: () async => 'fixture', isAllowed: () => true,
            translate: (en, _) => en,
            runner: ({required locale, required loadData, required allowed,
                required progress, required confirmDownload}) {
              expect(locale(), 'en');
              progress('recognize', .5);
              return result.future;
            },
          ));
      }, child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asr-start')));
    await tester.pump();
    expect(find.byKey(const ValueKey('asr-progress')), findsOneWidget);
    expect(inserted, isNull);
    result.complete('Recognized');
    await tester.pumpAndSettle();
    expect(inserted, isNull);
    await tester.enterText(find.byKey(const ValueKey('asr-preview')), 'Corrected');
    await tester.tap(find.byKey(const ValueKey('asr-insert')));
    await tester.pumpAndSettle();
    expect(inserted, 'Corrected');
  });

  testWidgets('A protected or removed note closes and clears the preview', (tester) async {
    String? inserted;
    var allowed = true;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      Scaffold(body: TextButton(onPressed: () async {
        inserted = await showDialog<String>(context: context,
          builder: (_) => VoiceTranscriptionDialog(
            loadData: () async => 'fixture', isAllowed: () => allowed,
            translate: (en, _) => en,
            runner: ({required locale, required loadData, required allowed,
                required progress, required confirmDownload}) async => 'Private preview',
          ));
      }, child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asr-start')));
    await tester.pumpAndSettle();
    expect(find.text('Private preview'), findsOneWidget);
    allowed = false;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('Private preview'), findsNothing);
    expect(inserted, isNull);
  });

  for (final (width, height) in [(320.0, 780.0), (600.0, 360.0)]) {
    testWidgets('Compact preview and actions at ${width}x$height with 2x text', (tester) async {
      tester.view.physicalSize = Size(width, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Builder(builder: (context) => Scaffold(body: TextButton(
          onPressed: () => showDialog<String>(context: context,
            builder: (_) => VoiceTranscriptionDialog(
              loadData: () async => 'fixture', isAllowed: () => true,
              translate: (_, ru) => ru,
              runner: ({required locale, required loadData, required allowed,
                  required progress, required confirmDownload}) async =>
                List.filled(30, 'Длинная расшифровка речи.').join(' '),
            )),
          child: const Text('Open'),
        ))),
      ));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('asr-start')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('asr-preview')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('asr-cancel')));
      await tester.tap(find.byKey(const ValueKey('asr-cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(VoiceTranscriptionDialog), findsNothing);
    });
  }

  testWidgets('Cancel waits for work cleanup and never inserts', (tester) async {
    String? inserted;
    final result = Completer<String>();
    var cancelled = false;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      Scaffold(body: TextButton(onPressed: () async {
        inserted = await showDialog<String>(context: context,
          builder: (_) => VoiceTranscriptionDialog(
            loadData: () async => 'fixture', isAllowed: () => true,
            translate: (en, _) => en,
            runner: ({required locale, required loadData, required allowed,
                required progress, required confirmDownload}) => result.future,
            cancelRunner: () { cancelled = true; result.complete('Discard this'); },
          ));
      }, child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asr-start')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('asr-cancel')));
    await tester.pumpAndSettle();
    expect(cancelled, isTrue);
    expect(inserted, isNull);
    expect(find.byType(VoiceTranscriptionDialog), findsNothing);
  });
}
