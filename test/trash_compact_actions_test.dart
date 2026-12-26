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
    testWidgets('Empty trash is a visible safe action: $platform', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final lib = _Library()..language = 'ru'..theme = 'dark';
      final active = Note(id:'active',title:'Активная заметка');
      final first = Note(id:'trash-a',title:'Первая')..deleted=1;
      final second = Note(id:'trash-b',title:'Вторая')..deleted=2;
      lib.notes.addAll([active,first,second]);
      addTearDown(lib.dispose);
      await tester.pumpWidget(app.Folio(lib:lib));
      await tester.pumpAndSettle();
      final trash=find.text('Недавно удалённые').first;
      await tester.ensureVisible(trash);
      await tester.tap(trash);
      await tester.pumpAndSettle();
      final action=find.byKey(const ValueKey('trash-delete-all'));
      expect(action.hitTestable(),findsOneWidget);
      expect(find.descendant(of:action,matching:find.text('Удалить всё')),findsOneWidget);
      expect(tester.getSize(action).height,
        greaterThanOrEqualTo(platform==TargetPlatform.android?48:36));
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text('Удалить все заметки навсегда?'),findsOneWidget);
      expect(find.textContaining('Заметок: 2.'),findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(lib.purges,0);
      expect(lib.notes,containsAll([active,first,second]));

      // Simulate external changes while the confirmation remains open.
      await tester.tap(action);
      await tester.pumpAndSettle();
      lib.restore(second);
      final later=Note(id:'newly-deleted',title:'Новая в корзине')..deleted=3;
      lib.notes.add(later);
      lib.changed(later);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Продолжить'));
      await tester.pumpAndSettle();
      expect(lib.purges,1);
      expect(lib.notes,containsAll([active,second,later]));
      expect(lib.notes, isNot(contains(first)));
      expect(active.deleted,isNull);
      expect(second.deleted,isNull);
      expect(later.deleted,3);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.textContaining('Заметок: 1.'),findsOneWidget);
      await tester.tap(find.text('Продолжить'));
      await tester.pumpAndSettle();
      expect(lib.purges,2);
      expect(lib.notes, unorderedEquals([active,second]));
      expect(tester.widget<TextButton>(action).onPressed,isNull);
      expect(action,findsOneWidget);
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride=null;
    });
  }
}
