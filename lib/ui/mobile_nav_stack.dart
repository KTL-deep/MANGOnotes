import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'motion.dart';

/// iOS-style 3-pane interactive push/pop parallax navigation stack for mobile:
///   0 = Folders
///   1 = Notes List / Attachments
///   2 = Note Editor
///
/// Key architecture guarantees:
/// - Panes are built outside [AnimatedBuilder] (cached via `child`) and kept
///   in keyed slots (`nav-slot-0/1/2`), so heavy trees like `NoteEditor` and
///   `noteList` NEVER rebuild or unmount/remount during 60/120fps animations.
/// - Every foreground pane renders on an opaque surface with a left-edge shadow
///   while the underlying pane shifts left by `-30%` with a subtle scrim —
///   ensuring `Editor ↔ List` looks and feels identical to `List ↔ Folders`.
/// - Velocity-preserving spring settlement with tight tail tolerance avoids
///   sluggish end-of-transition hangs.
class MobileNavStack extends StatefulWidget {
  final int page;
  final WidgetBuilder foldersBuilder;
  final WidgetBuilder listBuilder;
  final WidgetBuilder editorBuilder;
  final bool Function() canGoToEditor;
  final VoidCallback? onPrepareEditor;
  final ValueChanged<int> onPageChanged;

  const MobileNavStack({
    super.key,
    required this.page,
    required this.foldersBuilder,
    required this.listBuilder,
    required this.editorBuilder,
    required this.canGoToEditor,
    this.onPrepareEditor,
    required this.onPageChanged,
  });

  @override
  State<MobileNavStack> createState() => _MobileNavStackState();
}

