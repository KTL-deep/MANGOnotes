import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/voice_transcription.dart';

void main() {
  const openKey = ValueKey('open');
  Future<void> mount(WidgetTester tester, TranscriptionRunner runner,
      {bool Function()? allowed, VoidCallback? cancel, required void Function(String?) result}) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
      body: TextButton(key: openKey, onPressed: () async {
        final text = await showDialog<String>(context: context,
          barrierDismissible: false, builder: (_) => VoiceTranscriptionDialog(
            automatic: true, loadData: () async => 'fixture',
            isAllowed: allowed ?? () => true, translate: (en, _) => en,
            runner: runner, cancelRunner: cancel,
          ));
        result(text);
      }, child: const Text('Open')),
    ))));
  }
  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byKey(openKey));
    // Avoid pumpAndSettle while the progress indicator is indeterminate.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('automatic recognition once after first frame returns trimmed text directly', (tester) async {
    final pending = Completer<String>();
    var calls = 0;
    String? inserted;
    await mount(tester, ({required locale, required loadData, required allowed,
        required progress, required confirmDownload}) {
      calls++;
      expect(locale(), 'en');
      expect(allowed(), true);
      progress('recognize', .5);
      return pending.future;
    }, result: (text) => inserted = text);
    expect(calls, 0);
    await open(tester);
    expect(calls, 1);
    expect(find.text('Recognizing…'), findsOneWidget);
    expect(find.byKey(const ValueKey('asr-start')), findsNothing);
    expect(find.byKey(const ValueKey('asr-insert')), findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 1);
    pending.complete('  Recognized text  ');
    await tester.pumpAndSettle();
    expect(inserted, 'Recognized text');
    expect(find.byType(VoiceTranscriptionDialog), findsNothing);
  });

  testWidgets('missing model cannot download and returns null after acknowledgement', (tester) async {
    var attempted = 0;
    var completed = false;
    String? inserted;
    await mount(tester, ({required locale, required loadData, required allowed,
        required progress, required confirmDownload}) async {
      attempted++;
      expect(await confirmDownload(), false);
      throw StateError('model missing');
    }, result: (text) { completed = true; inserted = text; });
    await open(tester);
    await tester.pumpAndSettle();
    expect(attempted, 1);
    expect(find.textContaining('Install the offline recognition model'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
    expect(find.byKey(const ValueKey('asr-insert')), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(completed, true);
    expect(inserted, isNull);
  });

  for (final (label, response, error) in [
    ('blank', '   ', false), ('failure', '', true),
  ]) {
    testWidgets('automatic $label leaves the saved recording intact', (tester) async {
      var completed = false;
      String? inserted;
      await mount(tester, ({required locale, required loadData, required allowed,
          required progress, required confirmDownload}) async {
        if (error) throw StateError('bad audio');
        return response;
      }, result: (text) { completed = true; inserted = text; });
      await open(tester);
      await tester.pumpAndSettle();
      expect(find.textContaining('Audio saved.'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(completed, true);
      expect(inserted, isNull);
    });
  }

  for (final mode in ['cancel', 'locked', 'background']) {
    testWidgets('automatic $mode discards stale runner result and never inserts', (tester) async {
      final pending = Completer<String>();
      var allowed = true, cancelled = false, completed = false;
      String? inserted;
      await mount(tester, ({required locale, required loadData, required allowed,
          required progress, required confirmDownload}) => pending.future,
          allowed: () => allowed, cancel: () {
            cancelled = true;
            if (!pending.isCompleted) pending.complete('discard');
          }, result: (text) { completed = true; inserted = text; });
      await open(tester);
      if (mode == 'cancel') {
        await tester.tap(find.byKey(const ValueKey('asr-cancel')));
        await tester.pump();
      } else if (mode == 'locked') {
        allowed = false;
        await tester.pump(const Duration(milliseconds: 250));
      } else {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      await tester.pumpAndSettle();
      expect(cancelled, true);
      expect(completed, true);
      expect(inserted, isNull);
      expect(find.byType(VoiceTranscriptionDialog), findsNothing);
    });
  }
}