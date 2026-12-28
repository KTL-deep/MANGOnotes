import 'dart:async';
import 'package:flutter/widgets.dart';
import '../platform.dart';

/// One instance per actual note window, not per note/editor or global process.
/// Protection follows the note’s saved flag, not its temporary PIN unlock.
/// Native authentication independently protects its prompt.
class ScreenCapturePolicy extends StatefulWidget {
  const ScreenCapturePolicy({
    super.key,
    required this.protectedNote,
    this.apply = Native.setScreenProtected,
    this.russian = false,
    required this.child,
  });

  final bool protectedNote;
  final bool russian;
  final Future<bool> Function(bool) apply;
  final Widget child;

  @override
  State<ScreenCapturePolicy> createState() => _ScreenCapturePolicyState();
}

class _ScreenCapturePolicyState extends State<ScreenCapturePolicy> {
  int _revision = 0;
  bool _nativeProtectionReady = false;
  bool _failed = false;

  void _update({bool immediate = false}) {
    final revision = ++_revision;
    final requested = widget.protectedNote;
    if (requested) {
      _nativeProtectionReady = false;
      _failed = false;
    }
    void send() {
      if (!mounted || revision != _revision) return;
      unawaited(() async {
        bool applied = false;
        try {
          applied = await widget.apply(requested);
        } catch (_) {
          // Fail closed rather than render protected content without native protection.
        }
        if (!mounted || revision != _revision || !requested) return;
        setState(() {
          _nativeProtectionReady = applied;
          _failed = !applied;
        });
      }());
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
    _update(immediate: widget.protectedNote);
  }

  @override
  void didUpdateWidget(covariant ScreenCapturePolicy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.protectedNote != widget.protectedNote) {
      _update(immediate: widget.protectedNote);
    }
  }

  @override
  void dispose() {
    _revision++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hidden = widget.protectedNote && !_nativeProtectionReady;
    // Keep editor state mounted, but never paint sensitive content before the
    // native window has acknowledged protection. Clearing waits for ordinary paint.
    return Stack(
      fit: StackFit.passthrough,
      alignment: Alignment.topLeft,
      children: [
        Visibility(
          visible: !hidden,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: widget.child,
        ),
        if (hidden && _failed)
          Positioned.fill(
            child: Center(
              child: GestureDetector(
                onTap: () => setState(() => _update(immediate: true)),
                child: Text(
                  widget.russian
                      ? 'Не удалось защитить экран. Повторить'
                      : 'Screen protection unavailable. Tap to retry.',
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.ltr,
                ),
              ),
            ),
          ),
      ],
    );
  }
}