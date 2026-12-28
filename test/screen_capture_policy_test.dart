import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/screen_capture_policy.dart';

void main() {
  testWidgets('ordinary, locked, unlocked, and ordinary again', (tester) async {
    final history = <bool>[];
    Future<bool> apply(bool value) async { history.add(value); return true; }
    Future<void> show({required bool locked, bool protectedNote = false}) async {
      await tester.pumpWidget(ScreenCapturePolicy(
        locked: locked, protectOnBackground: protectedNote, apply: apply,
        child: const SizedBox(),
      ));
      await tester.pump();
    }
    await show(locked: false);
    expect(history, [false]);
    await show(locked: true, protectedNote: true);
    expect(history.last, true);
    await show(locked: false, protectedNote: true);
    expect(history.last, false); // successfully unlocked
    await show(locked: false);
    expect(history.last, false);
  });

  testWidgets('background relock and resumed locked state remain protected', (tester) async {
    final history = <bool>[];
    Future<bool> apply(bool value) async { history.add(value); return true; }
    Future<void> show(bool locked) async {
      await tester.pumpWidget(ScreenCapturePolicy(
        locked: locked, protectOnBackground: true, apply: apply,
        child: const SizedBox(),
      ));
      await tester.pump();
    }
    await show(false);
    expect(history.last, false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(history.last, true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(history.last, true);
    await show(true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(history.last, true);
    await show(false);
    expect(history.last, false);
  });

  testWidgets('capture policy belongs to each native window, not a global flag', (tester) async {
    final main = <bool>[];
    final note = <bool>[];
    Future<bool> setMain(bool value) async { main.add(value); return true; }
    Future<bool> setNote(bool value) async { note.add(value); return true; }
    Future<void> show(bool locked) async {
      await tester.pumpWidget(Column(children: [
        ScreenCapturePolicy(key: const ValueKey('main'), locked: false, apply: setMain,
          child: const SizedBox()),
        ScreenCapturePolicy(key: const ValueKey('note'), locked: locked,
          protectOnBackground: true, apply: setNote, child: const SizedBox()),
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