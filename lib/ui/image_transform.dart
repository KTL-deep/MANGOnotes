import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../io/pdf_utils.dart';

/// Filter modes for document scanning and raster page enhancement.
enum ScanColorFilter { original, grayscale, blackAndWhite }

/// Normalized crop rectangle (`0.0 .. 1.0` in each axis).
class NormalizedCrop {
  final double left;
  final double top;
  final double right;
  final double bottom;

  const NormalizedCrop({
    this.left = 0.0,
    this.top = 0.0,
    this.right = 1.0,
    this.bottom = 1.0,
  });

  static const NormalizedCrop full = NormalizedCrop();

  bool get isFull =>
      left <= 0.001 && top <= 0.001 && right >= 0.999 && bottom >= 0.999;

  NormalizedCrop copyWith({
    double? left,
    double? top,
    double? right,
    double? bottom,
  }) => NormalizedCrop(
    left: (left ?? this.left).clamp(0.0, 0.85),
    top: (top ?? this.top).clamp(0.0, 0.85),
    right: (right ?? this.right).clamp(0.15, 1.0),
    bottom: (bottom ?? this.bottom).clamp(0.15, 1.0),
  );
}

/// Shared `dart:ui` raster transform helper for cropping, rotating, and
/// applying document scan color filters to PNG/JPEG images without external deps.
class RasterImageTransform {
  static ColorFilter? colorFilterFor(ScanColorFilter mode) {
    switch (mode) {
      case ScanColorFilter.original:
        return null;
      case ScanColorFilter.grayscale:
        return const ColorFilter.matrix(<double>[
          0.2126, 0.7152, 0.0722, 0, 0,
          0.2126, 0.7152, 0.0722, 0, 0,
          0.2126, 0.7152, 0.0722, 0, 0,
          0, 0, 0, 1, 0,
        ]);
      case ScanColorFilter.blackAndWhite:
        // High-contrast monochrome document filter (boosts text contrast, whitens paper).
        const c = 2.35;
        const b = -145.0;
        return const ColorFilter.matrix(<double>[
          0.2126 * c, 0.7152 * c, 0.0722 * c, 0, b,
          0.2126 * c, 0.7152 * c, 0.0722 * c, 0, b,
          0.2126 * c, 0.7152 * c, 0.0722 * c, 0, b,
          0, 0, 0, 1, 0,
        ]);
    }
  }

  static Future<ui.Image> _decode(Uint8List bytes) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromList(bytes, c.complete);
    return c.future;
  }

  /// Renders [sourceBytes] with [crop], [quarterTurns] (clockwise 90° steps),
  /// and [filter], constrained to [maxDimension], returning a [PdfImagePage].
  static Future<PdfImagePage> renderToPdfPage(
    Uint8List sourceBytes, {
    NormalizedCrop crop = NormalizedCrop.full,
    int quarterTurns = 0,
    ScanColorFilter filter = ScanColorFilter.original,
    int maxDimension = 1600,
  }) async {
    final img = await _decode(sourceBytes);
    try {
      final turns = ((quarterTurns % 4) + 4) % 4;
      final srcW = img.width.toDouble();
      final srcH = img.height.toDouble();
      final srcRect = Rect.fromLTRB(
        (crop.left * srcW).clamp(0.0, srcW - 2),
        (crop.top * srcH).clamp(0.0, srcH - 2),
        (crop.right * srcW).clamp(2.0, srcW),
        (crop.bottom * srcH).clamp(2.0, srcH),
      );
      final rawOutW = turns.isOdd ? srcRect.height : srcRect.width;
      final rawOutH = turns.isOdd ? srcRect.width : srcRect.height;
      final scale = (rawOutW > maxDimension || rawOutH > maxDimension)
          ? maxDimension / (rawOutW > rawOutH ? rawOutW : rawOutH)
          : 1.0;
      final outW = (rawOutW * scale).round().clamp(16, maxDimension);
      final outH = (rawOutH * scale).round().clamp(16, maxDimension);

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      );
      canvas.drawRect(
        Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
        Paint()..color = const Color(0xFFFFFFFF),
      );
      canvas.save();
      canvas.translate(outW / 2.0, outH / 2.0);
      if (turns != 0) {
        canvas.rotate(turns * 1.5707963267948966); // pi / 2
      }
      final drawW = turns.isOdd ? outH.toDouble() : outW.toDouble();
      final drawH = turns.isOdd ? outW.toDouble() : outH.toDouble();
      final dstRect = Rect.fromCenter(
        center: Offset.zero,
        width: drawW,
        height: drawH,
      );
      final paint = Paint()
        ..filterQuality = FilterQuality.high
        ..colorFilter = colorFilterFor(filter);
      canvas.drawImageRect(img, srcRect, dstRect, paint);
      canvas.restore();

      final picture = recorder.endRecording();
      final outImg = await picture.toImage(outW, outH);
      picture.dispose();
      try {
        final bd = await outImg.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (bd == null) {
          throw StateError('Failed to rasterize page image.');
        }
        final rgb = rgbaToRgbOnWhite(bd.buffer.asUint8List());
        return PdfImagePage.rgb(width: outW, height: outH, rgbBytes: rgb);
      } finally {
        outImg.dispose();
      }
    } finally {
      img.dispose();
    }
  }
}
