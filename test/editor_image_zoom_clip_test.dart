import 'dart:convert';
import 'dart:ui' as ui;
import 'package:folio/editor.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/ui/attachments_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const ink = Color(0xffff00b4);

Future<String> picture(WidgetTester tester, int width, int height) async =>
    (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..color = ink,
      );
      final image = await recorder.endRecording().toImage(width, height);
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      image.dispose();
      return base64Encode(data.buffer.asUint8List());
    }))!;

Future<void> settleImage(WidgetTester tester) async {
  // Image decoding is asynchronous on every platform; wait for its actual
  // pixels rather than relying on a fixed sleep on a busy CI runner.
  for (int attempt = 0; attempt < 40; attempt++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    final frames = tester.widgetList<RawImage>(find.byType(RawImage)).toList();
    if (frames.isNotEmpty && frames.every((frame) => frame.image != null))
      return;
  }
  fail('Synthetic image did not decode');
}

Future<void> checkCorners(
  WidgetTester tester,
  GlobalKey boundaryKey,
  Finder finder,
  String label,
) async {
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final rect = tester
      .getRect(finder)
      .shift(-tester.getTopLeft(find.byKey(boundaryKey)));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    bool isInk(Offset o) {
      final x = (2 * o.dx).floor(), y = (2 * o.dy).floor();
      expect(
        x,
        inInclusiveRange(0, image.width - 1),
        reason: '$label visible x',
      );
      expect(
        y,
        inInclusiveRange(0, image.height - 1),
        reason: '$label visible y',
      );
      final p = 4 * (y * image.width + x);
      return bytes.getUint8(p) > 220 &&
          bytes.getUint8(p + 1) < 70 &&
          bytes.getUint8(p + 2) > 130;
    }

    expect(
      isInk(rect.center),
      isTrue,
      reason: '$label image is actually painted',
    );
    for (final p in [
      rect.topLeft + const Offset(1, 1),
      rect.topRight + const Offset(-1, 1),
      rect.bottomLeft + const Offset(1, -1),
      rect.bottomRight + const Offset(-1, -1),
    ]) {
      expect(isInk(p), isFalse, reason: '$label corner $p must be clipped');
    }
    image.dispose();
  });
}

Future<void> zoom(WidgetTester tester, Finder viewer) async {
  final center = tester.getCenter(viewer);
  final a = await tester.startGesture(center - const Offset(10, 0), pointer: 1);
  final b = await tester.startGesture(center + const Offset(10, 0), pointer: 2);
  await tester.pump();
  await a.moveTo(center - const Offset(85, 0));
  await b.moveTo(center + const Offset(85, 0));
  await tester.pump();
  await a.up();
  await b.up();
  await tester.pumpAndSettle();
  final transforms = tester.widgetList<Transform>(
    find.descendant(of: viewer, matching: find.byType(Transform)),
  );
  expect(
    transforms.any((w) => w.transform.getMaxScaleOnAxis() > 1.5),
    isTrue,
    reason: 'pinch actually zoomed',
  );
}

void main() {
  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    for (final source in ['editor', 'catalog']) {
      for (final aspect in [(800, 400), (400, 800), (640, 640)]) {
        testWidgets(
          '$source rounded actual pixels at ${size.width} ${aspect.$1}x${aspect.$2}',
          (tester) async {
            final dpr = size.width < 600 ? 2.0 : 1.0;
            tester.view.devicePixelRatio = dpr;
            tester.view.physicalSize = size * dpr;
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(tester.view.resetPhysicalSize);
            final data = await picture(tester, aspect.$1, aspect.$2);
            final lib = Library()..autoCorrect = false;
            addTearDown(lib.dispose);
            final note = Note(id: 'synthetic-image', title: 'Synthetic image');
            note.blocks.add({
              'id': 'synthetic-image-block',
              'type': 'file',
              'name': 'synthetic.png',
              'data': data,
            });
            lib.notes.add(note);
            final boundary = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  home: Scaffold(
                    body: source == 'editor'
                        ? NoteEditor(note: note, lib: lib, changed: () {})
                        : AttachmentsCatalogView(
                            lib: lib,
                            onOpenSourceNote: (_) {},
                            onError: (e) => fail('$e'),
                          ),
                  ),
                ),
              ),
            );
            await settleImage(tester);
            final image = find.byType(Image).first;
            await tester.ensureVisible(image);
            await settleImage(tester);
            if (source == 'editor') {
              await checkCorners(tester, boundary, image, 'inline');
              // Resize the same editor while the image remains in the note.
              tester.view.physicalSize =
                  (size.width < 600
                      ? const Size(650, 844)
                      : const Size(320, 844)) *
                  dpr;
              await tester.pumpAndSettle();
              await tester.ensureVisible(image);
              await tester.pumpAndSettle();
              await checkCorners(tester, boundary, image, 'resized inline');
              tester.view.physicalSize = size * dpr;
              await tester.pumpAndSettle();
              await tester.ensureVisible(image);
              await tester.pumpAndSettle();
            }
            await tester.tap(image);
            await tester.pumpAndSettle();
            await settleImage(tester);
            final viewer = find.byType(InteractiveViewer);
            expect(viewer, findsOneWidget);
            await zoom(tester, viewer);
            await checkCorners(tester, boundary, viewer, 'zoomed $source');
            Offset translation() {
              final transform = tester
                  .widgetList<Transform>(
                    find.descendant(
                      of: viewer,
                      matching: find.byType(Transform),
                    ),
                  )
                  .firstWhere((w) => w.transform.getMaxScaleOnAxis() > 1.5)
                  .transform;
              return Offset(transform.entry(0, 3), transform.entry(1, 3));
            }

            final beforePan = translation();
            await tester.drag(viewer, const Offset(50, 42));
            await tester.pumpAndSettle();
            expect(
              (translation() - beforePan).distance,
              greaterThan(2),
              reason: 'pan actually moved the zoomed image',
            );
            await checkCorners(tester, boundary, viewer, 'panned $source');
            expect(note.blocks.last['data'], data);
          },
          variant: TargetPlatformVariant.only(
            size.width < 600 ? TargetPlatform.android : TargetPlatform.windows,
          ),
        );
      }
    }
  }
}
