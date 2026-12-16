import 'package:flutter/material.dart';

import '../ui/icons.dart';
import '../ui/motion.dart';

/// Lower ranks remain on the floating shelf when the editor narrows. The
/// remaining actions move into the same menu as the advanced editing tools.
class FocusTool {
  final String id;
  final String label;
  final IconData icon;
  final VoidCallback? invoke;
  final int rank;
  final bool selected;

  const FocusTool(
    this.id,
    this.label,
    this.icon,
    this.invoke,
    this.rank, {
    this.selected = false,
  });
}

class FocusToolbar extends StatelessWidget {
  final bool phone;
  final bool formatting;
  final bool russian;
  final String styleLabel;
  final VoidCallback onFormat;
  final List<FocusTool> tools;
  final PopupMenuItemBuilder<String>? extraItems;
  final PopupMenuItemSelected<String> onExtraSelected;

  const FocusToolbar({
    super.key,
    required this.phone,
    required this.formatting,
    required this.russian,
    required this.styleLabel,
    required this.onFormat,
    required this.tools,
    required this.onExtraSelected,
    this.extraItems,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final inset = phone ? 10.0 : 14.0;
    final slot = phone ? 44.0 : 38.0;
    final iconSize = phone ? 21.0 : 20.0;
    final height = phone ? 52.0 : 46.0;
    final selectedFill = cs.primary.withValues(alpha: dark ? .21 : .17);
    final keyboard = phone && MediaQuery.viewInsetsOf(context).bottom > 40;
    const styleGlyph = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        'Aa',
        textScaler: TextScaler.noScaling,
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
    );
    return TextFieldTapRegion(
      child: FocusScope(
        canRequestFocus: false,
        descendantsAreFocusable: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            inset,
            phone ? 4 : 6,
            inset,
            phone ? (keyboard || formatting ? 4 : 12) : 10,
          ),
          child: LayoutBuilder(
            builder: (context, box) {
              // Reserve the end menu, the style picker and their insets. At
              // large text scales show only Aa instead of truncating the label.
              final expanded =
                  !phone &&
                  box.maxWidth >= 700 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 17;
              final picker = expanded ? 174.0 : slot + 2;
              final available = box.maxWidth - 16 - picker - slot;
              final count = (available / slot).floor().clamp(0, tools.length);
              final ranked = [...tools]
                ..sort((a, b) => a.rank.compareTo(b.rank));
              final direct = ranked.take(count).toSet();
              final hidden = tools
                  .where((tool) => !direct.contains(tool))
                  .toList();
              final foreground = cs.onSurface;
              final actions = <Widget>[
                Tooltip(
                  message: russian ? 'Форматирование' : 'Formatting',
                  child: SizedBox(
                    width: picker,
                    height: slot,
                    child: TextButton(
                      key: const ValueKey('focus-format'),
                      onPressed: () {
                        AppMotion.hapticSelection();
                        onFormat();
                      },
                      style: TextButton.styleFrom(
                        minimumSize: Size.zero,
                        foregroundColor: foreground,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        backgroundColor: formatting ? selectedFill : null,
                        padding: EdgeInsets.symmetric(
                          horizontal: expanded ? 9 : 4,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (expanded) ...[
                            const SizedBox(width: 30, child: styleGlyph),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                styleLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                            Icon(
                              formatting
                                  ? Icons.expand_less_rounded
                                  : AppIcons.expandMore,
                              size: 17,
                            ),
                          ] else
                            const Flexible(child: styleGlyph),
                        ],
                      ),
                    ),
                  ),
                ),
                for (final tool in tools)
                  if (direct.contains(tool))
                    SizedBox.square(
                      dimension: slot,
                      child: IconButton(
                        key: ValueKey(tool.id),
                        tooltip: tool.label,
                        onPressed: tool.invoke,
                        icon: Icon(tool.icon, size: iconSize),
                        style: IconButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          foregroundColor: foreground,
                          backgroundColor: tool.selected ? selectedFill : null,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                if (hidden.isNotEmpty || extraItems != null)
                  SizedBox.square(
                    dimension: slot,
                    child: PopupMenuButton<String>(
                      key: const ValueKey('editor-text-tools'),
                      tooltip: russian
                          ? 'Инструменты текста'
                          : 'Text & editing tools',
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        AppIcons.more,
                        size: iconSize,
                        color: foreground,
                      ),
                      onSelected: (value) {
                        final picked = hidden
                            .where((item) => item.id == value)
                            .firstOrNull;
                        if (picked != null) {
                          picked.invoke?.call();
                        } else {
                          onExtraSelected(value);
                        }
                      },
                      itemBuilder: (menuContext) => [
                        for (final tool in hidden)
                          PopupMenuItem<String>(
                            key: ValueKey(tool.id),
                            value: tool.id,
                            enabled: tool.invoke != null,
                            child: Row(
                              children: [
                                Icon(tool.icon, size: 19),
                                const SizedBox(width: 12),
                                Expanded(child: Text(tool.label)),
                                if (tool.selected)
                                  Icon(
                                    AppIcons.check,
                                    size: 18,
                                    color: cs.primary,
                                  ),
                              ],
                            ),
                          ),
                        if (extraItems != null) ...[
                          if (hidden.isNotEmpty) const PopupMenuDivider(),
                          ...extraItems!(menuContext),
                        ],
                      ],
                    ),
                  ),
              ];
              return Align(
                alignment: Alignment.center,
                heightFactor: 1,
                child: Container(
                  key: const ValueKey('editor-toolbar'),
                  height: height,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: dark ? cs.surfaceContainer : cs.surface,
                    borderRadius: BorderRadius.circular(19),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: .75),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: dark ? .2 : .08),
                        blurRadius: 16,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: actions,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
