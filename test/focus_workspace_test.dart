import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/theme.dart';

/// No disk, network or platform data: exercise the real app and editor with
/// an isolated in-memory note and explicitly stub preference persistence.
class _Fixture extends Library {
  _Fixture({bool dark = false}) {
    language = 'ru';
    theme = dark ? 'dark' : 'light';
    defaultGroupBy = 'none';
    autoCorrect = false;
    folders.add(Folder(id: 'work', name: 'Работа'));
    notes.add(
      Note(
        id: 'sample',
        folder: 'work',
        title: 'Идеи для проекта',
        tags: '#проект',
        blocks: [
          {
            'id': 'heading',
            'type': 'text',
            'text': 'Заголовок',
            'marks': [
              {'a': 0, 'b': 9, 's': 'heading'},
            ],
          },
          {
            'id': 'body',
            'type': 'text',
            'text': 'Проверка #текст',
            'marks': <dynamic>[],
          },
        ],
      ),
    );
  }
  @override
  void changed(Note note) => notifyListeners();

  @override
  Future<void> preference(String key, String value) async {
    if (key == 'showFolders') showFolders = value == 'true';
    notifyListeners();
  }
}

Finder _k(String name) => find.byKey(ValueKey(name));

Future<_Fixture> _open(
  WidgetTester tester,
  Size size, {
  bool dark = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final lib = _Fixture(dark: dark);
  addTearDown(lib.dispose);
  await tester.pumpWidget(app.Folio(lib: lib));
  await tester.pumpAndSettle();
  return lib;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  test('Focus & Graphite stay neutral and preserve custom accent choices', () {
    final light = FolioTheme.build(dark: false, accentId: 'amber').colorScheme;
    final dark = FolioTheme.build(dark: true, accentId: 'amber').colorScheme;
    expect(light.surface, Colors.white);
    expect(dark.surface, const Color(0xff1f2022));
    expect(dark.surfaceContainerLowest, const Color(0xff17181a));
    expect(dark.surfaceContainer, const Color(0xff2c2d30));
    expect(dark.surfaceTint, Colors.transparent);
    expect(
      FolioTheme.build(dark: true, accentId: 'blue').colorScheme.primary,
      isNot(dark.primary),
    );
  });

  for (final dark in [false, true]) {
    testWidgets('Desktop Focus: outline, tags and collapse (dark: $dark)', (
      tester,
    ) async {
      final lib = await _open(tester, const Size(1280, 800), dark: dark);
      expect(_k('focus-rail'), findsOneWidget);
      expect(_k('focus-library'), findsOneWidget);
      expect(_k('focus-inspector'), findsNothing);
      await _tap(tester, _k('swipe-sample'));
      expect(_k('focus-inspector'), findsOneWidget);
      expect(_k('inspector-heading-heading'), findsOneWidget);
      expect(_k('inspector-tag-#проект'), findsOneWidget);
      expect(_k('inspector-remove-#текст'), findsNothing);
      await _tap(tester, _k('inspector-add-tag'));
      await tester.enterText(_k('inspector-tag-input'), 'архитектура');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(lib.notes.single.tags, contains('#архитектура'));
      await _tap(tester, _k('inspector-remove-#архитектура'));
      expect(lib.notes.single.tags, '#проект');
      await _tap(tester, _k('inspector-heading-heading'));
      expect(
        tester
            .state<NoteEditorState>(find.byType(NoteEditor))
            .focus('heading')
            .hasFocus,
        isTrue,
      );
      await _tap(tester, _k('close-inspector'));
      expect(_k('focus-inspector'), findsNothing);
      expect(_k('editor-tag-#проект'), findsOneWidget);
      await _tap(tester, _k('inspector-toggle'));
      await _tap(tester, _k('focus-rail-collapse'));
      expect(_k('focus-library'), findsNothing);
      expect(find.byType(NoteEditor), findsOneWidget);
      await _tap(tester, _k('focus-rail-folders'));
      expect(_k('focus-library'), findsOneWidget);
    });

    testWidgets('Phone Focus: folders, list, search and editor (dark: $dark)', (
      tester,
    ) async {
      final lib = await _open(tester, const Size(390, 844), dark: dark);
      expect(_k('focus-bottom-nav'), findsOneWidget);
      await _tap(tester, find.text('Работа').first);
      expect(_k('focus-compose-mobile'), findsOneWidget);
      await _tap(tester, _k('swipe-sample'));
      expect(find.byType(NoteEditor), findsOneWidget);
      expect(_k('focus-inspector'), findsNothing);
      await _tap(tester, _k('note-more-menu'));
      await _tap(tester, find.text('Структура и теги'));
      expect(_k('inspector-heading-heading'), findsOneWidget);
      await _tap(tester, _k('close-inspector'));
      await _tap(tester, find.byTooltip('Заметки'));
      await _tap(tester, _k('back-to-folders'));
      await _tap(tester, _k('focus-launch-search'));
      await tester.enterText(_k('focus-search'), 'несуществующая');
      await tester.pumpAndSettle();
      expect(find.text('Ничего не найдено'), findsOneWidget);
      await _tap(tester, _k('focus-compose-mobile'));
      expect(lib.notes.length, 2);
      expect(find.byType(NoteEditor), findsOneWidget);
    });
  }

  testWidgets(
    'Compact windows switch folders and notes without hiding either permanently',
    (tester) async {
      await _open(tester, const Size(1024, 392));
      await _tap(tester, find.text('Работа').first);
      expect(_k('swipe-sample'), findsOneWidget);
      await _tap(tester, _k('focus-rail-folders'));
      expect(find.text('Работа'), findsOneWidget);
      await _tap(tester, _k('focus-rail-pinned'));
      expect(_k('swipe-sample'), findsNothing);
      await _tap(tester, _k('focus-rail-tags'));
      expect(find.text('Теги'), findsOneWidget);
    },
  );

  testWidgets('Phone navigation works on a narrow device', (tester) async {
    await _open(tester, const Size(320, 568));
    await _tap(tester, find.text('Заметки').first);
    expect(_k('swipe-sample'), findsOneWidget);
    await _tap(tester, _k('back-to-folders'));
    await _tap(tester, find.text('Поиск').last);
    expect(_k('focus-search'), findsOneWidget);
    final field = tester.widget<TextField>(_k('focus-search'));
    expect(field.focusNode!.hasFocus, isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 225);
    await tester.pumpAndSettle();
    await _tap(tester, _k('back-to-folders'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Changing widths never discloses a protected note in the inspector',
    (tester) async {
      final lib = await _open(tester, const Size(940, 720));
      await _tap(tester, _k('swipe-sample'));
      expect(_k('focus-inspector'), findsOneWidget);
      lib.notes.single.locked = true;
      lib.changed(lib.notes.single);
      await tester.pumpAndSettle();
      for (final width in [940.0, 770.0, 360.0, 1440.0]) {
        tester.view.physicalSize = Size(width, 720);
        await tester.pumpAndSettle();
        expect(_k('focus-inspector'), findsNothing);
        expect(_k('inspector-tag-#проект'), findsNothing);
        expect(find.text('Заголовок'), findsNothing);
      }
    },
  );
}
