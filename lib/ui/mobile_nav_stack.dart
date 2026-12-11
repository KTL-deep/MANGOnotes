import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'motion.dart';

/// iOS-style 3-pane interactive push/pop parallax navigation stack for mobile:
///   0 = Folders
///   1 = Notes List / Attachments
///   2 = Note Editor
///
/// Supports:
/// - 1:1 finger-tracking horizontal drag (full-canvas on Folders/Editor,
///   edge strips + empty canvas on Notes List without stealing card swipes)
/// - Parallax shift (`-30%`) + subtle scrim on the underlying pane
/// - Soft left-edge drop shadow on the sliding foreground pane
/// - Velocity-preserving critically-damped spring settlement
/// - Full Reduced Motion accessibility fallback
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
  late final AnimationController _controller;
  int _dragStartPage = 0;
  double _dragMin = 0.0;
  double _dragMax = 2.0;
  bool _dragging = false;
  bool _preparedEditorForDrag = false;
  int? _settlingTarget;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(
      vsync: this,
      value: widget.page.clamp(0, 2).toDouble(),
    )..addStatusListener(_onStatusChanged);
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

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      if (_settlingTarget != null) {
        final snapped = _settlingTarget!.toDouble();
        _settlingTarget = null;
        if ((_controller.value - snapped).abs() > 0.0001) {
          _controller.value = snapped;
        }
      }
    }
  }

  void _animateToPage(int target, {double velocity = 0.0}) {
    final clampedTarget = target.clamp(0, 2);
    final reduced = mounted && MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      _settlingTarget = null;
      _controller.stop();
      _controller.value = clampedTarget.toDouble();
      return;
    }
    _settlingTarget = clampedTarget;
    final current = _controller.value.clamp(0.0, 2.0);
    if ((current - clampedTarget).abs() < 0.001 && velocity.abs() < 0.01) {
      _settlingTarget = null;
      _controller.value = clampedTarget.toDouble();
      return;
    }
    final sim = SpringSimulation(
      AppMotion.iosNavSpring,
      current,
      clampedTarget.toDouble(),
      velocity.clamp(-4.5, 4.5),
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

  Widget _buildPane(BuildContext context, int index) {
    return switch (index) {
      0 => RepaintBoundary(
        key: const ValueKey('mobile-pane-0'),
        child: widget.foldersBuilder(context),
      ),
      1 => RepaintBoundary(
        key: const ValueKey('mobile-pane-1'),
        child: widget.listBuilder(context),
      ),
      _ => RepaintBoundary(
        key: const ValueKey('mobile-pane-2'),
        child: widget.editorBuilder(context),
      ),
    };
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatusChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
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
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  final p = _controller.value.clamp(0.0, 2.0);
                  final base = p.floor().clamp(0, 2);
                  final top = p.ceil().clamp(0, 2);
                  final t = (p - base).clamp(0.0, 1.0);

                  if (base == top || t <= 0.001) {
                    return _buildPane(context, base);
                  }
                  if (t >= 0.999) {
                    return _buildPane(context, top);
                  }

                  final scrimAlpha = (isDark ? 0.28 : 0.11) * t;
                  final shadowAlpha =
                      (isDark ? 0.42 : 0.14) * (1.0 - t * 0.35);

                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      // Underlying pane: shifts left with iOS 30% parallax + scrim
                      IgnorePointer(
                        child: Transform.translate(
                          offset: Offset(-0.30 * width * t, 0),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              _buildPane(context, base),
                              ColoredBox(
                                color: Colors.black.withValues(
                                  alpha: scrimAlpha,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // Foreground pane: slides smoothly from right with soft edge shadow
                      Transform.translate(
                        offset: Offset((1.0 - t) * width, 0),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: shadowAlpha,
                                ),
                                blurRadius: 24,
                                spreadRadius: -2,
                                offset: const Offset(-6, 0),
                              ),
                            ],
                          ),
                          child: _buildPane(context, top),
                        ),
                      ),
                    ],
                  );
                },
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
