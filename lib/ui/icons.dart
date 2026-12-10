import 'package:flutter/material.dart';

/// Unified rounded iconography registry following `.agents/skills/mango-iconography/SKILL.md`.
/// Uses strictly `Icons.*_rounded` for built-in icons paired with crisp rounded-stroke
/// custom vector glyphs ([FolioIcon]) so every icon shares the same soft modern grammar.
class AppIcons {
  // Navigation & Chrome
  static const IconData back = Icons.chevron_left_rounded;
  static const IconData forward = Icons.chevron_right_rounded;
  static const IconData navBack = Icons.arrow_back_ios_new_rounded;
  static const IconData navForward = Icons.arrow_forward_ios_rounded;
  static const IconData more = Icons.more_horiz_rounded;
  static const IconData moreVert = Icons.more_vert_rounded;
  static const IconData search = Icons.search_rounded;
  static const IconData clear = Icons.cancel_rounded;
  static const IconData close = Icons.close_rounded;
  static const IconData settings = Icons.tune_rounded;
  static const IconData quickNote = Icons.bolt_rounded;
  static const IconData compose = Icons.edit_note_rounded;

  // Folders & Views
  static const IconData allNotes = Icons.layers_rounded;
  static const IconData folder = Icons.folder_rounded;
  static const IconData folderOpen = Icons.folder_open_rounded;
  static const IconData newFolder = Icons.create_new_folder_rounded;
  static const IconData smartFolder = Icons.auto_awesome_rounded;
  static const IconData recent = Icons.schedule_rounded;
  static const IconData pinned = Icons.push_pin_rounded;
  static const IconData imported = Icons.download_done_rounded;
  static const IconData math = Icons.functions_rounded;
  static const IconData call = Icons.call_rounded;
  static const IconData checklist = Icons.check_circle_outline_rounded;
  static const IconData attachments = Icons.attach_file_rounded;
  static const IconData trash = Icons.delete_outline_rounded;
  static const IconData trashForever = Icons.delete_forever_rounded;
  static const IconData expandMore = Icons.expand_more_rounded;

  // Actions
  static const IconData selectMulti = Icons.checklist_rounded;
  static const IconData selectAll = Icons.select_all_rounded;
  static const IconData move = Icons.drive_file_move_rounded;
  static const IconData copy = Icons.content_copy_rounded;
  static const IconData duplicate = Icons.copy_all_rounded;
  static const IconData share = Icons.ios_share_rounded;
  static const IconData export = Icons.file_download_outlined;
  static const IconData import = Icons.file_upload_outlined;
  static const IconData lock = Icons.lock_rounded;
  static const IconData unlock = Icons.lock_open_rounded;
  static const IconData restore = Icons.restore_rounded;
  static const IconData rename = Icons.drive_file_rename_outline_rounded;
  static const IconData sort = Icons.sort_rounded;
  static const IconData group = Icons.workspaces_outline;
  static const IconData check = Icons.check_rounded;
  static const IconData checkCircle = Icons.check_circle_rounded;
  static const IconData uncheckedCircle = Icons.radio_button_unchecked_rounded;
  static const IconData lightMode = Icons.light_mode_rounded;
  static const IconData darkMode = Icons.dark_mode_rounded;
  static const IconData sync = Icons.sync_rounded;
  static const IconData link = Icons.link_rounded;
  static const IconData bookmark = Icons.bookmark_add_rounded;
  static const IconData fingerprint = Icons.fingerprint_rounded;

  // Editor
  static const IconData table = Icons.table_chart_rounded;
  static const IconData format = Icons.text_fields_rounded;
  static const IconData draw = Icons.draw_rounded;
  static const IconData undo = Icons.undo_rounded;
  static const IconData redo = Icons.redo_rounded;
  static const IconData bold = Icons.format_bold_rounded;
  static const IconData italic = Icons.format_italic_rounded;
  static const IconData underline = Icons.format_underlined_rounded;
  static const IconData strike = Icons.format_strikethrough_rounded;
  static const IconData quote = Icons.format_quote_rounded;
  static const IconData divider = Icons.horizontal_rule_rounded;
  static const IconData clearFormat = Icons.format_clear_rounded;
}

enum FolioGlyph {
  sidebar,
  compose,
  popout,
  fullscreen,
  exitFullscreen,
  sliders,
}

/// Crisp custom-drawn rounded-stroke vector glyphs for MANGOnotes chrome.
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
      ..strokeWidth = (w * 0.085).clamp(1.45, 2.0)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (glyph) {
      case FolioGlyph.sidebar:
        final rect = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * .12, h * .18, w * .76, h * .64),
          Radius.circular(w * .18),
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
          ..lineTo(w * .26, h * .18)
          ..quadraticBezierTo(w * .14, h * .18, w * .14, h * .30)
          ..lineTo(w * .14, h * .74)
          ..quadraticBezierTo(w * .14, h * .86, w * .26, h * .86)
          ..lineTo(w * .70, h * .86)
          ..quadraticBezierTo(w * .82, h * .86, w * .82, h * .74)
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
          ..lineTo(w * .24, h * .20)
          ..quadraticBezierTo(w * .14, h * .20, w * .14, h * .30)
          ..lineTo(w * .14, h * .76)
          ..quadraticBezierTo(w * .14, h * .86, w * .24, h * .86)
          ..lineTo(w * .70, h * .86)
          ..quadraticBezierTo(w * .80, h * .86, w * .80, h * .76)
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
        canvas.drawLine(Offset(w * .16, h * .36), Offset(w * .16, h * .18), stroke);
        canvas.drawLine(Offset(w * .18, h * .16), Offset(w * .36, h * .16), stroke);
        canvas.drawLine(Offset(w * .64, h * .16), Offset(w * .82, h * .16), stroke);
        canvas.drawLine(Offset(w * .84, h * .18), Offset(w * .84, h * .36), stroke);
        canvas.drawLine(Offset(w * .16, h * .64), Offset(w * .16, h * .82), stroke);
        canvas.drawLine(Offset(w * .18, h * .84), Offset(w * .36, h * .84), stroke);
        canvas.drawLine(Offset(w * .64, h * .84), Offset(w * .82, h * .84), stroke);
        canvas.drawLine(Offset(w * .84, h * .82), Offset(w * .84, h * .64), stroke);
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
        canvas.drawCircle(Offset(w * .36, h * .28), w * .085, dot);
        canvas.drawCircle(Offset(w * .66, h * .52), w * .085, dot);
        canvas.drawCircle(Offset(w * .44, h * .76), w * .085, dot);
    }
  }

  @override
  bool shouldRepaint(covariant _FolioGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph || oldDelegate.color != color;
}
