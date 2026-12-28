import 'package:flutter/material.dart';

import 'motion.dart';
import 'theme.dart';

/// The whole original divider is the activation target. Only its centered
/// pill animates on physical press, including cancellation.
class SystemFoldersToggle extends StatefulWidget {
  const SystemFoldersToggle({
    super.key,
    required this.expanded,
    required this.phone,
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final bool expanded;
  final bool phone;
  final String label;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<SystemFoldersToggle> createState() => _SystemFoldersToggleState();
}

class _SystemFoldersToggleState extends State<SystemFoldersToggle> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      expanded: widget.expanded,
      label: widget.label,
      child: Tooltip(
        message: widget.tooltip,
        excludeFromSemantics: true,
        child: InkWell(
          key: const ValueKey('system-folders-toggle'),
          onTap: widget.onTap,
          onHighlightChanged: (pressed) {
            if (_pressed != pressed) setState(() => _pressed = pressed);
          },
          child: SizedBox(
            height: widget.phone ? 30 : 24,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Divider(
                  height: 1,
                  indent: 18,
                  endIndent: 18,
                  color: cs.outlineVariant.withValues(alpha: .6),
                ),
                AnimatedScale(
                  key: const ValueKey('system-folders-handle-scale'),
                  scale: _pressed ? .86 : 1,
                  duration: AppMotion.duration(context, AppMotion.fast),
                  curve: AppMotion.enterCurve,
                  child: Container(
                    key: const ValueKey('system-folders-handle'),
                    width: 30,
                    height: 4,
                    decoration: BoxDecoration(
                      color: cs.onSurfaceVariant.withValues(alpha: .8),
                      borderRadius: AppRadii.brPill,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep outgoing rows painted during collapse, but make them inaccessible as
/// soon as close is requested. Retargeting the tween starts at the current
/// rendered progress, so a quick reversal never jumps or remounts the rows.
class SystemFoldersReveal extends StatelessWidget {
  const SystemFoldersReveal({
    super.key,
    required this.expanded,
    required this.child,
  });

  final bool expanded;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final target = expanded ? 1.0 : 0.0;
    Widget reveal(double progress, Widget rows) {
      if (progress == 0 && !expanded) return const SizedBox.shrink();
      // A partially clipped row must not appear to accessibility/focus or
      // accept input, including during the outgoing animation.
      final interactive = expanded && progress == 1;
      return ClipRect(
        key: const ValueKey('system-folders-reveal'),
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: progress,
          child: Opacity(
            opacity: progress,
            child: ExcludeFocus(
              excluding: !interactive,
              child: ExcludeSemantics(
                excluding: !interactive,
                child: IgnorePointer(ignoring: !interactive, child: rows),
              ),
            ),
          ),
        ),
      );
    }

    final duration = AppMotion.duration(context, AppMotion.slow);
    if (duration == Duration.zero) return reveal(target, child);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: target, end: target),
      duration: duration,
      curve: AppMotion.standardCurve,
      child: child,
      builder: (context, progress, rows) => reveal(progress, rows!),
    );
  }
}
