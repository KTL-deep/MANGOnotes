import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'theme.dart';

/// Material 3 Expressive + iOS-inspired spring motion tokens, stacked modal
/// sheet transitions, and reduced-motion helpers following
/// `.agents/skills/mango-motion/SKILL.md` and `flutter-animations`.
class AppMotion {
  static const Duration fast = Duration(milliseconds: 140);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration slow = Duration(milliseconds: 280);
  static const Duration sheet = Duration(milliseconds: 340);

  static const Curve enterCurve = Curves.easeOutCubic;
  static const Curve exitCurve = Curves.easeInCubic;
  static const Curve standardCurve = Curves.easeInOutCubic;

  /// Silky spring-like ease curve matching iOS navigation & sheet deceleration.
  static const Curve iosCurve = Cubic(0.22, 1.0, 0.36, 1.0);
  static const Curve iosExitCurve = Cubic(0.4, 0.0, 0.2, 1.0);

  static final SpringDescription fastSpatial =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 800.0,
        ratio: 0.78,
      );

  static final SpringDescription defaultSpatial =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 380.0,
        ratio: 0.86,
      );

  static final SpringDescription slowSpatial =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 240.0,
        ratio: 0.90,
      );

  /// Critically-damped spring for 1:1 interactive horizontal pane push/pop
  /// (ratio 1.0 prevents overshoot into an adjacent third pane on fast flicks).
  static final SpringDescription iosNavSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 420.0,
        ratio: 1.0,
      );

  /// Tactile spring for stacked modal sheets and formatting panel snap.
  static final SpringDescription iosSheetSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 320.0,
        ratio: 0.92,
      );

  /// Crisp micro-bounce spring for checklist circles, Done pill, and format toggles.
  static final SpringDescription iosPopSpring =
      SpringDescription.withDampingRatio(
        mass: 0.85,
        stiffness: 620.0,
        ratio: 0.72,
      );

  /// True on Android or compact phone viewports where mobile motion applies.
  static bool useMobileMotion(BuildContext context) =>
      Platform.isAndroid || MediaQuery.sizeOf(context).width < 600.0;

  /// Bouncing rubber-band scroll physics on Android / phone, default on desktop.
  static ScrollPhysics? scrollPhysics(
    BuildContext context, {
    bool alwaysScrollable = true,
  }) {
    if (!useMobileMotion(context) || MediaQuery.disableAnimationsOf(context)) {
      return null;
    }
    return BouncingScrollPhysics(
      parent: alwaysScrollable
          ? const AlwaysScrollableScrollPhysics()
          : null,
    );
  }

  /// Respects platform Reduce Motion accessibility settings.
  static Duration duration(BuildContext context, Duration base) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : base;

  /// Light tactile haptic pulse on Android (no-op on desktop).
  static void hapticSelection() {
    if (Platform.isAndroid) {
      HapticFeedback.selectionClick();
    }
  }

  /// Medium tactile haptic pulse on Android (no-op on desktop).
  static void hapticImpact() {
    if (Platform.isAndroid) {
      HapticFeedback.mediumImpact();
    }
  }

  /// Smooth scale + fade modal dialog transition matching modern native apps.
  static Future<T?> showDialogAnimated<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool barrierDismissible = true,
  }) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withValues(alpha: 0.36),
      transitionDuration: reduced ? Duration.zero : normal,
      pageBuilder: (ctx, _, _) => builder(ctx),
      transitionBuilder: (ctx, animation, _, child) {
        if (reduced) return child;
        final curved = CurvedAnimation(
          parent: animation,
          curve: enterCurve,
          reverseCurve: exitCurve,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.95, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  /// iOS-style stacked modal sheet that smoothly scales and rounds the
  /// underlying workspace behind the sheet, supports interactive drag-to-dismiss
  /// with spring snap-back, and respects Reduced Motion.
  static Future<T?> showStackedSheet<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool isDismissible = true,
    bool enableDrag = true,
    double maxHeightFactor = 0.92,
    Color? backgroundColor,
  }) {
    final scope = IosSheetScaleScope.maybeOf(context);
    final reduced = MediaQuery.disableAnimationsOf(context);
    hapticSelection();
    return Navigator.of(context).push<T>(
      _IosStackedSheetRoute<T>(
        builder: builder,
        scope: scope,
        reduced: reduced,
        isDismissible: isDismissible,
        enableDrag: enableDrag,
        maxHeightFactor: maxHeightFactor,
        backgroundColor: backgroundColor,
      ),
    );
  }
}

