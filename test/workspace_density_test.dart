import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:folio/ui/theme.dart';

class _Library extends Library {
  _Library({bool dark = true, bool long = false}) {
    language = 'ru';
    theme = dark ? 'dark' : 'light';
    defaultGroupBy = 'date';
    sort = 'updated';
    sortAsc = false;
    autoCorrect = false;
    folders.addAll([
      Folder(id: 'work', name: 'Работа'),
      Folder(id: 'projects', name: 'Проекты', parent: 'work'),
      Folder(id: 'meetings', name: 'Совещания', parent: 'work'),
      Folder(id: 'study', name: 'Учёба'),
      Folder(id: 'personal', name: 'Личное'),
      Folder(id: 'ideas', name: 'Идеи'),
      Folder(id: 'archive', name: 'Архив'),
      if (long) ...[
        Folder(
          id: 'deep',
          parent: 'projects',
          name:
              'Очень длинное название вложенной папки с проектными материалами',
        ),
        Folder(
          id: 'deeper',
          parent: 'deep',
          name: 'Вложенность ещё на один уровень',
        ),
        for (var i = 0; i < 12; i++)
          Folder(id: 'f$i', name: 'Дополнительная папка ${i + 1}'),
      ],
    ]);
    final now = DateTime.now();
    final today = DateTime(
      now.year,
      now.month,
      now.day,
    ).add(const Duration(hours: 11));
    int at(int days, [int mins = 0]) => today
        .subtract(Duration(days: days, minutes: mins))
        .millisecondsSinceEpoch;
    Map<String, dynamic> paragraph(String id, String text, {String? style}) => {
      'id': id,
      'type': 'text',
      'text': text,
      'marks': [
        if (style != null) {'a': 0, 'b': text.length, 's': style},
      ],
    };
    Note make(
      String id,
      String title,
      String preview,
      int days, {
      int minutes = 0,
      bool pinned = false,
      String folder = 'work',
      String tags = '',
    }) => Note(
      id: id,
      title: title,
      folder: folder,
      updated: at(days, minutes),
      created: at(days, minutes),
      pinned: pinned,
      tags: tags,
      blocks: [paragraph('$id-body', preview)],
    );
    final selected = make(
      'today1',
      'План работы на неделю',
      'Согласовать приоритеты и распределить задачи',
      0,
      tags: '#работа',
    );
    selected.blocks.addAll([
      paragraph('heading', 'Основные задачи', style: 'heading'),
      {
        ...paragraph('bullet1', 'Подготовить материалы к встрече'),
        'list': 'bullet',
      },
      {
        ...paragraph('bullet2', 'Проверить актуальные данные'),
        'list': 'bullet',
      },
      {
        ...paragraph('bullet3', 'Собрать вопросы для обсуждения'),
        'type': 'check',
        'done': false,
      },
      paragraph('heading2', 'Следующие шаги', style: 'subheading'),
      paragraph('end', 'Обновить план после обсуждения и отметить результаты.'),
    ]);
    notes.addAll([
      make(
        'pin',
        'Важные ссылки',
        'Рабочие материалы и полезные ресурсы',
        4,
        pinned: true,
        tags: '#работа',
      ),
      selected,
      make(
        'today2',
        'Идеи для проекта',
        'Новые варианты и наблюдения',
        0,
        minutes: 30,
        folder: 'ideas',
        tags: '#идея',
      ),
      make(
        'yesterday',
        'Заметки со встречи',
        'Решения и следующие действия',
        1,
        folder: 'meetings',
        tags: '#работа',
      ),
      make(
        'week1',
        'План обучения',
        'Материалы для самостоятельной работы',
        3,
        folder: 'study',
        tags: '#учёба',
      ),
      make(
        'week2',
        'Покупки и дела',
        'Список на ближайшие выходные',
        5,
        folder: 'personal',
      ),
      make(
        'older',
        'Архив проекта',
        'Завершённые материалы',
        40,
        folder: 'archive',
      ),
    ]);
  }
  @override
  void changed(Note note) => notifyListeners();
  @override
  Future<void> preference(String key, String value) async {
    if (key == 'compactNoteList') compactNoteList = value == 'true';
    if (key == 'showGlobalTags') showGlobalTags = value != 'false';
    notifyListeners();
  }
}

Finder key(String name) => find.byKey(ValueKey(name));
Future<void> tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void viewport(
  WidgetTester tester,
  Size size,
  double scale,
  TargetPlatform platform,
) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

Future<void> disposeApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  debugDefaultTargetPlatformOverride = null;
}

