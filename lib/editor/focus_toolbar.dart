import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/motion.dart';

class FocusTool {
  final String id;
  final String label;
  final IconData icon;
  final VoidCallback? invoke;
  final bool? selected;
  final String? glyph;
  final Color? tint;
  final List<FocusTool> choices;

  const FocusTool(
    this.id,
    this.label,
    this.icon,
    this.invoke, {
    this.selected,
    this.glyph,
    this.tint,
    this.choices = const [],
  });
}

class FocusToolbar extends StatefulWidget {
  final bool phone;
  final FocusTool paragraphStyle;
  final GlobalKey<PopupMenuButtonState<FocusTool>> paragraphMenuKey;
  final List<FocusTool> tools;

  const FocusToolbar({
    super.key,
    required this.phone,
    required this.paragraphStyle,
    required this.paragraphMenuKey,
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

  /// A regular vertical mouse wheel also moves this horizontal strip.
  void _scrollWithWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return;
    }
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
      position.pointerScroll(delta);
      signal.respond(allowPlatformDefault: false);
    });
  }

  Widget _button(
    FocusTool tool,
    double slot,
    double iconSize,
    Color selectedFill,
  ) {
    final cs = Theme.of(context).colorScheme;
    final selected = tool.selected == true;
    final glyph = tool.glyph == null
        ? Icon(tool.icon, size: iconSize)
        : Text(
            tool.glyph!,
            textScaler: TextScaler.noScaling,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          );
    if (tool.choices.isEmpty) {
      return SizedBox.square(
        dimension: slot,
        child: IconButton(
          key: ValueKey(tool.id),
          tooltip: tool.label,
          onPressed: tool.invoke,
          isSelected: tool.selected,
          icon: glyph,
          style: IconButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: cs.onSurface,
            backgroundColor: selected ? selectedFill : null,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      );
    }

    const itemHeight = 44.0;
    final insets = MediaQuery.viewInsetsOf(context);
    final safe = MediaQuery.paddingOf(context);
    final maxMenuHeight = math.max(
      itemHeight,
      MediaQuery.sizeOf(context).height - insets.bottom - safe.vertical - 100,
    );
    final menuHeight = math.min(
      maxMenuHeight,
      tool.choices.length * itemHeight + 16,
    );
    final isStyle = identical(tool, widget.paragraphStyle);
    return KeyedSubtree(
      key: ValueKey(tool.id),
      child: PopupMenuButton<FocusTool>(
        key: isStyle ? widget.paragraphMenuKey : null,
        tooltip: tool.label,
        // Stay in the editor: a menu click must not hide the IME or replace its selection.
        requestFocus: false,
        position: widget.phone
            ? PopupMenuPosition.over
            : PopupMenuPosition.under,
        offset: widget.phone ? Offset(0, -menuHeight - 4) : Offset.zero,
        constraints: BoxConstraints(
          minWidth: 235,
          maxWidth: 310,
          maxHeight: maxMenuHeight,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onOpened: AppMotion.hapticSelection,
        onSelected: (choice) {
          if (mounted) choice.invoke?.call();
        },
        itemBuilder: (_) => [
          for (final choice in tool.choices)
            PopupMenuItem<FocusTool>(
              key: ValueKey(choice.id),
              value: choice,
              height: itemHeight,
              enabled: choice.invoke != null,
              child: TextFieldTapRegion(
                child: Row(
                  children: [
                    Icon(
                      choice.icon,
                      size: 18,
                      color: choice.tint ?? cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(choice.label)),
                    if (choice.selected == true) ...[
                      const SizedBox(width: 8),
                      Icon(Icons.check_rounded, size: 18, color: cs.primary),
                    ],
                  ],
                ),
              ),
            ),
        ],
        child: Semantics(
          button: true,
          selected: selected,
          child: Container(
            width: slot,
            height: slot,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? selectedFill : null,
              borderRadius: BorderRadius.circular(10),
            ),
            child: glyph,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final phone = widget.phone;
    final inset = phone
        ? (MediaQuery.sizeOf(context).width < 340 ? 1.0 : 7.0)
        : 14.0;
    final slot = phone ? 44.0 : 38.0;
    final iconSize = phone ? 20.0 : 19.0;
    final height = phone ? 52.0 : 46.0;
    final selectedFill = cs.primary.withValues(alpha: dark ? .21 : .17);
    final keyboard = phone && MediaQuery.viewInsetsOf(context).bottom > 40;
    final scrollBehavior = ScrollConfiguration.of(context);
    return TextFieldTapRegion(
      child: FocusScope(
        canRequestFocus: false,
        descendantsAreFocusable: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(inset, 4, inset, keyboard ? 4 : 8),
          child: Align(
            alignment: Alignment.center,
            heightFactor: 1,
            child: Container(
              key: const ValueKey('editor-toolbar'),
              height: height,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                color: dark ? cs.surfaceContainer : cs.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: .75),
                ),
              ),
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: _scrollWithWheel,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _button(
                      widget.paragraphStyle,
                      slot,
                      iconSize,
                      selectedFill,
                    ),
                    Flexible(
                      child: RawScrollbar(
                        controller: _scroll,
                        thumbVisibility: true,
                        interactive: !phone,
                        scrollbarOrientation: ScrollbarOrientation.bottom,
                        radius: const Radius.circular(2),
                        thickness: 2,
                        thumbColor: cs.onSurfaceVariant.withValues(alpha: .52),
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
                            padding: const EdgeInsets.only(bottom: 3),
                            physics: AppMotion.scrollPhysics(
                              context,
                              alwaysScrollable: false,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final tool in widget.tools)
                                  _button(tool, slot, iconSize, selectedFill),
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
          ),
        ),
      ),
    );
  }
}
