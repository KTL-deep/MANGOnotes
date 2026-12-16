import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/editor/note_find_bar.dart';

void main() {
  testWidgets('find bar exposes navigation, replacement and close', (tester) async {
    String query = '';
    int step = 0;
    (String, bool)? result;
    var closed = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: NoteFindBar(
          russian: false,
          count: 3,
          index: 1,
          onQuery: (value) => query = value,
          onStep: (value) => step = value,
          onReplace: (value, all) => result = (value, all),
          onClose: () => closed = true,
        ),
      ),
    ));
    await tester.enterText(find.byType(TextField).first, 'тест');
    expect(query, 'тест');
    expect(find.text('2/3'), findsOneWidget);
    await tester.tap(find.byTooltip('Previous match'));
    expect(step, -1);
    await tester.tap(find.byTooltip('Show replacement'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).last, 'пример');
    await tester.tap(find.text('Replace all'));
    expect(result, ('пример', true));
    await tester.tap(find.byTooltip('Close search'));
    expect(closed, true);
  });
}
