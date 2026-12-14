import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:folio/ui/swipeable_note_tile.dart';

void main() {
  testWidgets('note swipe actions are circular and delete is rightmost', (
    tester,
  ) async {
    final open = ValueNotifier<String?>(null);
    addTearDown(open.dispose);
    String? action;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              height: 64,
              child: SwipeableNoteTile(
                noteId: 'test',
                enabled: true,
                isPinned: true,
                pinLabel: 'Unpin',
                moveLabel: 'Move',
                shareLabel: 'Share',
                deleteLabel: 'Delete',
                activeOpenId: open,
                onPin: () => action = 'unpin',
                onMove: () => action = 'move',
                onShare: () => action = 'share',
                onDelete: () => action = 'delete',
                child: const ColoredBox(
                  color: Colors.white,
                  child: Center(child: Text('Note')),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final tile = find.byType(SwipeableNoteTile);
    await tester.drag(tile, const Offset(-100, 0));
    await tester.pumpAndSettle();
    final share = find.byKey(const ValueKey('swipe-share-test'));
    final move = find.byKey(const ValueKey('swipe-move-test'));
    final delete = find.byKey(const ValueKey('swipe-delete-test'));
    expect(tester.getCenter(share).dx, lessThan(tester.getCenter(move).dx));
    expect(tester.getCenter(move).dx, lessThan(tester.getCenter(delete).dx));
    for (final finder in [share, move, delete]) {
      expect(tester.widget<InkWell>(finder).customBorder, isA<CircleBorder>());
    }

    await tester.tap(move);
    await tester.pumpAndSettle();
    expect(action, 'move');
    await tester.drag(tile, const Offset(80, 0));
    await tester.pumpAndSettle();
    final pin = find.byKey(const ValueKey('swipe-pin-test'));
    expect(tester.widget<InkWell>(pin).customBorder, isA<CircleBorder>());
    await tester.tap(pin);
    expect(action, 'unpin');
    await tester.pumpAndSettle();
  });

  testWidgets(
    'selection swipe hides single-note share but keeps bulk actions',
    (tester) async {
      final open = ValueNotifier<String?>(null);
      addTearDown(open.dispose);
      final actions = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 64,
                child: SwipeableNoteTile(
                  noteId: 'selected',
                  enabled: true,
                  isPinned: false,
                  showShare: false,
                  pinLabel: 'Pin selected',
                  moveLabel: 'Move selected',
                  shareLabel: 'Share',
                  deleteLabel: 'Delete selected',
                  activeOpenId: open,
                  onPin: () => actions.add('pin'),
                  onMove: () => actions.add('move'),
                  onShare: () => actions.add('share'),
                  onDelete: () => actions.add('delete'),
                  child: const ColoredBox(
                    color: Colors.white,
                    child: Center(child: Text('Selected note')),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final tile = find.byType(SwipeableNoteTile);
      await tester.drag(tile, const Offset(-90, 0));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('swipe-share-selected')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('swipe-move-selected')));
      await tester.pumpAndSettle();
      await tester.drag(tile, const Offset(80, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swipe-pin-selected')));
      expect(actions, ['move', 'pin']);
    },
  );
}
