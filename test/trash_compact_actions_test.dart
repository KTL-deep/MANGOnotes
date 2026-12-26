import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/library.dart';
import 'package:folio/models.dart';

class _Library extends Library {
  int purges = 0;
  @override
  void changed(Note note) => notifyListeners();
  @override
  Future<void> purge(Note note) async {
    purges++;
    notes.remove(note);
    notifyListeners();
  }
}

void main() {
  for (final (platform, width) in [
    (TargetPlatform.android, 320.0),
    (TargetPlatform.windows, 1280.0),
  ]) {
    testWidgets(
      'Compact trash toolbar retains restore and confirmation $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 800);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final lib = _Library()
          ..language = 'ru'
          ..theme = 'dark';
        final note = Note(id: 'trash-1', title: 'Пробная заметка')..deleted = 1;
        lib.notes.add(note);
        addTearDown(lib.dispose);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        final trash = find.text('Недавно удалённые').first;
        await tester.ensureVisible(trash);
        await tester.tap(trash);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Пробная заметка').first);
        await tester.pumpAndSettle();
        final restore = find.byKey(const ValueKey('trash-note-restore'));
        final purge = find.byKey(const ValueKey('trash-note-purge'));
        expect(restore.hitTestable(), findsOneWidget);
        expect(purge.hitTestable(), findsOneWidget);
        expect(
          tester.getSize(restore).height,
          greaterThanOrEqualTo(platform == TargetPlatform.android ? 48 : 36),
        );
        expect(
          tester.getSize(purge).height,
          greaterThanOrEqualTo(platform == TargetPlatform.android ? 48 : 36),
        );
        expect(tester.takeException(), isNull);
        await tester.tap(purge);
        await tester.pumpAndSettle();
        expect(
          find.text('Эту заметку нельзя будет восстановить.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Отмена'));
        await tester.pumpAndSettle();
        expect(lib.purges, 0);
        expect(note.deleted, isNotNull);
        await tester.tap(restore);
        await tester.pumpAndSettle();
        expect(note.deleted, isNull);
        expect(lib.purges, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = null;
        expect(tester.takeException(), isNull);
      },
    );
  }
}