class _MobileNavStackState extends State<MobileNavStack>
    with SingleTickerProviderStateMixin {
  static const Tolerance _navTolerance = Tolerance(
    distance: 0.003,
    velocity: 0.015,
  );

  late final AnimationController _controller;
  int _visBase = 0;
  int _visTop = 0;
  int _dragStartPage = 0;
  double _dragMin = 0.0;
  double _dragMax = 2.0;
  double _clampMin = 0.0;
  double _clampMax = 2.0;
  bool _dragging = false;
  bool _preparedEditorForDrag = false;
  int? _settlingTarget;

  @override
  void initState() {
    super.initState();
    final initial = widget.page.clamp(0, 2);
    _visBase = initial;
    _visTop = initial;
    _controller = AnimationController.unbounded(
      vsync: this,
      value: initial.toDouble(),
    )
      ..addListener(_syncVisibleSlots)
      ..addStatusListener(_onStatusChanged);
  }

  @override
  void didUpdateWidget(covariant MobileNavStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.page != oldWidget.page) {
      if (_settlingTarget == widget.page) {
        // Already animating to this target from a completed drag.
        return;
      }
      _animateToPage(widget.page.clamp(0, 2));
    }
  }

  /// Updates which 1 or 2 slots are mounted. Only calls `setState` when the
  /// active integer pair changes (once at transition start and once at finish),
  /// never on per-frame ticks.
  void _syncVisibleSlots() {
    if (_settlingTarget != null) {
      // Slot pair is locked for the duration of this spring settlement so a
      // fast flick can never transiently mount an unrelated 3rd pane.
      return;
    }
    final p = _controller.value.clamp(_clampMin, _clampMax);
    int nextBase;
    int nextTop;
    if ((p - p.round()).abs() <= 0.002 && !_dragging) {
      final settled = p.round().clamp(0, 2);
      nextBase = settled;
      nextTop = settled;
    } else {
      nextBase = p.floor().clamp(0, 2);
      nextTop = p.ceil().clamp(0, 2);
    }
    if (nextBase != _visBase || nextTop != _visTop) {
      if (mounted) {
        setState(() {
          _visBase = nextBase;
          _visTop = nextTop;
        });
      }
    }
  }

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      if (_settlingTarget != null) {
        final snapped = _settlingTarget!.clamp(0, 2);
        _settlingTarget = null;
        _clampMin = 0.0;
        _clampMax = 2.0;
        if ((_controller.value - snapped).abs() > 0.0001) {
          _controller.value = snapped.toDouble();
        }
        if (_visBase != snapped || _visTop != snapped) {
          if (mounted) {
            setState(() {
              _visBase = snapped;
              _visTop = snapped;
            });
          }
        }
      }
    }
  }

  void _animateToPage(int target, {double velocity = 0.0}) {
    final clampedTarget = target.clamp(0, 2);
    final reduced = mounted && MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      _settlingTarget = null;
      _clampMin = 0.0;
      _clampMax = 2.0;
      _controller.stop();
      _controller.value = clampedTarget.toDouble();
      if (_visBase != clampedTarget || _visTop != clampedTarget) {
        setState(() {
          _visBase = clampedTarget;
          _visTop = clampedTarget;
        });
      }
      return;
    }
    final current = _controller.value.clamp(0.0, 2.0);
    if ((current - clampedTarget).abs() < 0.002 && velocity.abs() < 0.02) {
      _settlingTarget = null;
      _clampMin = 0.0;
      _clampMax = 2.0;
      _controller.value = clampedTarget.toDouble();
      if (_visBase != clampedTarget || _visTop != clampedTarget) {
        setState(() {
          _visBase = clampedTarget;
          _visTop = clampedTarget;
        });
      }
      return;
    }
    _settlingTarget = clampedTarget;
    final lo = current.floor().clamp(0, 2);
    final hi = current.ceil().clamp(0, 2);
    final nextBase = lo < clampedTarget ? lo : clampedTarget;
    final nextTop = hi > clampedTarget ? hi : clampedTarget;
    _clampMin = nextBase.toDouble();
    _clampMax = nextTop.toDouble();
    if (_visBase != nextBase || _visTop != nextTop) {
      setState(() {
        _visBase = nextBase;
        _visTop = nextTop;
      });
    }
    final sim = SpringSimulation(
      AppMotion.iosNavSpring,
      current,
      clampedTarget.toDouble(),
      velocity.clamp(-4.5, 4.5),
      tolerance: _navTolerance,
    );
    _controller.animateWith(sim);
  }

  void _beginDrag({required double minPage, required double maxPage}) {
    _controller.stop();
    _settlingTarget = null;
    _dragging = true;
    _preparedEditorForDrag = false;
    _dragStartPage = widget.page.clamp(0, 2);
    _dragMin = minPage;
    _dragMax = maxPage;
    _clampMin = minPage;
    _clampMax = maxPage;
    if (_dragStartPage == 2) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  void _updateDrag(DragUpdateDetails details, double width) {
    if (!_dragging || width <= 0) return;
    final nextRaw = _controller.value - (details.delta.dx / width);
    // Lazily ensure an editor note is selected when dragging forward 1 -> 2.
    if (_dragStartPage == 1 && nextRaw > 1.005) {
      if (!widget.canGoToEditor()) {
        _controller.value = 1.0;
        return;
      }
      if (!_preparedEditorForDrag) {
        _preparedEditorForDrag = true;
        widget.onPrepareEditor?.call();
      }
    }
    _controller.value = nextRaw.clamp(_dragMin, _dragMax);
  }

  void _endDrag(DragEndDetails details, double width) {
    if (!_dragging) return;
    _dragging = false;
    final vx = details.primaryVelocity ?? 0.0;
    final pageVelocity = width > 0 ? (-vx / width) : 0.0;
    final current = _controller.value;
    final delta = current - _dragStartPage;

    int target = _dragStartPage;
    if (delta > 0.24 || (delta > 0.03 && pageVelocity > 0.72)) {
      target = (_dragStartPage + 1).clamp(_dragMin.round(), _dragMax.round());
    } else if (delta < -0.24 || (delta < -0.03 && pageVelocity < -0.72)) {
      target = (_dragStartPage - 1).clamp(_dragMin.round(), _dragMax.round());
    }

    if (target == 2 && !widget.canGoToEditor()) {
      target = 1;
    }

    if (target != widget.page) {
      if (widget.page == 2) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      AppMotion.hapticSelection();
      _animateToPage(target, velocity: pageVelocity);
      widget.onPageChanged(target);
    } else {
      _animateToPage(target, velocity: pageVelocity);
    }
  }

  void _cancelDrag() {
    if (!_dragging) return;
    _dragging = false;
    _animateToPage(widget.page);
  }

  Widget _buildAnimatedSlot({
    required int index,
    required double width,
    required bool isDark,
    required Color opaqueBg,
    required Widget paneChild,
  }) {
    final cachedPane = RepaintBoundary(child: paneChild);
    return AnimatedBuilder(
      key: ValueKey('nav-slot-$index'),
      animation: _controller,
      child: cachedPane,
      builder: (context, child) {
        final p = _controller.value.clamp(_clampMin, _clampMax);
        // Delta relative to this slot:
        //   diff == 0  -> settled foreground
        //   diff < 0   -> sliding in from the right (foreground over index-1)
        //   diff > 0   -> sliding under index+1 with -30% parallax + scrim
        final diff = (p - index).clamp(-1.0, 1.0);
        final isUnderneath = diff > 0.001;
        final isSlidingForeground = diff < -0.001;

        final double dx;
        if (isUnderneath) {
          // Underlying pane: exact iOS -30% parallax.
          dx = -0.30 * width * diff;
        } else if (isSlidingForeground) {
          // Foreground sliding pane: slides from right edge (width -> 0).
          dx = -diff * width;
        } else {
          dx = 0.0;
        }

        final scrimAlpha = isUnderneath ? (isDark ? 0.28 : 0.11) * diff : 0.0;
        final progress = 1.0 + diff; // 0.0 at right edge -> 1.0 at rest
        final shadowAlpha = isSlidingForeground
            ? (isDark ? 0.42 : 0.14) * (1.0 - progress * 0.35)
            : 0.0;

        // Constant widget tree structure across settled / foreground /
        // underneath states so `child` (NoteEditor, noteList, sidebar) NEVER
        // unmounts or resets state when a swipe starts or settles.
        return IgnorePointer(
          ignoring: isUnderneath,
          child: Transform.translate(
            offset: Offset(dx, 0),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: opaqueBg,
                boxShadow: isSlidingForeground
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: shadowAlpha),
                          blurRadius: 24,
                          spreadRadius: -2,
                          offset: const Offset(-6, 0),
                        ),
                      ]
                    : null,
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  child!,
                  if (isUnderneath)
                    ColoredBox(
                      color: Colors.black.withValues(alpha: scrimAlpha),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _controller.removeListener(_syncVisibleSlots);
    _controller.removeStatusListener(_onStatusChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mount0 = _visBase <= 0 && _visTop >= 0;
    final mount1 = _visBase <= 1 && _visTop >= 1;
    final mount2 = _visBase <= 2 && _visTop >= 2;

    // Build participating panes once per state update (never per animation frame).
    final pane0 = mount0 ? widget.foldersBuilder(context) : null;
    final pane1 = mount1 ? widget.listBuilder(context) : null;
    final pane2 = mount2 ? widget.editorBuilder(context) : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth > 0
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        return Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: (_) {
                final cur = widget.page.clamp(0, 2);
                if (cur == 0) {
                  _beginDrag(minPage: 0.0, maxPage: 1.0);
                } else if (cur == 1) {
                  _beginDrag(
                    minPage: 0.0,
                    maxPage: widget.canGoToEditor() ? 2.0 : 1.0,
                  );
                } else {
                  _beginDrag(minPage: 1.0, maxPage: 2.0);
                }
              },
              onHorizontalDragUpdate: (d) => _updateDrag(d, width),
              onHorizontalDragEnd: (d) => _endDrag(d, width),
              onHorizontalDragCancel: _cancelDrag,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (pane0 != null)
                    _buildAnimatedSlot(
                      index: 0,
                      width: width,
                      isDark: isDark,
                      opaqueBg: cs.surfaceContainerLow,
                      paneChild: pane0,
                    ),
                  if (pane1 != null)
                    _buildAnimatedSlot(
                      index: 1,
                      width: width,
                      isDark: isDark,
                      opaqueBg: cs.surfaceContainerLow,
                      paneChild: pane1,
                    ),
                  if (pane2 != null)
                    _buildAnimatedSlot(
                      index: 2,
                      width: width,
                      isDark: isDark,
                      opaqueBg: cs.surface,
                      paneChild: pane2,
                    ),
                ],
              ),
            ),
            // Left-edge swipe-right strip: Editor (2) -> List (1) -> Folders (0)
            // Positioned below top bar so back buttons remain unobstructed.
            if (widget.page > 0)
              Positioned(
                left: 0,
                top: 56,
                bottom: 0,
                width: 40,
                child: GestureDetector(
                  key: const ValueKey('mobile-edge-back'),
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: (_) {
                    final cur = widget.page.clamp(1, 2);
                    _beginDrag(
                      minPage: (cur - 1).toDouble(),
                      maxPage: cur.toDouble(),
                    );
                  },
                  onHorizontalDragUpdate: (d) => _updateDrag(d, width),
                  onHorizontalDragEnd: (d) => _endDrag(d, width),
                  onHorizontalDragCancel: _cancelDrag,
                ),
              ),
            // Right-edge swipe-left strip on List (1): drag interactively to open Editor (2)
            // Never steals mid-card SwipeableNoteTile swipes.
            if (widget.page == 1)
              Positioned(
                right: 0,
                top: 56,
                bottom: 0,
                width: 36,
                child: GestureDetector(
                  key: const ValueKey('mobile-edge-forward'),
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: (_) {
                    _beginDrag(
                      minPage: 1.0,
                      maxPage: widget.canGoToEditor() ? 2.0 : 1.0,
                    );
                  },
                  onHorizontalDragUpdate: (d) => _updateDrag(d, width),
                  onHorizontalDragEnd: (d) => _endDrag(d, width),
                  onHorizontalDragCancel: _cancelDrag,
                ),
              ),
          ],
        );
      },
    );
  }
}
