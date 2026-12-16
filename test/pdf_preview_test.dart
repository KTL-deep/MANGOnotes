import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/platform.dart';
import 'package:folio/ui/pdf_preview.dart';

const image = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGP4DwQACfsD/fteaysAAAAASUVORK5CYII=';

void main() {
  testWidgets('PDF is lazy, opens at full size and supports page navigation', (tester) async {
    final requests = <Map<String, dynamic>>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler(Native.channel, (message) async {
      final request = jsonDecode(message!);
      expect(request['method'], 'renderPdfPage');
      requests.add(Map<String, dynamic>.from(request['args']));
      return jsonEncode({'value': {'pageCount': 3, 'data': image}});
    });
    addTearDown(() => messenger.setMockDecodedMessageHandler(Native.channel, null));

    var loaded = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PdfAttachmentPreview(
      name: 'document.pdf',
      loadData: () async { loaded++; return 'cGRm'; },
      translate: (en, ru) => en,
    ))));
    expect(loaded, 0);
    expect(requests, isEmpty);
    await tester.tap(find.text('document.pdf'));
    await tester.pumpAndSettle();
    expect(loaded, 1);
    expect(requests.single['maxEdge'], 1600);
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.tap(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(requests.last['index'], 1);
    expect(find.text('2 / 3'), findsOneWidget);
  });

  testWidgets('Inline viewer shows a safe failure without rendering empty data', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PdfAttachmentPreview(
      name: 'broken.pdf',
      loadData: () async => '',
      translate: (en, ru) => en,
    ))));
    await tester.tap(find.byTooltip('PDF view size'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Medium'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cannot preview this PDF'), findsOneWidget);
  });
}
