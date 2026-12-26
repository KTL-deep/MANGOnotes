import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/link_utils.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/focus_workspace.dart';

void main() {
  for (final width in [168.0, 320.0]) {
    testWidgets('backlink inspector at $width px and text scale 2', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final lib = Library()..language = 'ru';
      addTearDown(lib.dispose);
      final target = Note(id: 'target', title: 'Цель');
      final text =
          'Очень длинное предложение перед важной ссылкой и текст после упоминания';
      final pos = text.indexOf('важной ссылкой');
      final source = Note(
        id: 'source',
        title: 'Очень длинное название заметки источника',
        blocks: [
          for (var i = 0; i < 5; i++)
            {
              'id': 'b$i',
              'type': 'text',
              'text': text,
              'marks': [
                {'a': pos, 'b': pos + 14, 's': 'note:target'},
              ],
            },
        ],
      );
      lib.notes.addAll([target, source]);
      BacklinkLocation? selected;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: FocusInspector(
              lib: lib,
              note: target,
              jump: (_) {},
              addTag: (_) {},
              removeTag: (_) {},
              openBacklink: (loc) => selected = loc,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final more = find.byKey(const ValueKey('inspector-backlink-more-source'));
      final scroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(more, 120, scrollable: scroll);
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      expect(more.hitTestable(), findsOneWidget);
      await tester.tap(more);
      await tester.pumpAndSettle();
      final last = find.byKey(const ValueKey('inspector-backlink-source-4'));
      await tester.scrollUntilVisible(last, 120, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(last);
      expect(selected?.blockId, 'b4');
      expect(selected?.start, pos);
      expect(tester.takeException(), isNull);
    });
  }
}
