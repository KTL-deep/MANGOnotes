import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/voice_capture.dart';
import 'package:folio/ui/voice_note.dart';

import 'voice_note_test.dart' show FakeVoice, silence;

class DeferredVoice extends FakeVoice {
  final startReply = Completer<bool>();
  final finishReply = Completer<VoiceClip?>();
  bool delayFinish = false;
  bool delayStart = true;
  @override
  Future<bool> startCapture(String session) async {
    if (!delayStart) return super.startCapture(session);
    starts++;
    final accepted = await startReply.future;
    if (accepted) { captureToken = session; recording = true; }
    return accepted;
  }
  @override
  Future<VoiceClip?> finishCapture(String session) async {
    if (!delayFinish) return super.finishCapture(session);
    finishes++;
    return finishReply.future;
  }
}

void main() {
  testWidgets('hold recording starts once and explicit release saves once', (tester) async {
    final backend = FakeVoice();
    final controller = VoiceCaptureController(backend: backend, isAllowed: () => true);
    addTearDown(controller.dispose);
    expect(await controller.start(), true);
    expect(await controller.start(), false);
    expect(controller.phase, VoiceCapturePhase.recording);
    expect(controller.durationMs, 1200);
    expect(controller.isLocked, false);
    final clip = await controller.finish();
    expect(clip, (data: silence(), durationMs: 1200));
    expect(await controller.finish(), isNull);
    expect(backend.finishes, 1);
    expect(backend.starts, 1);
    expect(backend.recording, false);
    expect(controller.phase, VoiceCapturePhase.idle);
  });

  testWidgets('release during permission cancels and late native success is discarded', (tester) async {
    final backend = DeferredVoice();
    final controller = VoiceCaptureController(backend: backend, isAllowed: () => true);
    addTearDown(controller.dispose);
    final started = controller.start();
    expect(controller.phase, VoiceCapturePhase.starting);
    expect(await controller.finish(), isNull);
    expect(controller.phase, VoiceCapturePhase.idle);
    backend.startReply.complete(true);
    expect(await started, false);
    expect(backend.recording, false);
    expect(backend.finishes, 0);
    expect(backend.cancels, greaterThanOrEqualTo(2));
  });

  testWidgets('swipe locks before permission resolves; stop is explicit', (tester) async {
    final backend = DeferredVoice();
    final controller = VoiceCaptureController(backend: backend, isAllowed: () => true);
    addTearDown(controller.dispose);
    final start = controller.start();
    controller.lock();
    expect(controller.isLocked, true);
    expect(controller.phase, VoiceCapturePhase.starting);
    backend.startReply.complete(true);
    expect(await start, true);
    expect(controller.phase, VoiceCapturePhase.locked);
    expect(backend.finishes, 0);
    await controller.cancel();
    expect(controller.phase, VoiceCapturePhase.idle);
    expect(backend.recording, false);
    expect(await controller.finish(), isNull);
  });

  testWidgets('context becomes locked/background during recording and cancel discards', (tester) async {
    final backend = FakeVoice();
    var allowed = true;
    final controller = VoiceCaptureController(backend: backend, isAllowed: () => allowed);
    addTearDown(controller.dispose);
    expect(await controller.start(locked: true), true);
    allowed = false;
    await tester.pump(const Duration(milliseconds: 260));
    expect(backend.recording, false);
    expect(controller.phase, VoiceCapturePhase.idle);
    expect(await controller.finish(), isNull);
    expect(backend.finishes, 0);
  });

  testWidgets('cancel during pending save cannot return a clip', (tester) async {
    final backend = DeferredVoice()..delayStart = false..delayFinish = true;
    final controller = VoiceCaptureController(backend: backend, isAllowed: () => true);
    addTearDown(controller.dispose);
    expect(await controller.start(), true);
    final finishing = controller.finish();
    expect(controller.phase, VoiceCapturePhase.saving);
    await controller.cancel();
    backend.finishReply.complete((data: silence(), durationMs: 1200));
    expect(await finishing, isNull);
    expect(controller.phase, VoiceCapturePhase.idle);
    expect(backend.recording, false);
  });

  testWidgets('denied start, interrupted empty, native ready and explicit save', (tester) async {
    final backend = FakeVoice()..deny = true;
    final controller = VoiceCaptureController(backend: backend, isAllowed: () => true);
    addTearDown(controller.dispose);
    expect(await controller.start(), false);
    expect(controller.phase, VoiceCapturePhase.error);
    expect(controller.error, 'permission');
    expect(await controller.finish(), isNull);
    backend.deny = false;
    expect(await controller.start(), true);
    backend.recording = false;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.phase, VoiceCapturePhase.error);
    expect(controller.error, 'interrupted');
    expect(await controller.start(), true);
    backend.recording = false;
    backend.ready = true;
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.phase, VoiceCapturePhase.ready);
    expect(backend.finishes, 0);
    expect(await controller.finish(), isNotNull);
    expect(backend.finishes, 1);
  });

  testWidgets('transparent panel preserves stop/cancel accessibility but no visible controls', (tester) async {
    final backend = FakeVoice();
    final controller = VoiceCaptureController(backend: backend, isAllowed: () => true);
    addTearDown(controller.dispose);
    var stop = 0;
    var cancel = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: SizedBox(width: 224, child: VoiceCapturePanel(controller: controller,
        translate: (en, ru) => en, onCancel: () { cancel++; }, onStop: () { stop++; })),
    ))));
    expect(await controller.start(), true);
    await tester.pumpAndSettle();
    final panel = find.byKey(const ValueKey('voice-capture-panel'));
    expect(panel, findsOneWidget);
    for (final name in ['voice-hold-time', 'voice-hold-cancel', 'voice-hold-stop']) {
      expect(find.byKey(ValueKey(name)), findsNothing);
    }
    expect(find.descendant(of: panel, matching: find.byType(Material)), findsNothing);
    expect(find.descendant(of: panel, matching: find.byType(IconButton)), findsNothing);
    expect(tester.getSize(panel).height, 56);
    List<MapEntry<CustomSemanticsAction, VoidCallback>> actions() {
      final node = tester.widget<Semantics>(find.ancestor(of: panel,
        matching: find.byType(Semantics)).first);
      return node.properties.customSemanticsActions!.entries.toList();
    }
    expect(actions().map((entry) => entry.key.label), contains('Cancel'));
    expect(actions().map((entry) => entry.key.label), isNot(contains('Stop and save')));
    controller.lock();
    await tester.pumpAndSettle();
    actions().singleWhere((entry) => entry.key.label == 'Stop and save').value();
    expect(stop, 1);
    actions().singleWhere((entry) => entry.key.label == 'Cancel').value();
    expect(cancel, 1);
    expect(find.byKey(const ValueKey('voice-hold-stop')), findsNothing);
    await controller.cancel();
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
  });
}