import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/smart_folder_rules.dart';
import 'package:folio/data/tag_tone.dart';
import 'package:folio/library.dart';
import 'package:folio/main.dart' as app;
import 'package:folio/models.dart';
import 'package:folio/ui/tag_pill.dart';

const _tag = '#проект';
const _noteId = 'color-fixture';
const _filename = 'tag-color-test';

class _ColorFixture extends Library {
  _ColorFixture({required bool dark}) {
    language = 'ru';
    theme = dark ? 'dark' : 'light';
    defaultGroupBy = 'none';
    folders.add(Folder(id: 'work', name: 'Работа'));
    notes.add(
      Note(
        id: _noteId,
        folder: 'work',
        title: 'Пробная заметка',
        tags: _tag,
        blocks: [
          {
            'id': 'sample-body',
            'type': 'text',
            'text': 'Цвет не меняет заметку.',
          },
        ],
      ),
    );
  }

  final choices = <String, TagTone>{};

  @override
  TagTone? tagColorFor(String tag) => choices[TagUtils.normalize(tag)];

  @override
  Future<void> setTagColor(String tag, TagTone? tone) async {
    final key = TagUtils.normalize(tag);
    if (tone == null) {
      choices.remove(key);
    } else {
      choices[key] = tone;
    }
    notifyListeners();
  }

  @override
  Future<void> preference(String key, String value) async {
    if (key == 'showOutline') showOutline = value == 'true';
    notifyListeners();
  }
}

Finder _k(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void _expectTone(
  WidgetTester tester,
  Finder pill, {
  required bool dark,
  TagTone? tone,
}) {
  expect(pill, findsOneWidget);
  final palette = TagColors.forTag(_tag, dark: dark, tone: tone);
  final text = find.descendant(
    of: pill,
    matching: find.text(_tag.substring(1)),
  );
  expect(tester.widget<Text>(text).style!.color, palette.label);
  final boxes = tester
      .widgetList<DecoratedBox>(
        find.descendant(of: pill, matching: find.byType(DecoratedBox)),
      )
      .map((box) => box.decoration)
      .whereType<BoxDecoration>();
  expect(
    boxes.any((b) => b.color == palette.dot && b.shape == BoxShape.circle),
    isTrue,
  );
  expect(
    boxes.any((b) => b.color == palette.background && b.borderRadius != null),
    isTrue,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Tag tone and auto reset survive reopening a real local database',
    () async {
      final tmp = await Directory.systemTemp.createTemp(_filename);
      var lib = Library();
      try {
        await lib.open(directory: tmp.path);
        final note = Note(
          id: _noteId,
          folder: 'notes',
          title: 'Заметка',
          tags: '#проект #другое',
        );
        await lib.db.put(note.id, 'note', note.json());
        final before = await lib.db.query(
          "SELECT payload FROM records WHERE kind='note'",
        );
        await lib.setTagColor('  ##ПРОЕКТ  ', TagTone.rose);
        await lib.setTagColor('#другое', TagTone.denim);
        expect(lib.tagColorFor(_tag), TagTone.rose);
        expect(
          await lib.db.query(
            "SELECT id FROM settings WHERE id GLOB 'tagColor:*'",
          ),
          everyElement(isNot(contains('проект'))),
        );
        expect(
          await lib.db.query("SELECT payload FROM records WHERE kind='note'"),
          before,
        );
        lib.dispose();

        lib = Library();
        await lib.open(directory: tmp.path);
        expect(lib.tagColorFor('Проект'), TagTone.rose);
        expect(lib.tagColorFor('#другое'), TagTone.denim);
        expect(lib.notes.single.tags, '#проект #другое');
        await lib.setTagColor(_tag, null);
        lib.dispose();

        lib = Library();
        await lib.open(directory: tmp.path);
        expect(lib.tagColorFor(_tag), isNull);
        expect(lib.tagColorFor('#другое'), TagTone.denim);
        expect(lib.notes.single.tags, '#проект #другое');
        expect(
          await lib.db.query("SELECT payload FROM records WHERE kind='note'"),
          before,
        );
      } finally {
        lib.dispose();
        await tmp.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );

  for (final (phone, dark) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    testWidgets(
      'Existing tag recolor stays consistent in every pane (phone: $phone, dark: $dark)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = phone
            ? const Size(390, 844)
            : const Size(1280, 800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final lib = _ColorFixture(dark: dark);
        addTearDown(lib.dispose);
        await tester.pumpWidget(app.Folio(lib: lib));
        await tester.pumpAndSettle();

        final sidebar = _k('sidebar-tag-$_tag');
        final editor = _k('editor-tag-$_tag');
        final inspector = _k('inspector-tag-$_tag');
        final auto = TagColors.forTag(_tag, dark: dark);
        final manual = [TagTone.rose, TagTone.coral].firstWhere(
          (tone) => TagColors.forTag(_tag, dark: dark, tone: tone) != auto,
        );
        _expectTone(tester, sidebar, dark: dark);
        if (!phone) {
          await _tap(tester, _k('swipe-$_noteId'));
          await _tap(tester, _k('inspector-toggle'));
          _expectTone(tester, inspector, dark: dark);
          // Windows already has a context menu for tags.
          await tester.tap(
            sidebar,
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await tester.pumpAndSettle();
          await _tap(tester, find.text('Цвет тега…'));
        } else {
          // A visible palette button does not require guessing a gesture.
          await _tap(tester, _k('tag-colors'));
          await _tap(tester, _k('choose-tag-color-$_tag'));
        }

        expect(find.text('Цвет тега $_tag'), findsOneWidget);
        expect(find.byType(SimpleDialogOption), findsNWidgets(9));
        await _tap(tester, _k('tag-color-${manual.name}'));
        expect(lib.choices, {_tag: manual});
        expect(lib.notes.single.tags, _tag);
        _expectTone(tester, sidebar, dark: dark, tone: manual);

        if (phone) {
          await _tap(tester, find.text('Работа').first);
          await _tap(tester, _k('swipe-$_noteId'));
          _expectTone(tester, editor, dark: dark, tone: manual);
          await _tap(tester, _k('note-more-menu'));
          await _tap(tester, find.text('Структура и теги'));
        } else {
          // Docked inspector takes the editor's inline tags out of the layout.
          _expectTone(tester, inspector, dark: dark, tone: manual);
          await _tap(tester, _k('inspector-toggle'));
          _expectTone(tester, editor, dark: dark, tone: manual);
          await _tap(tester, _k('inspector-toggle'));
        }
        _expectTone(tester, inspector, dark: dark, tone: manual);

        final inspectorLabel = find.descendant(
          of: inspector,
          matching: find.text(_tag.substring(1)),
        );
        await tester.ensureVisible(inspectorLabel);
        if (phone) {
          await tester.longPress(inspectorLabel);
        } else {
          await tester.tap(
            inspectorLabel,
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
        }
        await tester.pumpAndSettle();
        await _tap(tester, _k('tag-color-auto'));
        expect(lib.choices, isEmpty);
        expect(lib.notes.single.tags, _tag);
        _expectTone(tester, inspector, dark: dark);

        await _tap(tester, _k(phone ? 'close-inspector' : 'inspector-toggle'));
        _expectTone(tester, editor, dark: dark);
        if (!phone) _expectTone(tester, sidebar, dark: dark);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(
        phone ? TargetPlatform.android : TargetPlatform.windows,
      ),
    );
  }
}
