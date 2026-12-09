import 'package:flutter/material.dart';

enum FolioGlyph {
  sidebar,
  compose,
  popout,
  fullscreen,
  exitFullscreen,
  sliders,
}

/// Crisp custom-drawn vector glyphs for Folio's original desktop chrome.
class FolioIcon extends StatelessWidget {
  final FolioGlyph glyph;
  final double size;
  final Color? color;

  const FolioIcon(
    this.glyph, {
    super.key,
    this.size = 20,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveColor =
        color ?? IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _FolioGlyphPainter(glyph, effectiveColor),
      ),
    );
  }
}

class _FolioGlyphPainter extends CustomPainter {
  final FolioGlyph glyph;
  final Color color;

  _FolioGlyphPainter(this.glyph, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.08).clamp(1.3, 2.0)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (glyph) {
      case FolioGlyph.sidebar:
        final rect = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * .12, h * .18, w * .76, h * .64),
          Radius.circular(w * .14),
        );
        canvas.drawRRect(rect, stroke);
        canvas.drawLine(
          Offset(w * .38, h * .18),
          Offset(w * .38, h * .82),
          stroke,
        );
        canvas.drawLine(
          Offset(w * .20, h * .38),
          Offset(w * .30, h * .38),
          stroke,
        );
        canvas.drawLine(
          Offset(w * .20, h * .52),
          Offset(w * .28, h * .52),
          stroke,
        );
      case FolioGlyph.compose:
        final path = Path()
          ..moveTo(w * .54, h * .18)
          ..lineTo(w * .24, h * .18)
          ..quadraticBezierTo(w * .14, h * .18, w * .14, h * .28)
          ..lineTo(w * .14, h * .76)
          ..quadraticBezierTo(w * .14, h * .86, w * .24, h * .86)
          ..lineTo(w * .72, h * .86)
          ..quadraticBezierTo(w * .82, h * .86, w * .82, h * .76)
          ..lineTo(w * .82, h * .46);
        canvas.drawPath(path, stroke);
        canvas.drawLine(
          Offset(w * .44, h * .56),
          Offset(w * .84, h * .16),
          stroke,
        );
      case FolioGlyph.popout:
        final rect = Path()
          ..moveTo(w * .48, h * .20)
          ..lineTo(w * .22, h * .20)
          ..quadraticBezierTo(w * .14, h * .20, w * .14, h * .28)
          ..lineTo(w * .14, h * .78)
          ..quadraticBezierTo(w * .14, h * .86, w * .22, h * .86)
          ..lineTo(w * .72, h * .86)
          ..quadraticBezierTo(w * .80, h * .86, w * .80, h * .78)
          ..lineTo(w * .80, h * .52);
        canvas.drawPath(rect, stroke);
        canvas.drawLine(
          Offset(w * .46, h * .54),
          Offset(w * .84, h * .16),
          stroke,
        );
        canvas.drawLine(
          Offset(w * .62, h * .16),
          Offset(w * .84, h * .16),
          stroke,
        );
        canvas.drawLine(
          Offset(w * .84, h * .16),
          Offset(w * .84, h * .38),
          stroke,
        );
      case FolioGlyph.fullscreen:
        // Top-left corner
        canvas.drawLine(Offset(w * .16, h * .36), Offset(w * .16, h * .16), stroke);
        canvas.drawLine(Offset(w * .16, h * .16), Offset(w * .36, h * .16), stroke);
        // Top-right corner
        canvas.drawLine(Offset(w * .64, h * .16), Offset(w * .84, h * .16), stroke);
        canvas.drawLine(Offset(w * .84, h * .16), Offset(w * .84, h * .36), stroke);
        // Bottom-left corner
        canvas.drawLine(Offset(w * .16, h * .64), Offset(w * .16, h * .84), stroke);
        canvas.drawLine(Offset(w * .16, h * .84), Offset(w * .36, h * .84), stroke);
        // Bottom-right corner
        canvas.drawLine(Offset(w * .64, h * .84), Offset(w * .84, h * .84), stroke);
        canvas.drawLine(Offset(w * .84, h * .84), Offset(w * .84, h * .64), stroke);
      case FolioGlyph.exitFullscreen:
        canvas.drawLine(Offset(w * .34, h * .16), Offset(w * .34, h * .34), stroke);
        canvas.drawLine(Offset(w * .16, h * .34), Offset(w * .34, h * .34), stroke);
        canvas.drawLine(Offset(w * .66, h * .16), Offset(w * .66, h * .34), stroke);
        canvas.drawLine(Offset(w * .66, h * .34), Offset(w * .84, h * .34), stroke);
        canvas.drawLine(Offset(w * .34, h * .84), Offset(w * .34, h * .66), stroke);
        canvas.drawLine(Offset(w * .16, h * .66), Offset(w * .34, h * .66), stroke);
        canvas.drawLine(Offset(w * .66, h * .84), Offset(w * .66, h * .66), stroke);
        canvas.drawLine(Offset(w * .66, h * .66), Offset(w * .84, h * .66), stroke);
      case FolioGlyph.sliders:
        canvas.drawLine(Offset(w * .16, h * .28), Offset(w * .84, h * .28), stroke);
        canvas.drawLine(Offset(w * .16, h * .52), Offset(w * .84, h * .52), stroke);
        canvas.drawLine(Offset(w * .16, h * .76), Offset(w * .84, h * .76), stroke);
        final dot = Paint()..color = color;
        canvas.drawCircle(Offset(w * .36, h * .28), w * .08, dot);
        canvas.drawCircle(Offset(w * .66, h * .52), w * .08, dot);
        canvas.drawCircle(Offset(w * .44, h * .76), w * .08, dot);
    }
  }

  @override
  bool shouldRepaint(covariant _FolioGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph || oldDelegate.color != color;
}
