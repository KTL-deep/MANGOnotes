import 'package:flutter/material.dart';

/// Draggable vertical pane splitter with subtle hover highlight and double-tap reset.
class SplitDivider extends StatefulWidget {
  final ValueChanged<double> onDelta;
  final VoidCallback? onDragEnd;
  final VoidCallback? onReset;
  final String? tooltip;

  const SplitDivider({
    super.key,
    required this.onDelta,
    this.onDragEnd,
    this.onReset,
    this.tooltip,
  });

  @override
  State<SplitDivider> createState() => _SplitDividerState();
}

class _SplitDividerState extends State<SplitDivider> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = _hovered || _dragging;
    final bar = MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => setState(() => _dragging = true),
        onHorizontalDragUpdate: (d) => widget.onDelta(d.delta.dx),
        onHorizontalDragEnd: (_) {
          setState(() => _dragging = false);
          widget.onDragEnd?.call();
        },
        onHorizontalDragCancel: () {
          setState(() => _dragging = false);
          widget.onDragEnd?.call();
        },
        onDoubleTap: widget.onReset,
        child: SizedBox(
          width: 7,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: active ? 3 : 1,
              decoration: BoxDecoration(
                color: active
                    ? cs.primary.withValues(alpha: .65)
                    : cs.outlineVariant.withValues(alpha: .55),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
    return widget.tooltip == null ? bar : Tooltip(message: widget.tooltip!, child: bar);
  }
}
