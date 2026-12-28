import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/screen_capture_policy.dart';

void main() {
  testWidgets('capture follows saved protection, not temporary unlock', (tester) async {
    final history = <bool>[];
    Future<bool> apply(bool value) async { history.add(value); return true; }
    Future<void> show({required bool protectedNote, required bool pinUnlocked}) async {
      await tester.pumpWidget(ScreenCapturePolicy(
        protectedNote: protectedNote, apply: apply,
        child: SizedBox(key: ValueKey(pinUnlocked)),
      ));
      await tester.pump();
    }
    await show(protectedNote: false, pinUnlocked: false);
    expect(history, [false]);
    await show(protectedNote: true, pinUnlocked: false);
    expect(history, [false, true]);
    await show(protectedNote: true, pinUnlocked: true);
    expect(history, [false, true]); // PIN unlock does not release protection.
    await show(protectedNote: true, pinUnlocked: false);
    expect(history, [false, true]);
    await show(protectedNote: false, pinUnlocked: false);
    expect(history, [false, true, false]); // Permanent removal.
  });

  testWidgets('protected flag persists through all lifecycle transitions', (tester) async {
    final history = <bool>[];
    Future<bool> apply(bool value) async { history.add(value); return true; }
    await tester.pumpWidget(ScreenCapturePolicy(
      protectedNote: true, apply: apply, child: const SizedBox(),
    ));
    await tester.pump();
    expect(history, [true]);
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden,
        AppLifecycleState.paused, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
      expect(history, [true]);
    }
    await tester.pumpWidget(ScreenCapturePolicy(
      protectedNote: false, apply: apply, child: const SizedBox(),
    ));
    await tester.pump();
    expect(history, [true, false]);
  });

  testWidgets('no protected pixels or taps before ACK and stale ACK cannot reveal', (tester) async {
    final pending = <Completer<bool>>[];
    final requests = <bool>[];
    int taps = 0;
    Future<bool> apply(bool value) {
      requests.add(value);
      final reply = Completer<bool>();
      pending.add(reply);
      return reply.future;
    }
    Future<void> show(bool protectedNote) async {
      await tester.pumpWidget(ScreenCapturePolicy(
        protectedNote: protectedNote, apply: apply,
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => taps++, child: const SizedBox.expand()),
      ));
    }
    await show(true);
    expect(requests, [true]);
    expect(tester.widget<Visibility>(find.byType(Visibility)).visible, false);
    await show(false);
    expect(requests, [true, false]);
    await show(true);
    expect(requests, [true, false, true]);
    pending[0].complete(true);
    pending[1].complete(true);
    await tester.pump();
    expect(tester.widget<Visibility>(find.byType(Visibility)).visible, false);
    await tester.tapAt(const Offset(20, 20));
    expect(taps, 0);
    pending[2].complete(false);
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Visibility>(find.byType(Visibility)).visible, false);
    await tester.tap(find.text('Screen protection unavailable. Tap to retry.'));
    expect(requests, [true, false, true, true]);
    pending[3].complete(true);
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Visibility>(find.byType(Visibility)).visible, true);
    await tester.tapAt(const Offset(20, 20));
    expect(taps, 1);
  });
  testWidgets('capture policy belongs to each native window, not a global flag', (tester) async {
    final main = <bool>[];
    final note = <bool>[];
    Future<bool> setMain(bool value) async { main.add(value); return true; }
    Future<bool> setNote(bool value) async { note.add(value); return true; }
    Future<void> show(bool protectedNote) async {
      await tester.pumpWidget(Column(children: [
        ScreenCapturePolicy(key: const ValueKey('main'), protectedNote: false, apply: setMain,
          child: const SizedBox()),
        ScreenCapturePolicy(key: const ValueKey('note'), protectedNote: protectedNote,
          apply: setNote, child: const SizedBox()),
      ]));
      await tester.pump();
    }
    await show(true);
    expect(main, [false]);
    expect(note, [true]);
    await show(false);
    expect(main, [false]);
    expect(note, [true, false]);
  });
}
