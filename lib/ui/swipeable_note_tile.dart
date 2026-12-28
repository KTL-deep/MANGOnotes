import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'icons.dart';
import 'motion.dart';
import 'theme.dart';

enum _SwipeAction { pin, share, move, delete }

/// Two-step spring-physics swipeable note tile:
/// - Swipe left: reveals and latches a circular 3-action tray (left-to-right:
///   Share, Move to folder, Delete — right-to-left: Delete, Move, Share).
///   A second swipe left while open (or deep drag) immediately triggers Delete.
/// - Swipe right: reveals and latches the circular Pin/Unpin button.
///   A second swipe right while open (or deep drag) immediately toggles Pin.
class SwipeableNoteTile extends StatefulWidget {
  final String noteId;
  final bool enabled;
  final bool isPinned;
  final bool showShare;
  final String pinLabel;
  final String moveLabel;
  final String shareLabel;
  final String deleteLabel;
  final ValueNotifier<String?> activeOpenId;
  final VoidCallback onPin;
  final VoidCallback onMove;
  final VoidCallback onShare;
  final VoidCallback onDelete;
  final Widget child;
  final Color? backgroundColor;

  const SwipeableNoteTile({
    super.key,
    required this.noteId,
    required this.enabled,
    required this.isPinned,
    this.showShare = true,
    required this.pinLabel,
    required this.moveLabel,
    required this.shareLabel,
    required this.deleteLabel,
    required this.activeOpenId,
    required this.onPin,
    required this.onMove,
    required this.onShare,
    required this.onDelete,
    required this.child,
    this.backgroundColor,
  });

  @override
  State<SwipeableNoteTile> createState() => _SwipeableNoteTileState();
}

class _SwipeableNoteTileState extends State<SwipeableNoteTile> with SingleTickerProviderStateMixin {
  static const double _circleSize = 44.0;
  static const double _pinTrayWidth = 72.0;
  static const double _rightTrayWidth = 176.0; // 12 + 44 + 10 + 44 + 10 + 44 + 12
  static const double _deepTriggerOffset = 72.0;
  double get _actionTrayWidth => widget.showShare ? _rightTrayWidth : 122.0;

