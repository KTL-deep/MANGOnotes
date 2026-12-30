import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/ui/expanded_image_viewer.dart';

void main() {
  for (final dark in [true, false]) {
    testWidgets(
      'Expanded viewer clips all four corners before and after zoom; dark=$dark',
      (tester) async {
        final provider = await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          Canvas(recorder)..drawRect(
            const Rect.fromLTWH(0, 0, 320, 240),
            Paint()..color = const Color(0xfffc008c),
          );
          final picture = recorder.endRecording();
          final image = await picture.toImage(320, 240);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          picture.dispose();
          return MemoryImage(data!.buffer.asUint8List());
        });
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              theme: ThemeData(
                brightness: dark ? Brightness.dark : Brightness.light,
                dialogTheme: const DialogThemeData(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(Radius.circular(28)),
                    side: BorderSide(color: Colors.white, width: 1),
                  ),
                ),
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => ExpandedImageViewer(image: provider!),
                      ),
                      child: const Text('Open image'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.runAsync(
          () =>
              precacheImage(provider!, tester.element(find.text('Open image'))),
        );
        await tester.tap(find.text('Open image'));
        await tester.pumpAndSettle();
        final viewer = find.byType(InteractiveViewer);
        expect(viewer, findsOneWidget);
        final dialog = tester.widget<Dialog>(
          find.byKey(const ValueKey('expanded-image-dialog')),
        );
        expect(dialog.clipBehavior, Clip.antiAlias);
        final shape = dialog.shape! as RoundedRectangleBorder;
        expect(shape.side, BorderSide.none);
        expect(shape.borderRadius, const BorderRadius.all(Radius.circular(14)));
        final bounds = tester.getRect(viewer);
        Future<void> checkCorners() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final pixels = await tester.runAsync(() async {
            final image = await boundary.toImage();
            final data = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            final bytes = data!.buffer.asUint8List();
            final w = image.width;
            List<int> at(Offset p) {
              final i = (p.dy.floor() * w + p.dx.floor()) * 4;
              return bytes.sublist(i, i + 3);
            }

            final samples = [
              at(bounds.topLeft + const Offset(1, 1)),
              at(bounds.topRight + const Offset(-2, 1)),
              at(bounds.bottomLeft + const Offset(1, -2)),
              at(bounds.bottomRight + const Offset(-2, -2)),
              at(bounds.center),
            ];
            image.dispose();
            return samples;
          });
          expect(pixels, isNotNull);
          bool hasMagenta(List<int> rgb) =>
              rgb[0] > 230 && rgb[1] < 20 && rgb[2] > 100;
          expect(hasMagenta(pixels!.last), isTrue);
          for (final corner in pixels.take(4)) {
            expect(hasMagenta(corner), isFalse, reason: 'uncut corner $corner');
          }
        }

        await checkCorners();
        final center = bounds.center;
        final a = await tester.startGesture(
          center - const Offset(40, 0),
          pointer: 1,
        );
        final b = await tester.startGesture(
          center + const Offset(40, 0),
          pointer: 2,
        );
        await a.moveTo(center - const Offset(100, 0));
        await b.moveTo(center + const Offset(100, 0));
        await a.up();
        await b.up();
        await tester.pumpAndSettle();
        final transform = find.descendant(
          of: viewer,
          matching: find.byType(Transform),
        );
        final scale = transform
            .evaluate()
            .map((e) => (e.widget as Transform).transform.getMaxScaleOnAxis())
            .fold<double>(1, (x, y) => x > y ? x : y);
        expect(scale, greaterThan(1.2));
        await checkCorners();
        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();
        expect(viewer, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