/// Controller notified by [_IosStackedSheetRoute] so the background workspace
/// can smoothly scale down (`1.0 -> 0.935`) and round its top corners while one
/// or more stacked sheets are open or being dragged.
class IosSheetScaleController extends ValueNotifier<double> {
  final Map<Object, double> _routes = {};

  IosSheetScaleController() : super(0.0);

  void setRouteProgress(Object routeToken, double next) {
    final clamped = next.clamp(0.0, 1.0);
    if (clamped <= 0.0005) {
      _routes.remove(routeToken);
    } else {
      _routes[routeToken] = clamped;
    }
    _recompute();
  }

  void clearRoute(Object routeToken) {
    if (_routes.remove(routeToken) != null) {
      _recompute();
    }
  }

  void _recompute() {
    final peak = _routes.values.fold<double>(0.0, math.max);
    if ((peak - value).abs() > 0.0005 || peak == 0.0 || peak == 1.0) {
      value = peak;
    }
  }
}

class _IosSheetScaleInherited extends InheritedWidget {
  final IosSheetScaleController controller;

  const _IosSheetScaleInherited({
    required this.controller,
    required super.child,
  });

  @override
  bool updateShouldNotify(_IosSheetScaleInherited oldWidget) =>
      oldWidget.controller != controller;
}

/// Wraps the root mobile workspace to apply iOS stacked-sheet background
/// depth scaling (`1.0 -> 0.935`) with zero rebuilds of [child].
class IosSheetScaleScope extends StatefulWidget {
  final Widget child;
  final bool enabled;

  const IosSheetScaleScope({
    super.key,
    required this.child,
    this.enabled = true,
  });

