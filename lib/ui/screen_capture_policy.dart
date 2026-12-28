import 'dart:async';
import 'package:flutter/widgets.dart';
import '../platform.dart';

/// One instance per actual note window, not per note/editor or global process.
/// Locked notes are already redacted by the editor; native authentication
/// independently asserts protection while its prompt is active.
class ScreenCapturePolicy extends StatefulWidget {
  const ScreenCapturePolicy({
    super.key,
    required this.locked,
    this.protectOnBackground = false,
    this.apply = Native.setScreenProtected,
    required this.child,
  });

  final bool locked;
  final bool protectOnBackground;
  final Future<bool> Function(bool) apply;
  final Widget child;

  @override
  State<ScreenCapturePolicy> createState() => _ScreenCapturePolicyState();
}

class _ScreenCapturePolicyState extends State<ScreenCapturePolicy>
    with WidgetsBindingObserver {
  bool _background = false;
  int _revision = 0;

  bool get _protected =>
      widget.locked || (_background && widget.protectOnBackground);

  void _update({bool immediate = false}) {
    final revision = ++_revision;
    void send() {
      if (!mounted || revision != _revision) return;
      unawaited(widget.apply(_protected));
    }
    if (immediate) {
      send();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => send());
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _update();
  }

  @override
  void didUpdateWidget(covariant ScreenCapturePolicy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.locked != widget.locked ||
        oldWidget.protectOnBackground != widget.protectOnBackground) {
      _update(immediate: _protected);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _background = state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    _update(immediate: _protected);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _revision++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}