Color surface(WidgetTester tester, String id) =>
    tester.widget<ColoredBox>(key('note-group-surface-$id')).color;
BorderRadius radius(WidgetTester tester, String id) =>
    tester.widget<ClipRRect>(key('note-group-segment-$id')).borderRadius
        as BorderRadius;

void main() {
  for (final (phone, scale) in [
    (false, 1.0),
    (false, 2.0),
    (true, 1.5),
    (true, 2.0),
  ]) {
    testWidgets(
      'Compact folders and existing note groups phone=$phone scale=$scale',
      (tester) async {
        viewport(
          tester,
          phone ? const Size(320, 844) : const Size(1280, 900),
          scale,
          phone ? TargetPlatform.android : TargetPlatform.windows,
        );
        final lib = _Library(dark: scale != 1, long: true)..sidebarWidth = 180;
        addTearDown(lib.dispose);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        final all = key('sidebar-nav-all');
        expect(all, findsOneWidget);
        final allSemantics = tester.widget<Semantics>(
          find.ancestor(of: all, matching: find.byType(Semantics)).first,
        );
        expect(allSemantics.properties.selected, true);
        expect(
          tester.getSize(all).height,
          greaterThanOrEqualTo(phone ? 44 : 30),
        );
        if (scale == 1)
          expect(tester.getSize(all).height, lessThanOrEqualTo(32));
        final sidebarScroll = find
            .ancestor(of: all, matching: find.byType(Scrollable))
            .first;
        await tester.scrollUntilVisible(
          key('sidebar-nav-deeper'),
          120,
          scrollable: sidebarScroll,
        );
        expect(key('sidebar-nav-deeper'), findsOneWidget);
        await tester.scrollUntilVisible(
          key('sidebar-nav-deep'),
          -100,
          scrollable: sidebarScroll,
        );
        await tap(tester, key('sidebar-folder-expand-deep'));
        expect(key('sidebar-nav-deeper'), findsNothing);
        await tap(tester, key('sidebar-folder-expand-deep'));
        await tester.scrollUntilVisible(
          key('sidebar-nav-deeper'),
          100,
          scrollable: sidebarScroll,
        );
        expect(key('sidebar-nav-deeper'), findsOneWidget);
        await tester.scrollUntilVisible(
          key('sidebar-nav-deleted'),
          200,
          scrollable: sidebarScroll,
        );
        expect(key('sidebar-nav-deleted').hitTestable(), findsOneWidget);
        await tester.scrollUntilVisible(all, -200, scrollable: sidebarScroll);
        await tap(tester, all);
        final pin = key('swipe-pin');
        expect(pin, findsOneWidget);
        expect(key('note-group-header-pin'), findsOneWidget);
        expect(radius(tester, 'pin').topLeft.x, AppRadii.lg);
        expect(radius(tester, 'pin').bottomLeft.x, AppRadii.lg);
        final noteScroll = find
            .ancestor(of: pin, matching: find.byType(Scrollable))
            .first;
        await tester.scrollUntilVisible(
          key('swipe-today2'),
          150,
          scrollable: noteScroll,
        );
        expect(key('note-group-header-today1'), findsOneWidget);
        expect(key('note-group-header-today2'), findsNothing);
        expect(radius(tester, 'today1').bottomLeft.x, 0);
        expect(radius(tester, 'today2').topLeft.x, 0);
        expect(surface(tester, 'today1'), surface(tester, 'today2'));
        final cs = Theme.of(tester.element(key('swipe-today2'))).colorScheme;
        final base = phone ? cs.surface : cs.surfaceContainerLow;
        expect(
          surface(tester, 'today2').computeLuminance(),
          lessThan(base.computeLuminance()),
        );
        expect(
          FolioTheme.contrastRatio(surface(tester, 'today2'), cs.onSurface),
          greaterThan(4.5),
        );
        final a = tester.getRect(key('note-group-segment-today1'));
        final b = tester.getRect(key('note-group-segment-today2'));
        expect(b.top - a.bottom, closeTo(0, .01));
        await tester.scrollUntilVisible(
          key('swipe-older'),
          180,
          scrollable: noteScroll,
        );
        expect(key('note-group-header-older'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await disposeApp(tester);
      },
    );
  }

  testWidgets(
    'Grouping off and empty folder produce no cards; RTL rows stay usable',
    (tester) async {
      viewport(tester, const Size(1280, 900), 1.5, TargetPlatform.windows);
      final lib = _Library(dark: false, long: true)
        ..defaultGroupBy = 'none'
        ..sidebarWidth = 180;
      addTearDown(lib.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: FolioTheme.build(dark: false, accentId: lib.accent),
          builder: (_, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: app.Home(lib: lib),
        ),
      );
      await tester.pumpAndSettle();
      expect(key('swipe-pin'), findsOneWidget);
      expect(key('note-group-header-pin'), findsNothing);
      expect(key('note-group-segment-pin'), findsNothing);
      final scroll = find
          .ancestor(
            of: key('sidebar-nav-all'),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        key('sidebar-nav-f0'),
        120,
        scrollable: scroll,
      );
      await tap(tester, key('sidebar-nav-f0'));
      expect(find.text('Нет заметок'), findsOneWidget);
      expect(
        find
            .byType(ClipRRect)
            .evaluate()
            .where(
              (e) => e.widget.key.toString().contains('note-group-segment'),
            ),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    },
  );

  testWidgets(
    'Tag grouping and pinned items retain existing groups without duplicates',
    (tester) async {
      viewport(tester, const Size(1440, 1000), 1, TargetPlatform.windows);
      final lib = _Library(dark: false)..defaultGroupBy = 'tags';
      addTearDown(lib.dispose);
      await tester.pumpWidget(app.Folio(lib: lib));
      await tester.pumpAndSettle();
      final labels = tester
          .widgetList<Text>(
            find.byWidgetPredicate(
              (w) =>
                  w is Text &&
                  (w.key is ValueKey) &&
                  (w.key as ValueKey).value.toString().startsWith(
                    'note-group-header-',
                  ),
            ),
          )
          .map((w) => w.data)
          .toList();
      expect(
        labels,
        containsAll([
          'Закреплённые',
          '#идея',
          '#работа',
          '#учёба',
          'Без тегов',
        ]),
      );
      expect(labels.length, labels.toSet().length);
      expect(key('swipe-pin'), findsOneWidget);
      expect(key('swipe-today1'), findsOneWidget);
      expect(key('swipe-yesterday'), findsOneWidget);
      expect(key('note-group-header-today1'), findsOneWidget);
      expect(key('note-group-header-yesterday'), findsNothing);
      expect(surface(tester, 'today1'), surface(tester, 'yesterday'));
      await tap(tester, key('swipe-today1'));
      expect(find.text('План работы на неделю'), findsAtLeastNWidgets(2));
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    },
  );

  final captureDir = Platform.environment['MANGO_CAPTURE_DIR'];
  testWidgets(
    'Capture actual MANGOnotes workspace with synthetic notes',
    (tester) async {
      // Screenshot mode uses a real installed Cyrillic UI font, not test Ahem.
      for (final family in ['Roboto', 'Segoe UI', 'Ahem']) {
        final fontLoader = FontLoader(family);
        for (final filename in [
          'Roboto_400Regular.ttf',
          'Roboto_700Bold.ttf',
        ]) {
          final bytes = File(
            '/usr/share/fonts/truetype/artifacts/roboto/$filename',
          ).readAsBytesSync();
          fontLoader.addFont(Future.value(ByteData.sublistView(bytes)));
        }
        await fontLoader.load();
      }
      final iconLoader = FontLoader('MaterialIcons');
      iconLoader.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await iconLoader.load();
      Future<void> capture(String name, double resolution) async {
        await tester.runAsync(() async {
          await precacheImage(
            const AssetImage(
              'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png',
            ),
            app.captureKey.currentContext!,
          );
        });
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final boundary =
              app.captureKey.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: resolution);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '$captureDir/$name.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final onlySidebar =
          Platform.environment['MANGO_CAPTURE_ONLY_SIDEBAR'] == '1';
      for (final dark in onlySidebar ? <bool>[] : [true, false]) {
        final lib = _Library(dark: dark);
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        tester.view.physicalSize = const Size(1440, 900);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();
        await tap(tester, key('swipe-today1'));
        await capture(
          dark ? 'MANGOnotes-desktop-dark' : 'MANGOnotes-desktop-light',
          1.25,
        );
        await disposeApp(tester);
        lib.dispose();
      }
      final lib = _Library(dark: true);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(app.Folio(lib: lib));
      await tester.pumpAndSettle();
      await capture('MANGOnotes-android-sidebar-dark', 2);
      if (!onlySidebar) {
        await tap(tester, key('sidebar-nav-all'));
        await capture('MANGOnotes-android-groups-dark', 2);
      }
      await disposeApp(tester);
      lib.dispose();
    },
    skip: captureDir == null,
  );
}
