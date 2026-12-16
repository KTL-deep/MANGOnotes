import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/icons.dart';
import '../ui/motion.dart';

class FocusTool {
  final String id;
  final String label;
  final IconData icon;
  final VoidCallback? invoke;
  final int priority;
  final bool? selected;

  const FocusTool(
    this.id,
    this.label,
    this.icon,
    this.invoke, {
    this.priority = 100,
    this.selected,
  });
}

class FocusToolbar extends StatefulWidget {
  final bool phone;
  final bool formatting;
  final bool russian;
  final String styleLabel;
  final VoidCallback onFormat;
  final List<FocusTool> tools;

  const FocusToolbar({
    super.key,
    required this.phone,
    required this.formatting,
    required this.russian,
    required this.styleLabel,
    required this.onFormat,
    required this.tools,
  });

  @override
  State<FocusToolbar> createState() => _FocusToolbarState();
}

class _FocusToolbarState extends State<FocusToolbar> {
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// A regular vertical mouse wheel also moves this horizontal strip. The
  /// child Scrollable claims native horizontal and Shift+wheel input first.
  void _scrollWithWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed)
      return;
    final movement = event.scrollDelta.dx != 0
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    final position = _scroll.position;
    final delta = position.axisDirection == AxisDirection.left
        ? -movement
        : movement;
    if (delta == 0 ||
        (delta < 0 && position.pixels <= position.minScrollExtent) ||
        (delta > 0 && position.pixels >= position.maxScrollExtent)) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (signal) {
      if (!_scroll.hasClients) return;
      _scroll.position.pointerScroll(delta);
      signal.respond(allowPlatformDefault: false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final phone = widget.phone;
    final inset = phone ? 10.0 : 14.0;
    final slot = phone ? 44.0 : 38.0;
    final iconSize = phone ? 21.0 : 20.0;
    final height = phone ? 54.0 : 48.0;
    final selectedFill = cs.primary.withValues(alpha: dark ? .21 : .17);
    final keyboard = phone && MediaQuery.viewInsetsOf(context).bottom > 40;
    final scrollBehavior = ScrollConfiguration.of(context);
    final tools = phone
        ? (widget.tools.toList()
            ..sort((a, b) => a.priority.compareTo(b.priority)))
        : widget.tools;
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
            phone ? (keyboard || widget.formatting ? 4 : 12) : 10,
          ),
          child: LayoutBuilder(
            builder: (context, box) {
              final expanded =
                  !phone &&
                  box.maxWidth >= 700 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 17;
              final picker = (expanded ? 174.0 : slot + 2).clamp(
                0.0,
                (box.maxWidth - 14).clamp(0.0, double.infinity),
              );
              final foreground = cs.onSurface;
              return Align(
                alignment: Alignment.center,
                heightFactor: 1,
                child: Container(
                  key: const ValueKey('editor-toolbar'),
                  height: height,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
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
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerSignal: _scrollWithWheel,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: widget.russian
                              ? 'Форматирование'
                              : 'Formatting',
                          child: SizedBox(
                            width: picker,
                            height: slot,
                            child: TextButton(
                              key: const ValueKey('focus-format'),
                              onPressed: () {
                                AppMotion.hapticSelection();
                                widget.onFormat();
                              },
                              style: TextButton.styleFrom(
                                minimumSize: Size.zero,
                                foregroundColor: foreground,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                backgroundColor: widget.formatting
                                    ? selectedFill
                                    : null,
                                padding: EdgeInsets.symmetric(
                                  horizontal: expanded ? 9 : 4,
                                ),
                                shape: const StadiumBorder(),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (expanded) ...[
                                    const SizedBox(
                                      width: 30,
                                      child: styleGlyph,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        widget.styleLabel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                    ),
                                    Icon(
                                      widget.formatting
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
                        Flexible(
                          child: RawScrollbar(
                            controller: _scroll,
                            thumbVisibility: true,
                            interactive: !phone,
                            scrollbarOrientation: ScrollbarOrientation.bottom,
                            radius: const Radius.circular(2),
                            thickness: 2.5,
                            thumbColor: cs.onSurfaceVariant.withValues(
                              alpha: .52,
                            ),
                            child: ScrollConfiguration(
                              behavior: scrollBehavior.copyWith(
                                scrollbars: false,
                                dragDevices: {
                                  ...scrollBehavior.dragDevices,
                                  PointerDeviceKind.mouse,
                                },
                              ),
                              child: SingleChildScrollView(
                                key: const ValueKey('editor-tools-scroll'),
                                controller: _scroll,
                                primary: false,
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.only(bottom: 4),
                                physics: AppMotion.scrollPhysics(
                                  context,
                                  alwaysScrollable: false,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    for (final tool in tools)
                                      SizedBox.square(
                                        dimension: slot,
                                        child: IconButton(
                                          key: ValueKey(tool.id),
                                          tooltip: tool.label,
                                          onPressed: tool.invoke,
                                          isSelected: tool.selected,
                                          icon: Icon(tool.icon, size: iconSize),
                                          style: IconButton.styleFrom(
                                            padding: EdgeInsets.zero,
                                            minimumSize: Size.zero,
                                            tapTargetSize: MaterialTapTargetSize
                                                .shrinkWrap,
                                            foregroundColor: foreground,
                                            backgroundColor:
                                                tool.selected == true
                                                ? selectedFill
                                                : null,
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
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
