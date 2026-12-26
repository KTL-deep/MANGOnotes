import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Folder body long press opens its menu at the hold deadline, never on up.
/// A separate drag handle is a sibling, so a stationary menu hold cannot
/// accidentally arm a reorder and normal taps/scrolls still win normally.
class FolderHoldMenu extends StatelessWidget {
  const FolderHoldMenu({
    super.key,
    required this.child,
    required this.onHold,
    this.delay = const Duration(milliseconds: 260),
  });

  final Widget child;
  final VoidCallback onHold;
  final Duration delay;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    gestures: <Type, GestureRecognizerFactory>{
      LongPressGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            () => LongPressGestureRecognizer(duration: delay, debugOwner: this),
            (recognizer) => recognizer.onLongPress = onHold,
          ),
    },
    behavior: HitTestBehavior.translucent,
    child: child,
  );
}