  late final AnimationController _controller;
  double _offset = 0.0;
  double _dragStartOffset = 0.0;
  bool _crossedDeep = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this)
      ..addListener(() {
        if (mounted) {
          setState(() => _offset = _controller.value);
        }
      });
    widget.activeOpenId.addListener(_onActiveChanged);
  }

  @override
  void didUpdateWidget(covariant SwipeableNoteTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeOpenId != widget.activeOpenId) {
      oldWidget.activeOpenId.removeListener(_onActiveChanged);
      widget.activeOpenId.addListener(_onActiveChanged);
    }
    if (!widget.enabled && _offset != 0.0) {
      _animateTo(0.0);
    }
  }

  void _onActiveChanged() {
    if (widget.activeOpenId.value != widget.noteId && _offset != 0.0) {
      _animateTo(0.0);
    }
  }

  void _animateTo(double target, {double velocity = 0.0}) {
    final reduced = mounted && MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      _controller.stop();
      setState(() => _offset = target);
      return;
    }
    final sim = SpringSimulation(AppMotion.defaultSpatial, _offset, target, velocity);
    _controller.animateWith(sim);
  }

  void _close() {
    if (widget.activeOpenId.value == widget.noteId) {
      widget.activeOpenId.value = null;
    }
    _animateTo(0.0);
  }

  void _onDragStart(DragStartDetails details) {
    if (!widget.enabled) return;
    _controller.stop();
    _dragStartOffset = _offset;
    _crossedDeep = false;
    if (widget.activeOpenId.value != null && widget.activeOpenId.value != widget.noteId) {
      widget.activeOpenId.value = null;
    }
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    final next = (_offset + details.delta.dx).clamp(
      -(_actionTrayWidth + _deepTriggerOffset + 36),
      _pinTrayWidth + _deepTriggerOffset + 36,
    );
    final nowDeep =
        next <= -(_actionTrayWidth + _deepTriggerOffset) ||
        next >= (_pinTrayWidth + _deepTriggerOffset);
    if (nowDeep && !_crossedDeep) {
      _crossedDeep = true;
      HapticFeedback.mediumImpact();
    } else if (!nowDeep && _crossedDeep) {
      _crossedDeep = false;
    }
    setState(() => _offset = next);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!widget.enabled) return;
    final vx = details.primaryVelocity ?? 0.0;

    // 1. Was already latched LEFT (actions open) and user swiped LEFT a second time -> Delete!
    final wasLatchedLeft = _dragStartOffset <= -(_actionTrayWidth * 0.65);
    if (wasLatchedLeft && (_offset < _dragStartOffset - 32 || vx < -320)) {
      HapticFeedback.mediumImpact();
      _close();
      widget.onDelete();
      return;
    }

    // 2. Was already latched RIGHT (pin open) and user swiped RIGHT a second time -> Pin/Unpin!
    final wasLatchedRight = _dragStartOffset >= (_pinTrayWidth * 0.65);
    if (wasLatchedRight && (_offset > _dragStartOffset + 32 || vx > 320)) {
      HapticFeedback.mediumImpact();
      _close();
      widget.onPin();
      return;
    }

    // 3. Deep single-swipe thresholds
    if (_offset <= -(_actionTrayWidth + _deepTriggerOffset)) {
      HapticFeedback.mediumImpact();
      _close();
      widget.onDelete();
      return;
    }
    if (_offset >= (_pinTrayWidth + _deepTriggerOffset)) {
      HapticFeedback.mediumImpact();
      _close();
      widget.onPin();
      return;
    }

    // 4. First swipe latches the tray open; returning swipe snaps closed.
    if (_offset < -36 || (vx < -280 && _offset < 0)) {
      widget.activeOpenId.value = widget.noteId;
      HapticFeedback.selectionClick();
      _animateTo(-_actionTrayWidth, velocity: vx.clamp(-600, 600));
    } else if (_offset > 30 || (vx > 280 && _offset > 0)) {
      widget.activeOpenId.value = widget.noteId;
      HapticFeedback.selectionClick();
      _animateTo(_pinTrayWidth, velocity: vx.clamp(-600, 600));
    } else {
      _close();
    }
  }

  Widget _actionCircle({
    required Key key,
    required _SwipeAction action,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    double scale = 1.0,
  }) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final bg = widget.backgroundColor ?? cs.surfaceContainerLow;
    final accent = cs.primary;
    final fill = switch (action) {
      _SwipeAction.pin => accent,
      _SwipeAction.delete => dark ? const Color(0xffdf9f96) : const Color(0xffa34b42),
      _SwipeAction.share => Color.alphaBlend(
        accent.withValues(alpha: dark ? .22 : .14), bg),
      _SwipeAction.move => Color.alphaBlend(
        accent.withValues(alpha: dark ? .46 : .34), bg),
    };
    // Preserve the approved tonal hierarchy, while keeping custom accents
    // readable even when the blended circle is close to the primary token.
    final foreground = switch (action) {
      _SwipeAction.pin => cs.onPrimary,
      _SwipeAction.delete => FolioTheme.contrastingOnColor(fill),
      _ => FolioTheme.contrastRatio(accent, fill) >= 3
          ? accent : FolioTheme.contrastingOnColor(fill),
    };
    final button = Semantics(
      label: label,
      button: true,
      child: Tooltip(
        message: label,
        child: Material(
          color: fill,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: key,
            customBorder: const CircleBorder(),
            onTap: () {
              _close();
              onTap();
            },
            child: SizedBox(
              width: _circleSize,
              height: _circleSize,
              child: Center(child: Icon(icon, color: foreground, size: 21)),
            ),
          ),
        ),
      ),
    );
    if (reduced) return button;
    return Transform.scale(scale: scale, child: button);
  }

  @override
  void dispose() {
    widget.activeOpenId.removeListener(_onActiveChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final cs = Theme.of(context).colorScheme;
    final pinProgress = (_offset / _pinTrayWidth).clamp(0.0, 1.0);
    final rightProgress = (-_offset / _actionTrayWidth).clamp(0.0, 1.0);
    final pinScale = _crossedDeep && _offset > 0 ? 1.12 : 0.72 + (0.28 * pinProgress);
    final rightBaseScale = 0.72 + (0.28 * rightProgress);
    final deleteScale = _crossedDeep && _offset < 0 ? 1.12 : rightBaseScale;

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: () => _animateTo(0.0),
      child: ClipRect(
        child: Stack(
          children: [
            if (_offset > 0.5)
              Positioned.fill(
                child: ColoredBox(
                  color: widget.backgroundColor ?? cs.surfaceContainerLow,
                  child: Row(
                    children: [
                      SizedBox(
                        width: _offset.clamp(_pinTrayWidth, 180.0),
                        child: Center(
                          child: _actionCircle(
                            key: ValueKey('swipe-pin-${widget.noteId}'),
                            action: _SwipeAction.pin,
                            icon: AppIcons.pinned,
                            label: widget.pinLabel,
                            onTap: widget.onPin,
                            scale: pinScale,
                          ),
                        ),
                      ),
                      const Expanded(child: SizedBox.shrink()),
                    ],
                  ),
                ),
              ),
            if (_offset < -0.5)
              Positioned.fill(
                child: ColoredBox(
                  color: widget.backgroundColor ?? cs.surfaceContainerLow,
                  child: Row(
                    children: [
                      const Expanded(child: SizedBox.shrink()),
                      SizedBox(
                        width: (-_offset).clamp(_actionTrayWidth, 320.0),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              if (widget.showShare) ...[
                                _actionCircle(
                                  key: ValueKey('swipe-share-${widget.noteId}'),
                                  action: _SwipeAction.share,
                                  icon: AppIcons.share,
                                  label: widget.shareLabel,
                                  onTap: widget.onShare,
                                  scale: rightBaseScale,
                                ),
                                const SizedBox(width: 10),
                              ],
                              _actionCircle(
                                key: ValueKey('swipe-move-${widget.noteId}'),
                                action: _SwipeAction.move,
                                icon: AppIcons.move,
                                label: widget.moveLabel,
                                onTap: widget.onMove,
                                scale: rightBaseScale,
                              ),
                              const SizedBox(width: 10),
                              _actionCircle(
                                key: ValueKey('swipe-delete-${widget.noteId}'),
                                action: _SwipeAction.delete,
                                icon: AppIcons.trash,
                                label: widget.deleteLabel,
                                onTap: widget.onDelete,
                                scale: deleteScale,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Transform.translate(
              offset: Offset(_offset, 0),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _offset != 0.0 ? _close : null,
                child: AbsorbPointer(absorbing: _offset != 0.0, child: widget.child),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
