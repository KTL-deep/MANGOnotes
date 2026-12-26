import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/ui/theme.dart';
import 'package:folio/ui/webdav_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _explanation =
    'Укажите HTTPS-адрес папки или файла и пароль приложения. Проверка и '
    'закрытие настроек не меняют действующее подключение. Защищённые заметки '
    'остаются на устройстве.';

Finder _field(String id) => find.byKey(ValueKey('webdav-$id-input'));

void _expectSpacing(WidgetTester tester) {
  final explanation = find.text(_explanation);
  final entries = [
    (_field('url'), 'HTTPS-адрес WebDAV'),
    (_field('user'), 'Имя пользователя'),
    (_field('password'), 'Пароль приложения'),
  ];
  final data = find.byKey(const ValueKey('webdav-resolved-url'));
  expect(explanation, findsOneWidget);
  expect(data, findsOneWidget);

  Finder preceding = explanation;
  for (final (field, text) in entries) {
    final floatingLabel = find.descendant(of: field, matching: find.text(text));
    expect(floatingLabel, findsOneWidget);
    final previousBottom = tester.getRect(preceding).bottom;
    // Test both the input's measured box and the floated label (which
    // can paint above the top of its outline). Merely checking for a
    // RenderFlex overflow would miss the original overlap.
    expect(
      tester.getRect(field).top - previousBottom,
      greaterThanOrEqualTo(12),
    );
    expect(
      tester.getRect(floatingLabel).top - previousBottom,
      greaterThanOrEqualTo(4),
    );
    preceding = field;
  }
  expect(
    tester.getRect(data).top - tester.getRect(preceding).bottom,
    greaterThanOrEqualTo(12),
  );
}

void main() {
  // Use the same theme and outlined fields as the Settings dialog/sheet. Test
  // the populated account because its labels float above the field content.
  for (final (label, size, scale, padding, platform) in [
    ('desktop', const Size(729, 483), 1.0, 30.0, TargetPlatform.windows),
    (
      'compact Android',
      const Size(320, 640),
      1.5,
      16.0,
      TargetPlatform.android,
    ),
    (
      'large Android text',
      const Size(360, 800),
      2.0,
      16.0,
      TargetPlatform.android,
    ),
  ]) {
    for (final dark in [false, true]) {
      testWidgets('WebDAV floating labels have room ($label, dark: $dark)', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final lib = Library()
          ..language = 'ru'
          ..webDavUrl =
              'https://cloud.example/remote.php/dav/files/demo/MANGOnotes/sync-v2.folio'
          ..webDavUser = 'demo'
          ..webDavPassword = 'synthetic-password';
        addTearDown(lib.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: FolioTheme.build(
              dark: dark,
              accentId: 'amber',
            ).copyWith(platform: platform),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.symmetric(horizontal: padding),
                child: WebDavSettings(library: lib),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        _expectSpacing(tester);
        // Every input remains accessible through the existing scroll view.
        for (final field in [
          _field('url'),
          _field('user'),
          _field('password'),
        ]) {
          await tester.ensureVisible(field);
          await tester.pumpAndSettle();
          expect(field.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      });
    }
  }
  for (final (name, width, menu) in [
    ('desktop settings dialog', 1280.0, 'workspace-more-menu'),
    ('phone settings sheet', 360.0, 'folders-more-menu'),
  ]) {
    testWidgets('Real $name opens the separated WebDAV inputs', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final lib = Library()
        ..language = 'ru'
        ..theme = 'dark'
        ..webDavUrl = 'https://cloud.example/notes/sync-v2.folio'
        ..webDavUser = 'demo'
        ..webDavPassword = 'synthetic-password'
        ..webDavSyncOnStartup = false;
      addTearDown(lib.dispose);
      await tester.pumpWidget(app.Folio(lib: lib));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(menu)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Настройки').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-dialog')), findsOneWidget);
      _expectSpacing(tester);
      await tester.ensureVisible(_field('url'));
      await tester.pumpAndSettle();
      expect(_field('url').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      Navigator.of(
        tester.element(find.byKey(const ValueKey('settings-dialog'))),
      ).pop();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-dialog')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
