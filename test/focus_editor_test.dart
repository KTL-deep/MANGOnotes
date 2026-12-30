import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/theme.dart';

Map<String, dynamic> paragraph(
  String id,
  String text, {
  bool heading = false,
}) => {
  'id': id,
  'type': 'text',
  'text': text,
  'marks': [
    if (heading) {'a': 0, 'b': text.length, 's': 'heading'},
  ],
};

Future<NoteEditorState> openEditor(
  WidgetTester tester,
  Note note, {
  required Size size,
  bool dark = false,
  String accent = 'amber',
  TargetPlatform? platform,
  ValueChanged<String?>? onSection,
  bool inlineTags = true,
  double scale = 1,
  double inset = 0,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewInsets = FakeViewPadding(bottom: inset);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetViewInsets);
  final lib = Library()
    ..language = 'ru'
    ..autoCorrect = false;
  addTearDown(lib.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: FolioTheme.build(
        dark: dark,
        accentId: accent,
      ).copyWith(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: NoteEditor(
          note: note,
          lib: lib,
          changed: () {},
          showInlineTags: inlineTags,
          onActiveSectionChanged: onSection,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.state<NoteEditorState>(find.byType(NoteEditor));
}

void main() {
  for (final phone in [false, true]) {
    for (final dark in [false, true]) {
      for (final preset in FolioTheme.accents) {
        testWidgets(
          'Natural tone ${preset.id} quote and checklist phone=$phone dark=$dark',
          (tester) async {
            final quote = paragraph('natural-quote', 'Цитата')..['quote'] = true;
            final task = paragraph('natural-task', 'Задача')
              ..['type'] = 'check'
              ..['done'] = true;
            final note = Note(
              id: 'natural-tone-note', title: 'Палитра', blocks: [quote, task],
            );
            await openEditor(
              tester, note,
              size: phone ? const Size(390, 844) : const Size(1400, 900),
              dark: dark,
              accent: preset.id,
              platform: phone ? TargetPlatform.android : TargetPlatform.windows,
            );
            final theme = FolioTheme.build(dark: dark, accentId: preset.id);
            final cs = theme.colorScheme;
            final quoteDecoration = tester.widget<Container>(
              find.byKey(const ValueKey('quote-natural-quote')),
            ).decoration! as BoxDecoration;
            final rule = (quoteDecoration.border! as Border).left;
            final tinted = Color.alphaBlend(
              cs.primary.withValues(alpha: dark ? .14 : .09), cs.surface,
            );
            expect(rule.width, 4);
            expect(rule.color, cs.primary);
            expect(FolioTheme.contrastRatio(rule.color, tinted), greaterThanOrEqualTo(3));
            final checkbox = tester.widget<Checkbox>(find.byType(Checkbox));
            expect(checkbox.value, isTrue);
            expect(checkbox.activeColor, cs.primary);
            expect(checkbox.checkColor, cs.onPrimary);
            expect(FolioTheme.contrastRatio(checkbox.checkColor!, checkbox.activeColor!),
                greaterThanOrEqualTo(4.5));
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final phone in [false, true]) {
    for (final dark in [false, true]) {
      testWidgets(
        'Headings keep the text axis; only quotes have a theme accent rule '
        '(phone: $phone, dark: $dark)',
        (tester) async {
          final first = paragraph(
            'head',
            'Основные направления',
            heading: true,
          );
          final next = paragraph('next', 'Следующие шаги', heading: true);
          final body = paragraph('body', 'Обычный текст');
          final quote = paragraph('quote', 'Цитата')..['quote'] = true;
          final note = Note(
            id: 'aligned-heading',
            title: 'План',
            blocks: [first, body, quote, next],
          );
          final editor = await openEditor(
            tester,
            note,
            size: phone ? const Size(390, 844) : const Size(1400, 900),
            dark: dark,
            accent: 'blue',
            platform: phone ? TargetPlatform.android : TargetPlatform.windows,
          );
          Finder field(TextEditingController c) => find.byWidgetPredicate(
            (w) => w is TextField && w.controller == c,
          );
          final title = field(editor.title);
          final heading = field(editor.controller(first));
          final followingHeading = field(editor.controller(next));
          final paragraphField = field(editor.controller(body));
          final textLeft = tester.getTopLeft(title).dx;
          expect(tester.getTopLeft(heading).dx, closeTo(textLeft, .01));
          expect(
            tester.getTopLeft(followingHeading).dx,
            closeTo(textLeft, .01),
          );
          expect(tester.getTopLeft(paragraphField).dx, closeTo(textLeft, .01));

          final quoteWidget = find.byKey(const ValueKey('quote-quote'));
          final decoration =
              tester.widget<Container>(quoteWidget).decoration!
                  as BoxDecoration;
          final quoteTheme = FolioTheme.build(dark: dark, accentId: 'blue');
          final quoteTint = quoteTheme.colorScheme.primary.withValues(
            alpha: dark ? .14 : .09,
          );
          final quoteStroke = FolioTheme.accentStrokeColor(
            quoteTheme,
            Color.alphaBlend(quoteTint, quoteTheme.colorScheme.surface),
          );
          expect(
            (decoration.border! as Border).left,
            BorderSide(width: 4, color: quoteStroke),
          );
          expect(tester.getTopLeft(quoteWidget).dx, closeTo(textLeft, .01));
          expect(
            find.byWidgetPredicate(
              (w) =>
                  w is Container &&
                  w.decoration is BoxDecoration &&
                  ((w.decoration! as BoxDecoration).border is Border) &&
                  ((w.decoration! as BoxDecoration).border! as Border)
                          .left
                          .color ==
                      (quoteStroke) &&
                  ((w.decoration! as BoxDecoration).border! as Border)
                          .left
                          .width ==
                      4,
            ),
            findsOneWidget,
          );

          final chevron = find.byKey(const ValueKey('collapse-head'));
          final mouse = phone
              ? null
              : await tester.createGesture(kind: PointerDeviceKind.mouse);
          if (mouse != null) {
            expect(chevron, findsNothing);
            await mouse.addPointer(location: tester.getCenter(heading));
            await tester.pumpAndSettle();
          }
          expect(chevron.hitTestable(), findsOneWidget);
          expect(tester.getTopRight(chevron).dx, lessThanOrEqualTo(textLeft));
          expect(tester.getTopLeft(heading).dx, closeTo(textLeft, .01));
          await tester.tap(chevron);
          await tester.pumpAndSettle();
          if (mouse != null) {
            await mouse.removePointer();
            await tester.pumpAndSettle();
          }
          expect(first['collapsed'], isTrue);
          expect(paragraphField, findsNothing);
          expect(quoteWidget, findsNothing);
          expect(tester.getTopLeft(heading).dx, closeTo(textLeft, .01));
          expect(chevron.hitTestable(), findsOneWidget);
          await tester.tap(chevron);
          await tester.pumpAndSettle();
          expect(first['collapsed'], isFalse);
          expect(paragraphField, findsOneWidget);
          expect(quoteWidget, findsOneWidget);
          expect(tester.getTopLeft(heading).dx, closeTo(textLeft, .01));

          final continuous = find.byKey(
            const ValueKey('continuous-document-mode'),
          );
          expect(continuous, findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
    testWidgets('Continuous editing still saves regular text (phone: $phone)', (
      tester,
    ) async {
      final note = Note(
        id: 'continuous',
        title: 'Обычная заметка',
        blocks: [paragraph('a', 'Первая строка'), paragraph('b', 'Вторая')],
      );
      await openEditor(
        tester,
        note,
        size: phone ? const Size(390, 844) : const Size(1400, 900),
        dark: phone,
      );
      final continuous = find.byKey(const ValueKey('continuous-document-mode'));
      await tester.ensureVisible(continuous);
      await tester.pumpAndSettle();
      await tester.tap(continuous);
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('continuous-document-field'));
      await tester.enterText(field, 'Первая строка\nОбновлено');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Применить'));
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(note.blocks.map((b) => b['text']), ['Первая строка', 'Обновлено']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Desktop Focus centers the document and preserves selection on quick format',
    (tester) async {
      final note = Note(
        id: 'desktop',
        title: 'Идеи для проекта',
        blocks: [
          paragraph('a', 'Основные направления', heading: true),
          paragraph('b', 'Решение'),
        ],
      );
      final editor = await openEditor(
        tester,
        note,
        size: const Size(1400, 900),
        inlineTags: false,
      );
      final shelf = find.byKey(const ValueKey('editor-toolbar'));
      final title = find.byWidgetPredicate(
        (w) => w is TextField && w.controller == editor.title,
      );
      expect(
        tester.getBottomLeft(shelf).dy,
        lessThan(tester.getTopLeft(title).dy),
      );
      expect(tester.getCenter(title).dx, closeTo(700, 1));
      expect(tester.getSize(title).width, lessThanOrEqualTo(820));
      expect(find.byKey(const ValueKey('focus-heading-a')), findsNothing);
      expect(find.byKey(const ValueKey('editor-tags-bar')), findsNothing);
      final body = editor.controller(note.blocks.last);
      editor.focus('b').requestFocus();
      await tester.pump();
      body.selection = const TextSelection(baseOffset: 0, extentOffset: 4);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('focus-bold')));
      await tester.pumpAndSettle();
      expect(body.marks, [
        {'a': 0, 'b': 4, 's': 'bold'},
      ]);
      expect(editor.focus('b').hasFocus, isTrue);
      expect(
        body.selection,
        const TextSelection(baseOffset: 0, extentOffset: 4),
      );
      editor.addTag('Проект, #проект');
      await tester.pump();
      expect(note.tags, '#проект');
      editor.removeTag('Проект');
      await tester.pump();
      expect(note.tags, isEmpty);
      editor.undo();
      await tester.pumpAndSettle();
      expect(note.tags, '#проект');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Graphite mobile shelf stays above the keyboard with a scrollable tool strip',
    (tester) async {
      final note = Note(
        id: 'phone',
        title: 'Идеи',
        blocks: [paragraph('a', 'Текст')],
      );
      await openEditor(
        tester,
        note,
        size: const Size(320, 640),
        dark: true,
        inset: 274,
        scale: 1.15,
      );
      final shelf = find.byKey(const ValueKey('editor-toolbar'));
      expect(tester.getBottomLeft(shelf).dy, lessThanOrEqualTo(640 - 274));
      expect(tester.getTopLeft(shelf).dy, greaterThan(240));
      expect(find.byKey(const ValueKey('editor-tags-bar')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('focus-format')));
      await tester.pumpAndSettle();
      final heading = find.byKey(const ValueKey('focus-style-heading'));
      expect(heading.hitTestable(), findsOneWidget);
      expect(tester.getRect(heading).bottom, lessThan(640 - 274));
      expect(find.byKey(const ValueKey('format-panel')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(2, 60));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('editor-text-tools')), findsNothing);
      expect(find.byKey(const ValueKey('editor-tools-scroll')), findsOneWidget);
      for (final id in [
        'focus-insert',
        'focus-find',
        'focus-undo',
        'focus-redo',
        'continuous-document-mode',
      ]) {
        expect(find.byKey(ValueKey(id)), findsOneWidget);
      }
      await tester.ensureVisible(find.byKey(const ValueKey('focus-find')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('focus-find')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Закрыть поиск'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Table controls remain usable after the document scrolls to a new task',
    (tester) async {
      final originalTable = <String, dynamic>{
        'id': 'existing-table',
        'type': 'table',
        'cells': [
          ['A', 'B'],
          ['C', 'D'],
        ],
      };
      final note = Note(
        id: 'table-scroll',
        title: 'План',
        blocks: [
          paragraph('a', 'Раздел', heading: true),
          originalTable,
          for (var i = 0; i < 20; i++) paragraph('text-$i', 'Абзац $i'),
        ],
      );
      final editor = await openEditor(tester, note, size: const Size(782, 400));
      editor.add('check');
      await tester.pumpAndSettle();
      editor.add('table');
      await tester.pumpAndSettle();

      final cell = find.byKey(const ValueKey('existing-table-0-0'));
      final menu = find.byKey(const ValueKey('tbl-menu-existing-table'));
      expect(menu.hitTestable(), findsNothing);
      await tester.ensureVisible(cell);
      await tester.pumpAndSettle();
      await tester.tap(cell);
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('tbl-add-row-existing-table'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(originalTable['cells'], hasLength(3));

      await tester.ensureVisible(cell);
      await tester.pumpAndSettle();
      await tester.tap(cell);
      await tester.pumpAndSettle();
      final column = find.byKey(const ValueKey('tbl-add-col-existing-table'));
      await tester.ensureVisible(column);
      await tester.tap(column);
      await tester.pumpAndSettle();
      expect(originalTable['cells'], everyElement(hasLength(3)));
      expect(note.blocks.last['cells'], hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Outline follows the reading viewport and skips folded sections',
    (tester) async {
      final active = <String?>[];
      final parent = paragraph('parent', 'Section one', heading: true);
      final nested = paragraph('child', 'Section one: detail', heading: true);
      (nested['marks'] as List).single['s'] = 'subheading';
      final last = paragraph('last', 'Section two', heading: true);
      final note = Note(
        id: 'scrollspy',
        title: 'Notebook',
        blocks: [
          for (var i = 0; i < 10; i++) paragraph('intro-$i', 'Intro line'),
          parent,
          for (var i = 0; i < 16; i++)
            paragraph('body-$i', 'Example paragraph'),
          nested,
          for (var i = 0; i < 14; i++)
            paragraph('detail-$i', 'Detail paragraph'),
          last,
          for (var i = 0; i < 12; i++) paragraph('outro-$i', 'Last section'),
        ],
      );
      final editor = await openEditor(
        tester,
        note,
        size: const Size(1100, 500),
        onSection: active.add,
      );
      final scroll = find
          .descendant(
            of: find.byType(NoteEditor),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is SingleChildScrollView &&
                  w.controller != null &&
                  w.scrollDirection == Axis.vertical,
            ),
          )
          .first;
      Finder field(Map<String, dynamic> block) {
        final c = editor.controller(block);
        return find.byWidgetPredicate(
          (w) => w is TextField && w.controller == c,
        );
      }

      Future<void> wheel(double dy) async {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            kind: PointerDeviceKind.mouse,
            position: tester.getCenter(scroll),
            scrollDelta: Offset(0, dy),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> readAt(Map<String, dynamic> block, {double inset = 44}) =>
          wheel(
            tester.getTopLeft(field(block)).dy -
                tester.getTopLeft(scroll).dy -
                inset,
          );

      expect(active, [null]);
      await readAt(parent);
      expect(active, [null, 'parent']);
      await wheel(20);
      expect(active, [null, 'parent']);
      await readAt(nested);
      expect(active, [null, 'parent', 'child']);
      await wheel(2000);
      expect(active.last, 'last');
      await wheel(-4000);
      expect(active.last, isNull);

      editor.toggleCollapse(parent);
      await tester.pumpAndSettle();
      expect(field(nested), findsNothing);
      final afterFold = active.length;
      // The next sibling now sits immediately after the folded heading.
      // Keep that sibling below the reading line.
      await readAt(parent, inset: 95);
      expect(active.last, 'parent');
      expect(active.skip(afterFold), isNot(contains('child')));
      editor.focusSection('child');
      await tester.pumpAndSettle();
      expect(parent['collapsed'], isFalse);
      expect(
        active.last,
        'child',
        reason:
            'events=$active viewport=${tester.getRect(scroll)} '
            'heading=${tester.getRect(field(nested))} '
            'focus=${editor.focus('child').hasFocus}',
      );

      note.locked = true;
      editor.recordChange();
      await tester.pumpAndSettle();
      expect(active.last, isNull);
      final afterLock = active.length;
      await wheel(2000);
      expect(active, hasLength(afterLock));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Outline jumps work even when a short note cannot scroll', (
    tester,
  ) async {
    final active = <String?>[];
    final short = Note(
      id: 'short',
      title: 'Short note',
      blocks: [
        paragraph('one', 'First', heading: true),
        paragraph('two', 'Second', heading: true),
        paragraph('body', 'More'),
      ],
    );
    final editor = await openEditor(
      tester,
      short,
      size: const Size(900, 850),
      onSection: active.add,
    );
    editor.focusSection('two');
    await tester.pumpAndSettle();
    expect(active.last, 'two');
    final replacement = Note(
      id: 'next-note',
      title: 'Replacement',
      blocks: [paragraph('next-id', 'New section', heading: true)],
    );
    final nextActive = <String?>[];
    await openEditor(
      tester,
      replacement,
      size: const Size(900, 850),
      onSection: nextActive.add,
    );
    expect(nextActive, ['next-id']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Outline jumps preserve unrelated folds and locked notes reject tag edits',
    (tester) async {
      final note = Note(
        id: 'outline',
        title: 'Проект',
        blocks: [
          paragraph('one', 'Первая', heading: true)..['collapsed'] = true,
          paragraph('child1', 'А'),
          paragraph('two', 'Вторая', heading: true)..['collapsed'] = true,
          paragraph('child2', 'Б'),
        ],
      );
      final editor = await openEditor(tester, note, size: const Size(964, 720));
      editor.focusSection('child2');
      await tester.pumpAndSettle();
      expect(note.blocks.first['collapsed'], isTrue);
      expect(note.blocks[2]['collapsed'], isFalse);
      expect(editor.focus('child2').hasFocus, isTrue);
      note.locked = true;
      editor.addTag('#тест');
      expect(note.tags, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
