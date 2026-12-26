import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models.dart';

import 'focus_editor_test.dart' show openEditor, paragraph;

Map<String, dynamic> item(
  String id,
  String text,
  String kind, {
  int indent = 0,
}) => paragraph(id, text)
  ..addAll({
    if (kind == 'check') ...{'type': 'check', 'done': false} else 'list': kind,
    'indent': indent,
  });

Finder outer(String id) => find.byWidgetPredicate(
  (w) =>
      w is KeyedSubtree && w.key is ValueKey && (w.key as ValueKey).value == id,
);
Finder field(String id) =>
    find.descendant(of: outer(id), matching: find.byType(TextField));
Rect content(WidgetTester tester, String id) {
  final padding = tester.widget<KeyedSubtree>(outer(id)).child as Padding;
  return tester.getRect(find.byWidget(padding.child!));
}

void expectGap(WidgetTester tester, String before, String after, double gap) {
  expect(
    tester.getRect(outer(after)).top - content(tester, before).bottom,
    closeTo(gap, .01),
    reason: '$before → $after',
  );
}

void main() {
  for (final phone in [false, true]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('List gaps stay compact: phone=$phone scale=$scale', (
        tester,
      ) async {
        final nestedText = List.filled(12, 'Длинный вложенный пункт').join(' ');
        final nested = item('nested', nestedText, 'bullet', indent: 1)
          ..['marks'] = [
            {'a': 0, 'b': 7, 's': 'bold'},
          ];
        final check = item('c1', 'Да', 'check');
        final note = Note(
          id: 'lists',
          title: 'План',
          blocks: [
            paragraph('p1', 'Абзац'),
            paragraph('p2', 'Абзац'),
            item('b1', 'Пункт', 'bullet'),
            nested,
            item('n1', 'Раз', 'number'),
            item('n2', 'Два', 'number'),
            check,
            item('c2', 'Нет', 'check'),
            paragraph('p3', 'Абзац'),
            paragraph('p4', 'Абзац'),
          ],
        );
        await openEditor(
          tester,
          note,
          size: phone
              ? Size(scale == 2 ? 360 : 320, 800)
              : const Size(1400, 900),
          platform: phone ? TargetPlatform.android : TargetPlatform.windows,
          scale: scale,
        );
        final original = jsonEncode(note.blocks);
        for (final pair in [
          ('b1', 'nested'),
          ('nested', 'n1'),
          ('n1', 'n2'),
          ('n2', 'c1'),
          ('c1', 'c2'),
        ]) {
          expectGap(tester, pair.$1, pair.$2, 3);
        }
        expectGap(tester, 'p1', 'p2', phone ? 7 : 10);
        expectGap(tester, 'c2', 'p3', 13);
        expectGap(tester, 'p3', 'p4', phone ? 7 : 10);
        expect(content(tester, 'nested').left - content(tester, 'b1').left, 20);
        expect(
          tester.getSize(field('nested')).height,
          greaterThan(tester.getSize(field('b1')).height),
        );
        expect(tester.widget<TextField>(field('b1')).style!.height, 1.25);
        expect(
          tester.widget<TextField>(field('p1')).style!.height,
          phone ? 1.32 : 1.38,
        );
        expect(jsonEncode(note.blocks), original);
        final checkbox = find.descendant(
          of: outer('c1'),
          matching: find.byType(Checkbox),
        );
        await tester.ensureVisible(checkbox);
        await tester.pumpAndSettle();
        expect(tester.getSize(checkbox), const Size(28, 25));
        expect(checkbox.hitTestable(), findsOneWidget);
        await tester.tap(checkbox);
        await tester.pumpAndSettle();
        expect(check['done'], true);
        final expected = jsonDecode(original) as List;
        (expected.firstWhere((b) => b['id'] == 'c1') as Map)['done'] = true;
        expect(jsonDecode(jsonEncode(note.blocks)), expected);
        expect(tester.takeException(), isNull);
      });
    }
  }
  for (final phone in [false, true]) {
    for (final kind in ['bullet', 'number', 'check']) {
      testWidgets(
        'Enter continues compact $kind list without changing previous formatting: phone=$phone',
        (tester) async {
          final first = item('first', 'Текст', kind, indent: 1)
            ..['marks'] = [
              {'a': 0, 'b': 5, 's': 'bold'},
            ];
          final note = Note(
            id: 'enter',
            title: 'Список',
            blocks: [first, item('last', 'Конец', kind, indent: 1)],
          );
          final editor = await openEditor(
            tester,
            note,
            size: phone ? const Size(360, 800) : const Size(1400, 900),
            platform: phone ? TargetPlatform.android : TargetPlatform.windows,
          );
          await tester.tap(field('first'));
          editor.controller(first).selection = const TextSelection.collapsed(
            offset: 5,
          );
          await tester.pumpAndSettle();
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: 'Текст\n',
              selection: TextSelection.collapsed(offset: 6),
            ),
          );
          await tester.pumpAndSettle();
          expect(note.blocks.length, 3);
          expect(note.blocks[1]['indent'], 1);
          expect(note.blocks[1]['type'], first['type']);
          expect(note.blocks[1]['list'], first['list']);
          expect(first['text'], 'Текст');
          expect(first['marks'], [
            {'a': 0, 'b': 5, 's': 'bold'},
          ]);
          expectGap(tester, 'first', note.blocks[1]['id'] as String, 3);
          expectGap(tester, note.blocks[1]['id'] as String, 'last', 3);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