  static IosSheetScaleController? maybeOf(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<_IosSheetScaleInherited>()
          ?.controller;

  @override
  State<IosSheetScaleScope> createState() => _IosSheetScaleScopeState();
}

class _IosSheetScaleScopeState extends State<IosSheetScaleScope> {
  final IosSheetScaleController _controller = IosSheetScaleController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _IosSheetScaleInherited(
      controller: _controller,
      child: AnimatedBuilder(
        animation: _controller,
        child: widget.child,
        builder: (context, child) {
          final rawT = widget.enabled ? _controller.value : 0.0;
          final active =
              rawT > 0.001 && !MediaQuery.disableAnimationsOf(context);
          final t = active ? rawT : 0.0;
          final topPadding = active ? MediaQuery.paddingOf(context).top : 0.0;
          final scale = active ? lerpDouble(1.0, 0.935, t)! : 1.0;
          final translateY =
              active ? lerpDouble(0.0, topPadding > 0 ? 10.0 : 14.0, t)! : 0.0;
          final radius = active ? lerpDouble(0.0, 18.0, t)! : 0.0;
          // Constant wrapper tree so [child] (Home) is NEVER unmounted or
          // remounted when a stacked sheet opens/closes (preserving State &
          // `mounted` across awaited `showStackedSheet` calls).
          return ColoredBox(
            color: active ? Colors.black : Colors.transparent,
            child: Transform.translate(
              offset: Offset(0, translateY),
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.topCenter,
                child: ClipRRect(
                  borderRadius: active
                      ? BorderRadius.vertical(top: Radius.circular(radius))
                      : BorderRadius.zero,
                  clipBehavior: active ? Clip.antiAlias : Clip.none,
                  child: Stack(
                    fit: StackFit.passthrough,
                    children: [
                      child!,
                      Positioned.fill(
                        child: IgnorePointer(
                          child: ColoredBox(
                            color: active
                                ? Colors.black.withValues(alpha: 0.14 * t)
                                : Colors.transparent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _IosStackedSheetRoute<T> extends PopupRoute<T> {
  final WidgetBuilder builder;
  final IosSheetScaleController? scope;
  final bool reduced;
  final bool isDismissible;
  final bool enableDrag;
  final double maxHeightFactor;
  final Color? backgroundColor;

  double _dragFraction = 0.0;

  _IosStackedSheetRoute({
    required this.builder,
    required this.scope,
    required this.reduced,
    required this.isDismissible,
    required this.enableDrag,
    required this.maxHeightFactor,
    required this.backgroundColor,
  });

  @override
  Color? get barrierColor => Colors.black.withValues(alpha: 0.34);

  @override
  bool get barrierDismissible => isDismissible;

  @override
  String? get barrierLabel => 'Dismiss';

  @override
  Duration get transitionDuration =>
      reduced ? Duration.zero : AppMotion.sheet;

  @override
  Duration get reverseTransitionDuration =>
      reduced ? Duration.zero : AppMotion.slow;

  void _syncScope() {
    final anim = animation;
    if (scope == null || anim == null) return;
    final curved =
        reduced ? anim.value : AppMotion.iosCurve.transform(anim.value);
    scope!.setRouteProgress(
      this,
      curved * (1.0 - _dragFraction).clamp(0.0, 1.0),
    );
  }

  @override
  Animation<double> createAnimation() {
    final anim = super.createAnimation();
    anim.addListener(_syncScope);
    return anim;
  }

  @override
  void dispose() {
    animation?.removeListener(_syncScope);
    scope?.clearRoute(this);
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _IosStackedSheetShell(
      enableDrag: enableDrag,
      maxHeightFactor: maxHeightFactor,
      backgroundColor: backgroundColor,
      onDragFractionChanged: (f) {
        _dragFraction = f;
        _syncScope();
      },
      onRequestDismiss: () => Navigator.of(context).maybePop(),
      child: builder(context),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (reduced) return child;
    final curved = CurvedAnimation(
      parent: animation,
      curve: AppMotion.iosCurve,
      reverseCurve: AppMotion.iosExitCurve,
    );
    return SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(0, 1),
        end: Offset.zero,
      ).animate(curved),
      child: child,
    );
  }
}

class _IosStackedSheetShell extends StatefulWidget {
  final Widget child;
  final bool enableDrag;
  final double maxHeightFactor;
  final Color? backgroundColor;
  final ValueChanged<double> onDragFractionChanged;
  final VoidCallback onRequestDismiss;

  const _IosStackedSheetShell({
    required this.child,
    required this.enableDrag,
    required this.maxHeightFactor,
    required this.backgroundColor,
    required this.onDragFractionChanged,
    required this.onRequestDismiss,
  });

  @override
  State<_IosStackedSheetShell> createState() => _IosStackedSheetShellState();
}

class _IosStackedSheetShellState extends State<_IosStackedSheetShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _dragCtrl;
  double _dragOffset = 0.0;
  bool _dismissing = false;

  @override
  void initState() {
    super.initState();
    _dragCtrl = AnimationController.unbounded(vsync: this)
      ..addListener(() {
        if (!mounted) return;
        setState(() => _dragOffset = _dragCtrl.value);
        _notifyFraction();
      });
  }

  @override
  void dispose() {
    _dragCtrl.dispose();
    super.dispose();
  }

  double get _sheetMaxHeight =>
      (MediaQuery.sizeOf(context).height * widget.maxHeightFactor)
          .clamp(240.0, 1200.0);

  void _notifyFraction() {
    final h = _sheetMaxHeight;
    final frac = (_dragOffset / h).clamp(0.0, 1.0);
    widget.onDragFractionChanged(frac);
  }

  void _onDragStart(DragStartDetails details) {
    if (!widget.enableDrag || _dismissing) return;
    _dragCtrl.stop();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enableDrag || _dismissing) return;
    final dy = details.delta.dy;
    setState(() {
      if (_dragOffset + dy < 0) {
        // Gentle upward rubber-band resistance
        _dragOffset = (_dragOffset + dy * 0.16).clamp(-26.0, 0.0);
      } else {
        _dragOffset += dy;
      }
    });
    _notifyFraction();
  }

  void _onDragEnd(DragEndDetails details) {
    if (!widget.enableDrag || _dismissing) return;
    final vy = details.primaryVelocity ?? 0.0;
    final h = _sheetMaxHeight;
    if (vy > 680 || _dragOffset > h * 0.26) {
      _dismissing = true;
      AppMotion.hapticSelection();
      widget.onRequestDismiss();
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() => _dragOffset = 0.0);
      _notifyFraction();
      return;
    }
    _dragCtrl.value = _dragOffset;
    _dragCtrl.animateWith(
      SpringSimulation(
        AppMotion.iosSheetSpring,
        _dragOffset,
        0.0,
        vy.clamp(-1200.0, 1200.0),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final maxH = _sheetMaxHeight;
    final bg = widget.backgroundColor ??
        (isDark ? cs.surfaceContainerHigh : cs.surfaceContainerLow);

    return Align(
      alignment: Alignment.bottomCenter,
      child: AnimatedPadding(
        duration: AppMotion.duration(context, const Duration(milliseconds: 180)),
        curve: AppMotion.enterCurve,
        padding: EdgeInsets.only(bottom: viewInsets.bottom),
        child: Transform.translate(
          offset: Offset(0, _dragOffset),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: Material(
              color: bg,
              surfaceTintColor: Colors.transparent,
              elevation: isDark ? 16 : 12,
              shadowColor: Colors.black.withValues(alpha: isDark ? 0.55 : 0.22),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(28),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.enableDrag)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragStart: _onDragStart,
                        onVerticalDragUpdate: _onDragUpdate,
                        onVerticalDragEnd: _onDragEnd,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10, bottom: 6),
                          child: Center(
                            child: Container(
                              width: 38,
                              height: 4.5,
                              decoration: BoxDecoration(
                                color: cs.outlineVariant.withValues(alpha: 0.85),
                                borderRadius: AppRadii.brPill,
                              ),
                            ),
                          ),
                        ),
                      ),
                    Flexible(child: widget.child),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Subtle tactile press-scale micro-interaction (1.0 -> 0.96).
class AnimatedPressScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;
  final bool haptic;

  const AnimatedPressScale({
    super.key,
    required this.child,
    this.onTap,
    this.pressedScale = 0.96,
    this.haptic = false,
  });

  @override
  State<AnimatedPressScale> createState() => _AnimatedPressScaleState();
}

class _AnimatedPressScaleState extends State<AnimatedPressScale> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    Widget body = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => setState(() => _pressed = true),
      onPointerUp: (_) {
        if (_pressed) setState(() => _pressed = false);
        if (widget.haptic && widget.onTap == null) {
          AppMotion.hapticSelection();
        }
      },
      onPointerCancel: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: AppMotion.duration(context, const Duration(milliseconds: 110)),
        curve: AppMotion.enterCurve,
        child: widget.child,
      ),
    );
    return GestureDetector(
      behavior: widget.onTap != null
          ? HitTestBehavior.opaque
          : HitTestBehavior.translucent,
      onTap: widget.onTap == null
          ? null
          : () {
              if (widget.haptic) AppMotion.hapticSelection();
              widget.onTap!();
            },
      child: body,
    );
  }
}

/// Tactile circular checklist button with iOS-like spring pop on toggle.
class AnimatedCheckCircle extends StatefulWidget {
  final bool checked;
  final ValueChanged<bool> onChanged;
  final double size;

  const AnimatedCheckCircle({
    super.key,
    required this.checked,
    required this.onChanged,
    this.size = 21.0,
  });

  @override
  State<AnimatedCheckCircle> createState() => _AnimatedCheckCircleState();
}

class _AnimatedCheckCircleState extends State<AnimatedCheckCircle>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scaleCtrl;

  @override
  void initState() {
    super.initState();
    _scaleCtrl = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void didUpdateWidget(covariant AnimatedCheckCircle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.checked != widget.checked) {
      _pulse();
    }
  }

  void _pulse() {
    if (!mounted || MediaQuery.disableAnimationsOf(context)) {
      _scaleCtrl.value = 1.0;
      return;
    }
    final startScale = widget.checked ? 0.78 : 0.88;
    _scaleCtrl.value = startScale;
    _scaleCtrl.animateWith(
      SpringSimulation(
        AppMotion.iosPopSpring,
        startScale,
        1.0,
        widget.checked ? 3.2 : 1.2,
      ),
    );
  }

  @override
  void dispose() {
    _scaleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dur = AppMotion.duration(context, AppMotion.fast);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        AppMotion.hapticSelection();
        widget.onChanged(!widget.checked);
      },
      child: SizedBox(
        width: 28,
        height: 24,
        child: Center(
          child: AnimatedBuilder(
            animation: _scaleCtrl,
            builder: (context, child) => Transform.scale(
              scale: _scaleCtrl.value.clamp(0.7, 1.25),
              child: child,
            ),
            child: AnimatedContainer(
              duration: dur,
              curve: AppMotion.enterCurve,
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.checked ? cs.primary : Colors.transparent,
                border: Border.all(
                  color: widget.checked
                      ? cs.primary
                      : cs.onSurfaceVariant.withValues(alpha: 0.48),
                  width: 1.7,
                ),
              ),
              child: AnimatedScale(
                scale: widget.checked ? 1.0 : 0.0,
                duration: dur,
                curve: AppMotion.enterCurve,
                child: AnimatedOpacity(
                  opacity: widget.checked ? 1.0 : 0.0,
                  duration: dur,
                  child: Icon(
                    Icons.check_rounded,
                    size: widget.size * 0.68,
                    color: cs.onPrimary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
