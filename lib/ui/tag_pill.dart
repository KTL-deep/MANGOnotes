import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import '../data/tag_tone.dart';
import '../data/search_query.dart';
import 'search_highlight.dart';
import '../library.dart';

/// A null override uses a stable, automatically assigned tone.
class TagColors {
  static const _palette = {
    // Dot, light surface and label, Graphite surface and label.
    TagTone.amber: (0xffb87a13, 0xfff8ebd1, 0xff704400, 0xff3c301d, 0xfff3c36a),
    TagTone.coral: (0xffcb6553, 0xfff9e3df, 0xff8d352b, 0xff412b2a, 0xffffada0),
    TagTone.sage: (0xff668e62, 0xffe7efe1, 0xff3e6639, 0xff2c392b, 0xffb6dbaa),
    TagTone.teal: (0xff368985, 0xffdff0ed, 0xff216763, 0xff223b3a, 0xff9bdad2),
    TagTone.denim: (0xff5278b9, 0xffe3ebf9, 0xff36588c, 0xff26354c, 0xffa8c6fb),
    TagTone.lavender: (
      0xff8468b4,
      0xffede5f7,
      0xff604593,
      0xff352c46,
      0xffceb7f5,
    ),
    TagTone.rose: (0xffb26390, 0xfff6e5ef, 0xff8b3f6b, 0xff3f2939, 0xfff3afd4),
    TagTone.slate: (0xff737e8c, 0xffe8ebef, 0xff495565, 0xff30353d, 0xffbcc7d5),
  };

  static ({Color dot, Color background, Color label}) forTag(
    String tag, {
    required bool dark,
    TagTone? tone,
  }) {
    if (tone == null) {
      final normalized = tag.trim().toLowerCase().replaceFirst(
        RegExp(r'^#+'),
        '',
      );
      final digest = sha256.convert(utf8.encode(normalized)).bytes;
      tone = TagTone.values[digest.first % TagTone.values.length];
    }
    final (base, lightBg, lightText, darkBg, darkText) = _palette[tone]!;
    return (
      dot: Color(dark ? darkText : base),
      background: Color(dark ? darkBg : lightBg),
      label: Color(dark ? darkText : lightText),
    );
  }

  static Color accentFor(String tag, {required bool dark}) =>
      forTag(tag, dark: dark).dot;
}

/// Provides the current library to every pill, including those in dialogs.
class TagColorScope extends InheritedNotifier<Library> {
  const TagColorScope({super.key, required Library lib, required super.child})
    : super(notifier: lib);

  static Library? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TagColorScope>()?.notifier;
}

class TagPill extends StatelessWidget {
  final String tag;
  final bool selected;
  final Key? removeKey;
  final String? removeTooltip;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;
  final void Function(TapDownDetails details)? onSecondaryTapDown;
  final void Function(LongPressStartDetails details)? onLongPressStart;
  final double fontSize;
  final SearchQuery? searchQuery;

  const TagPill({
    super.key,
    required this.tag,
    this.selected = false,
    this.onTap,
    this.onRemove,
    this.removeKey,
    this.removeTooltip,
    this.onSecondaryTapDown,
    this.onLongPressStart,
    this.fontSize = 13,
    this.searchQuery,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = TagColors.forTag(
      tag,
      dark: dark,
      tone: TagColorScope.maybeOf(context)?.tagColorFor(tag),
    );
    final bareTag = tag.replaceFirst(RegExp(r'^#+'), '');
    // The global matcher includes the literal '#' prefix. Reveal that prefix
    // only when it belongs to a search hit, so the exact matched text is visible.
    final labelText = searchQuery?.ranges(tag).any((r) => r.start < tag.length - bareTag.length) == true
        ? tag : bareTag;
    final dotSize = fontSize * .58;
    final content = Container(
      padding: EdgeInsets.fromLTRB(
        10,
        onRemove == null ? 5 : 1,
        onRemove != null ? 3 : 11,
        onRemove == null ? 5 : 1,
      ),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: selected ? colors.dot : Colors.transparent,
          width: 1.4,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: dotSize,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.dot,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: searchHighlightedText(context,
              labelText, searchQuery,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: fontSize,
                height: 1.15,
                leadingDistribution: TextLeadingDistribution.even,
                fontWeight: FontWeight.w600,
                color: colors.label,
              ),
            ),
          ),
          if (onRemove != null)
            IconButton(
              key: removeKey,
              onPressed: onRemove,
              tooltip:
                  removeTooltip ??
                  MaterialLocalizations.of(context).deleteButtonTooltip,
              style: IconButton.styleFrom(
                minimumSize: const Size.square(24),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: EdgeInsets.zero,
                foregroundColor: colors.label,
              ),
              icon: Icon(Icons.close, size: fontSize + 1),
            ),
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
    return onTap == null
        ? wrapped
        : Semantics(selected: selected, child: wrapped);
  }
}
