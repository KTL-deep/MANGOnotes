import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Arm a folder drag at 260ms; open the menu at 400ms if motion has not
/// started. No avatar or drop zones appear until intentional motion; ordinary
/// taps and scrolls before the arm deadline still win normally.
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
    this.menuDelay = const Duration(milliseconds: 400),
  });

  final T data;
  final Widget child, feedback, childWhenDragging;
  final VoidCallback onHold, onDragStarted;
  final DragEndCallback onDragEnd;
  final Duration delay, menuDelay;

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

  void _menu(int pointer) {
    if (mounted && _pointer == pointer && _armed) {
      _armed = false;
      widget.onHold();
    }
  }

  void _start(int pointer) {
    if (_pointer == pointer) _armed = false;
  }

  void _finish(PointerEvent event) {
    if (_pointer != event.pointer) return;
    _pointer = null;
    _armed = false;
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      if (_pointer == null && event.buttons == kPrimaryButton) {
        _pointer = event.pointer;
        _armed = false;
      }
    },
    onPointerUp: _finish,
    onPointerCancel: _finish,
    child: _MotionDraggable<T>(
      data: widget.data,
      feedback: widget.feedback,
      childWhenDragging: widget.childWhenDragging,
      delay: widget.delay,
      menuDelay: widget.menuDelay,
      onMenu: _menu,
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
    required this.menuDelay,
    required this.onMenu,
    required this.onArm,
    required this.onMotion,
  }) : super(
         maxSimultaneousDrags: 1,
         dragAnchorStrategy: pointerDragAnchorStrategy,
       );

  final Duration delay, menuDelay;
  final bool Function(int) onArm;
  final void Function(int) onMotion, onMenu;

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) =>
      _HeldMotionRecognizer(
          delay: delay,
          menuDelay: menuDelay,
          onMenu: onMenu,
          onArm: onArm,
          onMotion: onMotion,
          allowedButtonsFilter: allowedButtonsFilter,
        )
        ..onStart = (position) {
          final result = onStart(position);
          if (result != null) HapticFeedback.selectionClick();
          return result;
        };
}

class _HeldMotionRecognizer extends MultiDragGestureRecognizer {
  _HeldMotionRecognizer({
    required this.delay,
    required this.menuDelay,
    required this.onMenu,
    required this.onArm,
    required this.onMotion,
    super.allowedButtonsFilter,
  }) : super(debugOwner: null);

  final Duration delay, menuDelay;
  final bool Function(int) onArm;
  final void Function(int) onMotion, onMenu;

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _HeldMotionPointer(
        event.position,
        event.kind,
        gestureSettings,
        pointer: event.pointer,
        delay: delay,
        menuDelay: menuDelay,
        onArm: onArm,
        onMotion: onMotion,
        onMenu: onMenu,
      );

  @override
  String get debugDescription => 'hold then move folder';
}

class _HeldMotionPointer extends MultiDragPointerState {
  _HeldMotionPointer(
    super.initialPosition,
    super.kind,
    super.gestureSettings, {
    required this.pointer,
    required Duration delay,
    required Duration menuDelay,
    required this.onMenu,
    required this.onArm,
    required this.onMotion,
  }) {
    _timer = Timer(delay, _held);
    _menuTimer = Timer(menuDelay, _showMenu);
  }

  final int pointer;
  final bool Function(int) onArm;
  final void Function(int) onMotion, onMenu;
  Timer? _timer, _menuTimer;
  GestureMultiDragStartCallback? _starter;
  Offset _armDelta = Offset.zero;
  bool _elapsed = false;
  bool _ready = false;

  void _held() {
    _timer = null;
    _elapsed = true;
    _armDelta = pendingDelta ?? Offset.zero;
    if (_starter != null) {
      _ready = onArm(pointer);
    } else {
      // Claim against the row's tap and the scrollable, but do not start a
      // DragAvatar until movement actually occurs.
      resolve(GestureDisposition.accepted);
    }
  }

  void _showMenu() {
    _menuTimer = null;
    if (!_ready || _starter == null) return;
    _ready = false;
    _starter = null;
    onMenu(pointer);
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
        _menuTimer?.cancel();
        _menuTimer = null;
        resolve(GestureDisposition.rejected);
      }
      return;
    }
    if (!_ready ||
        _starter == null ||
        (delta - _armDelta).distance <= math.max(12, slop)) {
      return;
    }
    final starter = _starter!;
    _starter = null;
    _ready = false;
    _menuTimer?.cancel();
    _menuTimer = null;
    onMotion(pointer);
    starter(initialPosition);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _menuTimer?.cancel();
    _menuTimer = null;
    _starter = null;
    super.dispose();
  }
}
