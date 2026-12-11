import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

/// Deterministic multi-color palette for tag pills (tuned for Light and Dark modes).
class TagColors {
  static const List<({Color light, Color dark})> _palette = [
    (light: Color(0xff0284c7), dark: Color(0xff38bdf8)), // Sky
    (light: Color(0xffdb2777), dark: Color(0xfff472b6)), // Rose
    (light: Color(0xff16a34a), dark: Color(0xff4ade80)), // Emerald
    (light: Color(0xff7c3aed), dark: Color(0xffa78bfa)), // Violet
    (light: Color(0xffd97706), dark: Color(0xfffbbf24)), // Amber
    (light: Color(0xff0d9488), dark: Color(0xff2dd4bf)), // Teal
    (light: Color(0xffea580c), dark: Color(0xfffb923c)), // Coral
    (light: Color(0xff4f46e5), dark: Color(0xff818cf8)), // Indigo
    (light: Color(0xffdc2626), dark: Color(0xfff87171)), // Crimson
    (light: Color(0xff65a30d), dark: Color(0xffa3e635)), // Lime
    (light: Color(0xff9333ea), dark: Color(0xffc084fc)), // Orchid
    (light: Color(0xff0891b2), dark: Color(0xff22d3ee)), // Cyan
  ];

  static Color accentFor(String tag, {required bool dark}) {
    final normalized = tag.trim().toLowerCase().replaceFirst(RegExp(r'^#+'), '');
    final digest = sha256.convert(utf8.encode(normalized)).bytes;
    final pair = _palette[digest[0] % _palette.length];
    return dark ? pair.dark : pair.light;
  }
}

/// Oval multi-color tag pill with `#` baseline-aligned to the tag label.
class TagPill extends StatelessWidget {
  final String tag;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;
  final void Function(TapDownDetails details)? onSecondaryTapDown;
  final void Function(LongPressStartDetails details)? onLongPressStart;
  final double fontSize;

  const TagPill({
    super.key,
    required this.tag,
    this.selected = false,
    this.onTap,
    this.onRemove,
    this.onSecondaryTapDown,
    this.onLongPressStart,
    this.fontSize = 13,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hue = TagColors.accentFor(tag, dark: dark);
    final labelText = tag.startsWith('#') ? tag.substring(1) : tag;

    final bg = selected
        ? hue.withValues(alpha: dark ? .34 : .22)
        : hue.withValues(alpha: dark ? .18 : .12);
    final border = selected
        ? hue.withValues(alpha: dark ? .85 : .75)
        : hue.withValues(alpha: dark ? .42 : .32);

    final content = Container(
      padding: EdgeInsets.fromLTRB(11, 5, onRemove != null ? 6 : 11, 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border, width: selected ? 1.4 : 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text.rich(
            TextSpan(
              style: TextStyle(
                fontSize: fontSize,
                height: 1.15,
                leadingDistribution: TextLeadingDistribution.even,
                fontWeight: FontWeight.w600,
                color: hue,
              ),
              children: [
                TextSpan(
                  text: '#',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.0,
                    color: hue.withValues(alpha: .78),
                  ),
                ),
                TextSpan(text: labelText),
              ],
            ),
            textHeightBehavior: const TextHeightBehavior(
              applyHeightToFirstAscent: true,
              applyHeightToLastDescent: true,
              leadingDistribution: TextLeadingDistribution.even,
            ),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: 4),
            InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: onRemove,
              child: Padding(
                padding: const EdgeInsets.all(1),
                child: Icon(
                  Icons.close,
                  size: fontSize,
                  color: hue.withValues(alpha: .8),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    Widget wrapped = onTap == null
        ? content
        : Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: onTap,
              child: content,
            ),
          );

    if (onSecondaryTapDown != null || onLongPressStart != null) {
      wrapped = GestureDetector(
        onSecondaryTapDown: onSecondaryTapDown,
        onLongPressStart: onLongPressStart,
        child: wrapped,
      );
    }
    return wrapped;
  }
}
