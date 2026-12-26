import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Touch folder gesture: a stationary hold opens the context menu on release.
/// A drag avatar (and therefore drop targets) exists only after intentional
/// movement following the hold. Ordinary taps and scrolls still win normally.
class HoldMoveDraggable<T extends Object> extends StatefulWidget {
  const HoldMoveDraggable({
    super.key,
    required this.data,
    required this.child,
    required this.feedback,
    required this.childWhenDragging,
    required this.onHold,
    required this.onDragStarted,
    required this.onDragEnd,
    this.delay = const Duration(milliseconds: 260),
  });

  final T data;
  final Widget child, feedback, childWhenDragging;
  final VoidCallback onHold, onDragStarted;
  final DragEndCallback onDragEnd;
  final Duration delay;

  @override
  State<HoldMoveDraggable<T>> createState() => _HoldMoveDraggableState<T>();
}

class _HoldMoveDraggableState<T extends Object>
    extends State<HoldMoveDraggable<T>> {
  int? _pointer;
  bool _armed = false;

  bool _arm(int pointer) {
    if (!mounted || pointer != _pointer) return false;
    _armed = true;
    return true;
  }

  void _start(int pointer) {
    if (_pointer == pointer) _armed = false;
  }

  void _finish(PointerEvent event, {required bool cancelled}) {
    if (_pointer != event.pointer) return;
    final menu = _armed && !cancelled;
    _pointer = null;
    _armed = false;
    if (menu && mounted) widget.onHold();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      if (_pointer == null && event.buttons == kPrimaryButton) {
        _pointer = event.pointer;
        _armed = false;
      }
    },
    onPointerUp: (event) => _finish(event, cancelled: false),
    onPointerCancel: (event) => _finish(event, cancelled: true),
    child: _MotionDraggable<T>(
      data: widget.data,
      feedback: widget.feedback,
      childWhenDragging: widget.childWhenDragging,
      delay: widget.delay,
      onArm: _arm,
      onMotion: _start,
      onDragStarted: widget.onDragStarted,
      onDragEnd: widget.onDragEnd,
      child: widget.child,
    ),
  );
}

class _MotionDraggable<T extends Object> extends Draggable<T> {
  const _MotionDraggable({
    required super.data,
    required super.child,
    required super.feedback,
    required super.childWhenDragging,
    required super.onDragStarted,
    required super.onDragEnd,
    required this.delay,
    required this.onArm,
    required this.onMotion,
  }) : super(
        maxSimultaneousDrags: 1,
        dragAnchorStrategy: pointerDragAnchorStrategy,
      );

  final Duration delay;
  final bool Function(int) onArm;
  final void Function(int) onMotion;

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => _HeldMotionRecognizer(
    delay: delay,
    onArm: onArm,
    onMotion: onMotion,
    allowedButtonsFilter: allowedButtonsFilter,
  )..onStart = (position) {
      final result = onStart(position);
      if (result != null) HapticFeedback.selectionClick();
      return result;
    };
}

class _HeldMotionRecognizer extends MultiDragGestureRecognizer {
  _HeldMotionRecognizer({
    required this.delay,
    required this.onArm,
    required this.onMotion,
    super.allowedButtonsFilter,
  }) : super(debugOwner: null);

  final Duration delay;
  final bool Function(int) onArm;
  final void Function(int) onMotion;

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _HeldMotionPointer(
        event.position, event.kind, gestureSettings,
        pointer: event.pointer, delay: delay,
        onArm: onArm, onMotion: onMotion,
      );

  @override
  String get debugDescription => 'hold then move folder';
}

class _HeldMotionPointer extends MultiDragPointerState {
  _HeldMotionPointer(
    super.initialPosition, super.kind, super.gestureSettings, {
    required this.pointer,
    required Duration delay,
    required this.onArm,
    required this.onMotion,
  }) {
    _timer = Timer(delay, _held);
  }

  final int pointer;
  final bool Function(int) onArm;
  final void Function(int) onMotion;
  Timer? _timer;
  GestureMultiDragStartCallback? _starter;
  bool _elapsed = false;
  bool _ready = false;

  void _held() {
    _timer = null;
    _elapsed = true;
    if (_starter != null) {
      _ready = onArm(pointer);
    } else {
      // Claim against the row's tap and the scrollable, but do not start a
      // DragAvatar until movement actually occurs.
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    _starter = starter;
    if (_elapsed) _ready = onArm(pointer);
  }

  @override
  void checkForResolutionAfterMove() {
    final delta = pendingDelta;
    if (delta == null) return;
    final slop = computeHitSlop(kind, gestureSettings);
    if (!_elapsed) {
      // A quick swipe is a scroll, not a held folder.
      if (_timer != null && delta.distance > slop) {
        _timer?.cancel();
        _timer = null;
        resolve(GestureDisposition.rejected);
      }
      return;
    }
    if (!_ready || _starter == null || delta.distance <= math.max(12, slop)) {
      return;
    }
    final starter = _starter!;
    _starter = null;
    _ready = false;
    onMotion(pointer);
    starter(initialPosition);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _starter = null;
    super.dispose();
  }
}
