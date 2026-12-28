import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'theme.dart';

/// The approved Mango outline. See assets/brand/mango-outline.svg for the
/// original three paths used for launcher artwork as well as this painter.
/// Stroke only: the existing screen surface shows through the mark.
class MangoOutlinePainter extends CustomPainter {
  const MangoOutlinePainter(this.strokeColor);

  final Color strokeColor;

  static Color resolveStroke(ThemeData theme, Color background) {
    final scheme = theme.colorScheme;
    if (FolioTheme.contrastRatio(scheme.primary, background) >= 3) {
      return scheme.primary;
    }
    // The light amber preset intentionally uses a darker amber action-text
    // token. Reuse it instead of drawing a near-invisible bright stroke.
    final action = theme.textButtonTheme.style?.foregroundColor
        ?.resolve(const <WidgetState>{});
    if (action != null && FolioTheme.contrastRatio(action, background) >= 3) {
      return action;
    }
    return FolioTheme.contrastRatio(scheme.onSurface, background) >= 3
        ? scheme.onSurface : FolioTheme.contrastingOnColor(background);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width, size.height) / 144;
    if (scale <= 0) return;
    canvas.save();
    canvas.translate((size.width - 144 * scale) / 2,
        (size.height - 144 * scale) / 2);
    canvas.scale(scale);
    canvas.translate(-24, -23);
    final stroke = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final outline = Path()
      ..moveTo(111.8, 56.9)
      ..cubicTo(93.6, 51.8, 75.5, 61, 66.7, 80.4)
      ..cubicTo(58.2, 99, 61.6, 108.7, 54.4, 123.3)
      ..cubicTo(44.2, 143.5, 58.2, 155, 79.4, 153.7)
      ..cubicTo(103.3, 152.2, 123.5, 138.9, 133.6, 115.3)
      ..cubicTo(139.4, 101.9, 142.1, 90.5, 138.1, 83.2)
      ..close();
    final foldedCorner = Path()
      ..moveTo(111.8, 56.9)
      ..lineTo(111.8, 73.1)
      ..cubicTo(111.8, 79.4, 116.9, 83.2, 123.1, 83.2)
      ..lineTo(138.1, 83.2);
    final leaf = Path()
      ..moveTo(113.6, 50.6)
      ..cubicTo(118.8, 39.5, 127.2, 35.4, 136.8, 35.9)
      ..cubicTo(134.2, 46.5, 125.6, 53.8, 113.6, 50.6)
      ..close();
    canvas.drawPath(outline, stroke);
    canvas.drawPath(foldedCorner, stroke);
    canvas.drawPath(leaf, stroke);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant MangoOutlinePainter oldDelegate) =>
      oldDelegate.strokeColor != strokeColor;
}
