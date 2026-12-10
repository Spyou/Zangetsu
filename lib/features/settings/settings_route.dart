import 'dart:ui' show lerpDouble;

import 'package:cue/cue.dart';
import 'package:flutter/cupertino.dart' show CupertinoRouteTransitionMixin;
import 'package:flutter/material.dart';

import 'settings_scaffold.dart' show useMobileSettings;

/// Fallback duration metadata for Settings Origin-Anchored Container Expand.
const Duration kSettingsTransitionDuration = Duration(milliseconds: 250);

/// Fallback duration metadata for Settings Origin-Anchored Container Collapse.
const Duration kSettingsReverseTransitionDuration = Duration(milliseconds: 210);

/// Initial corner radius of the expanding card matching Settings rows.
const double kSettingsContainerCornerRadius = 20.0;

/// Mobile settings use a short, nearly critically damped opening spring.
CueMotion settingsExpandMotion() => useMobileSettings
    ? const CueMotion.spatial(stiffness: 540.0, dampingRatio: 0.95)
    : const CueMotion.spatial(stiffness: 300.0, dampingRatio: 0.80);

CueMotion settingsCollapseMotion() => CueMotion.spatial(
  stiffness: useMobileSettings ? 620.0 : 390.0,
  dampingRatio: 1.0,
  snapToEnd: true,
);

const Curve _forwardBackdropFadeCurve = Interval(
  0.0,
  0.18,
  curve: Curves.easeOut,
);
const Curve _forwardContentFadeCurve = Interval(
  0.14,
  0.65,
  curve: Curves.easeOut,
);
const Curve _reverseContentFadeCurve = Interval(
  0.0,
  0.52,
  curve: Curves.easeIn,
);
const Curve _reverseShellFadeCurve = Interval(
  0.28,
  0.72,
  curve: Curves.easeOut,
);

/// Captures [context]'s global (or [ancestor]-relative) screen [Rect], or
/// returns `null` when its render box is unavailable or unsized.
Rect? settingsOriginRect(BuildContext context, {RenderObject? ancestor}) {
  final renderObject = context.findRenderObject();
  if (renderObject is! RenderBox || !renderObject.hasSize) return null;
  if (ancestor != null && !ancestor.attached) return null;
  final offset = renderObject.localToGlobal(Offset.zero, ancestor: ancestor);
  return offset & renderObject.size;
}

/// Captures [context]'s [Rect] relative to its enclosing [Navigator]'s
/// [Overlay] render box so [SettingsContainerExpandRoute] expands from exact
/// overlay coordinates without status-bar or AppBar offset drift.
Rect? settingsNavigatorOriginRect(BuildContext context) {
  final navigator = Navigator.maybeOf(context);
  final ancestor =
      navigator?.overlay?.context.findRenderObject() ??
      navigator?.context.findRenderObject();
  return settingsOriginRect(context, ancestor: ancestor);
}

/// Pushes [route] unless the enclosing [ModalRoute] for [context] is already
/// inactive (e.g., a rapid double-tap while a Settings route is opening).
Future<T?> pushSettingsRoute<T>(
  BuildContext context,
  Route<T> route, {
  NavigatorState? navigator,
}) {
  final sourceModal = ModalRoute.of(context);
  if (sourceModal != null && !sourceModal.isCurrent) {
    return Future<T?>.value();
  }
  return (navigator ?? Navigator.of(context)).push<T>(route);
}

double _settledRawProgress(Animation<double> animation) {
  if (animation.status == AnimationStatus.completed) return 1.0;
  if (animation.status == AnimationStatus.dismissed) return 0.0;
  return animation.value.clamp(-0.08, 1.08);
}

double _settledClampedProgress(Animation<double> animation) =>
    _settledRawProgress(animation).clamp(0.0, 1.0);

Rect? _clampOriginRect(Rect? originRect, Size size) {
  if (originRect == null || size.isEmpty) return null;
  final fullRect = Offset.zero & size;
  final clipped = originRect.intersect(fullRect);
  if (clipped.width <= 1.0 || clipped.height <= 1.0) return null;
  return clipped;
}

Alignment _originAlignmentFor(Rect? localOrigin, Size size) {
  if (localOrigin == null || size.width <= 0 || size.height <= 0) {
    return Alignment.center;
  }
  final c = localOrigin.center;
  return Alignment(
    ((c.dx / size.width) * 2.0 - 1.0).clamp(-1.0, 1.0),
    ((c.dy / size.height) * 2.0 - 1.0).clamp(-1.0, 1.0),
  );
}

class _BoundedBarrierCurve extends Curve {
  const _BoundedBarrierCurve(this.curve);

  final Curve curve;

  @override
  double transform(double t) => curve.transform(t.clamp(0.0, 1.0));

  @override
  Curve get flipped => _BoundedBarrierCurve(curve.flipped);
}

/// Zero-relayout Origin-Anchored Container Expand / Collapse route powered by
/// `cue`'s interruptible spring physics. Falls back to
/// [Alignment.center] when [originRect] is `null`.
class SettingsContainerExpandRoute<T> extends PageRouteBuilder<T> {
  /// Creates a `cue` spring-driven container expand route anchored to [originRect].
  SettingsContainerExpandRoute({
    required WidgetBuilder builder,
    this.originRect,
    this.fromIcon = false,
    super.settings,
    super.maintainState,
    super.fullscreenDialog,
  }) : super(
         transitionDuration: fromIcon
             ? const Duration(milliseconds: 180)
             : useMobileSettings
             ? kSettingsTransitionDuration
             : const Duration(milliseconds: 380),
         reverseTransitionDuration: fromIcon
             ? const Duration(milliseconds: 140)
             : useMobileSettings
             ? kSettingsReverseTransitionDuration
             : const Duration(milliseconds: 320),
         allowSnapshotting: !useMobileSettings,
         pageBuilder: (context, _, _) => builder(context),
       );

  /// Screen-space [Rect] of the tapped row that spawned this route.
  final Rect? originRect;

  /// Small controls use a gentle scale and fade around their center.
  final bool fromIcon;

  static final _iconScale = Tween<double>(begin: 0.96, end: 1.0);

  bool get _reduceMotion {
    final context = navigator?.context;
    return context != null && MediaQuery.disableAnimationsOf(context);
  }

  @override
  Duration get transitionDuration =>
      _reduceMotion ? Duration.zero : super.transitionDuration;

  @override
  Duration get reverseTransitionDuration =>
      _reduceMotion ? Duration.zero : super.reverseTransitionDuration;

  @override
  AnimationController createAnimationController() => _reduceMotion || fromIcon
      ? super.createAnimationController()
      : _SettingsSpringController(vsync: navigator!);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final content = MediaQuery.disableAnimationsOf(context)
        ? child
        : fromIcon
        ? LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              final origin = _clampOriginRect(originRect, size);
              return FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  alignment: _originAlignmentFor(origin, size),
                  scale: animation.drive(_iconScale),
                  child: child,
                ),
              );
            },
          )
        : SettingsContainerForegroundTransition(
            animation: animation,
            originRect: originRect,
            child: child,
          );
    if (Theme.of(context).platform != TargetPlatform.iOS) return content;

    // Keep Cupertino’s edge gesture and let the Settings transition draw it.
    return CupertinoRouteTransitionMixin.buildPageTransitions<T>(
      this,
      context,
      kAlwaysCompleteAnimation,
      kAlwaysDismissedAnimation,
      content,
    );
  }

  Widget? _buildDelegatedTransition(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    bool allowSnapshotting,
    Widget? child,
  ) {
    if (child == null) return null;
    if (fromIcon || MediaQuery.disableAnimationsOf(context)) return child;
    return SettingsContainerBackgroundTransition(
      progress: secondaryAnimation,
      originRect: originRect,
      child: child,
    );
  }

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      _buildDelegatedTransition;

  @override
  Curve get barrierCurve => const _BoundedBarrierCurve(Curves.easeIn);
}

class _SettingsSpringController extends CueController {
  _SettingsSpringController({required super.vsync})
    : super(
        motion: settingsExpandMotion(),
        reverseMotion: settingsCollapseMotion(),
      );

  @override
  set value(double newValue) {
    // Cupertino assigns the drag position directly. Apply the spring on release.
    setProgress(newValue.clamp(0.0, 1.0), forceLinear: true);
  }
}

/// Declarative [Page] producing a [SettingsContainerExpandRoute] for nested
/// navigator stacks (such as TV Settings sub-pages).
class SettingsContainerExpandPage<T> extends Page<T> {
  /// Creates an origin-anchored container expand page wrapping [child].
  const SettingsContainerExpandPage({
    required this.child,
    this.originRect,
    super.key,
    super.name,
    super.arguments,
    super.restorationId,
    this.maintainState = true,
    this.fullscreenDialog = false,
  });

  /// Content widget built inside the route.
  final Widget child;

  /// Screen-space [Rect] of the tapped row that spawned this page.
  final Rect? originRect;

  /// Whether the route state is kept alive while covered by another route.
  final bool maintainState;

  /// Whether the page acts as a fullscreen dialog route.
  final bool fullscreenDialog;

  @override
  Route<T> createRoute(BuildContext context) => SettingsContainerExpandRoute<T>(
    originRect: originRect,
    settings: this,
    maintainState: maintainState,
    fullscreenDialog: fullscreenDialog,
    builder: (_) => child,
  );
}

class _MappedProgressAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _MappedProgressAnimation({required this.parent, required this.evaluate});

  @override
  final Animation<double> parent;
  final double Function(double raw) evaluate;

  @override
  double get value => evaluate(_settledClampedProgress(parent));
}

/// Paint-only container clipper interpolating from [origin] (`cornerRadius`) to
/// full screen bounds without invalidating layout constraints.
class _OriginContainerClipper extends CustomClipper<RRect> {
  _OriginContainerClipper({
    required this.progress,
    required this.origin,
    required this.cornerRadius,
  }) : super(reclip: progress);

  final Animation<double> progress;
  final Rect origin;
  final double cornerRadius;

  @override
  RRect getClip(Size size) {
    final fullRect = Offset.zero & size;
    final t = _settledRawProgress(progress);
    final rawRect = Rect.lerp(origin, fullRect, t)!;
    final rect = rawRect.width >= 0.0 && rawRect.height >= 0.0
        ? rawRect
        : Rect.fromLTWH(
            rawRect.left,
            rawRect.top,
            rawRect.width < 0.0 ? 0.0 : rawRect.width,
            rawRect.height < 0.0 ? 0.0 : rawRect.height,
          );
    final radius = lerpDouble(
      cornerRadius,
      0.0,
      t.clamp(0.0, 1.0),
    )!.clamp(0.0, cornerRadius);
    return radius > 0.0
        ? RRect.fromRectAndRadius(rect, Radius.circular(radius))
        : RRect.fromRectXY(rect, 0.0, 0.0);
  }

  @override
  bool shouldReclip(_OriginContainerClipper oldClipper) =>
      oldClipper.progress != progress ||
      oldClipper.origin != origin ||
      oldClipper.cornerRadius != cornerRadius;
}

class _AnimatedSolidColorBox extends AnimatedWidget {
  const _AnimatedSolidColorBox({
    required Animation<double> opacity,
    required this.color,
    this.child,
  }) : super(listenable: opacity);

  final Color color;
  final Widget? child;

  Animation<double> get _opacity => listenable as Animation<double>;

  @override
  Widget build(BuildContext context) {
    final alpha = _opacity.value.clamp(0.0, 1.0);
    if (alpha <= 0.0 && child == null) {
      return const SizedBox.shrink();
    }
    return ColoredBox(
      color: alpha >= 1.0 ? color : color.withValues(alpha: color.a * alpha),
      child: child,
    );
  }
}

class _ContainerTransform extends AnimatedWidget {
  const _ContainerTransform({
    required Animation<double> progress,
    required this.alignment,
    required this.origin,
    required this.size,
    required this.child,
  }) : super(listenable: progress);

  final Alignment alignment;
  final Rect? origin;
  final Size size;
  final Widget child;

  Animation<double> get _progress => listenable as Animation<double>;

  @override
  Widget build(BuildContext context) {
    if (_progress.status == AnimationStatus.completed) {
      return Transform(
        alignment: alignment,
        transform: Matrix4.identity(),
        child: child,
      );
    }

    final t = _settledRawProgress(_progress);
    final scale = lerpDouble(0.92, 1.0, t)!;
    final matrix = Matrix4.diagonal3Values(scale, scale, 1.0);
    final localOrigin = origin;
    if (localOrigin != null) {
      final fullRect = Offset.zero & size;
      final rect = Rect.lerp(localOrigin, fullRect, t)!;
      matrix.setEntry(0, 3, rect.center.dx - (size.width * 0.5));
      matrix.setEntry(1, 3, rect.top);
    }

    return Transform(alignment: alignment, transform: matrix, child: child);
  }
}

/// Animates the live mobile page from a subtle scale and offset.
class SettingsContainerForegroundTransition extends StatelessWidget {
  const SettingsContainerForegroundTransition({
    super.key,
    required this.animation,
    required this.originRect,
    required this.child,
  });

  final Animation<double> animation;
  final Rect? originRect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!useMobileSettings) {
      return _LegacySettingsForegroundTransition(
        animation: animation,
        originRect: originRect,
        child: child,
      );
    }
    final progress = _MappedProgressAnimation(
      parent: animation,
      evaluate: (value) => value,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final origin = _clampOriginRect(originRect, size);
        final alignment = _originAlignmentFor(origin, size);
        final start = size.isEmpty
            ? Offset.zero
            : Offset(
                12 * alignment.x / size.width,
                12 * (origin == null ? 1 : alignment.y) / size.height,
              );
        return FadeTransition(
          opacity: progress,
          child: SlideTransition(
            position: progress.drive(Tween(begin: start, end: Offset.zero)),
            child: ScaleTransition(
              alignment: alignment,
              scale: progress.drive(Tween(begin: 0.95, end: 1.0)),
              child: RepaintBoundary(
                child: HeroMode(enabled: false, child: child),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// GPU-composited expanding/collapsing foreground transition container.
/// Keeps [child] at full static layout size inside [RepaintBoundary] and
/// drives clip, transform, and opacity layers strictly in paint/compositing.
class _LegacySettingsForegroundTransition extends StatefulWidget {
  /// Creates an expanding/collapsing foreground transition container.
  const _LegacySettingsForegroundTransition({
    required this.animation,
    required this.originRect,
    required this.child,
  });

  /// Primary animation (`0.0` at origin row, `1.0` full screen).
  final Animation<double> animation;

  /// Origin row [Rect] in this container's coordinate space, or `null`.
  final Rect? originRect;

  /// Sub-page widget laid out once at full size and cached via [RepaintBoundary].
  final Widget child;

  @override
  State<_LegacySettingsForegroundTransition> createState() =>
      _LegacySettingsForegroundTransitionState();
}

class _LegacySettingsForegroundTransitionState
    extends State<_LegacySettingsForegroundTransition> {
  late AnimationStatus _effectiveStatus;
  late Animation<double> _contentOpacity;
  late Animation<double> _backdropOpacity;
  bool _hasOrigin = false;
  double _reverseStartRaw = 1.0;
  double _reverseStartContentOpacity = 1.0;
  double _reverseStartBackdropOpacity = 1.0;

  @override
  void initState() {
    super.initState();
    _hasOrigin = widget.originRect != null;
    _effectiveStatus = widget.animation.status;
    widget.animation.addStatusListener(_onStatusChanged);
    _initMappedAnimations();
  }

  void _initMappedAnimations() {
    _contentOpacity = _MappedProgressAnimation(
      parent: widget.animation,
      evaluate: _evaluateContentOpacity,
    );
    _backdropOpacity = _MappedProgressAnimation(
      parent: widget.animation,
      evaluate: _evaluateBackdropOpacity,
    );
  }

  double _reverseProgress(double raw) {
    final denom = _reverseStartRaw > 0.05 ? _reverseStartRaw : 1.0;
    return (1.0 - (raw.clamp(0.0, denom) / denom)).clamp(0.0, 1.0);
  }

  double _evaluateContentOpacity(double raw) {
    if (_effectiveStatus == AnimationStatus.reverse) {
      final normRev = _reverseProgress(raw);
      final content =
          _reverseStartContentOpacity *
          (1.0 - _reverseContentFadeCurve.transform(normRev));
      final shell = _hasOrigin
          ? (1.0 - _reverseShellFadeCurve.transform(normRev))
          : 1.0;
      return (content * shell).clamp(0.0, 1.0);
    }
    return _forwardContentFadeCurve
        .transform(raw.clamp(0.0, 1.0))
        .clamp(0.0, 1.0);
  }

  double _evaluateBackdropOpacity(double raw) {
    if (_effectiveStatus == AnimationStatus.reverse) {
      if (!_hasOrigin) return _evaluateContentOpacity(raw);
      final normRev = _reverseProgress(raw);
      return (_reverseStartBackdropOpacity *
              (1.0 - _reverseShellFadeCurve.transform(normRev)))
          .clamp(0.0, 1.0);
    }
    if (!_hasOrigin) return _evaluateContentOpacity(raw);
    return _forwardBackdropFadeCurve
        .transform(raw.clamp(0.0, 1.0))
        .clamp(0.0, 1.0);
  }

  @override
  void didUpdateWidget(_LegacySettingsForegroundTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    _hasOrigin = widget.originRect != null;
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_onStatusChanged);
      widget.animation.addStatusListener(_onStatusChanged);
      _effectiveStatus = widget.animation.status;
      _reverseStartRaw = 1.0;
      _reverseStartContentOpacity = 1.0;
      _reverseStartBackdropOpacity = 1.0;
      _initMappedAnimations();
    }
  }

  void _onStatusChanged(AnimationStatus status) {
    final prevStatus = _effectiveStatus;
    if (status == AnimationStatus.reverse &&
        prevStatus != AnimationStatus.reverse) {
      final raw = widget.animation.value.clamp(0.0, 1.0);
      _reverseStartRaw = raw > 0.05 ? raw : 1.0;
      _reverseStartContentOpacity = prevStatus == AnimationStatus.completed
          ? 1.0
          : _forwardContentFadeCurve.transform(raw).clamp(0.0, 1.0);
      _reverseStartBackdropOpacity = prevStatus == AnimationStatus.completed
          ? 1.0
          : (_hasOrigin
                ? _forwardBackdropFadeCurve.transform(raw).clamp(0.0, 1.0)
                : _reverseStartContentOpacity);
    } else if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _reverseStartRaw = 1.0;
      _reverseStartContentOpacity = 1.0;
      _reverseStartBackdropOpacity = 1.0;
    }

    final prevSettled =
        prevStatus == AnimationStatus.completed ||
        prevStatus == AnimationStatus.dismissed;
    final prevReverse = prevStatus == AnimationStatus.reverse;
    _effectiveStatus = status;
    final nextSettled =
        status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed;
    final nextReverse = status == AnimationStatus.reverse;

    if ((prevSettled != nextSettled || prevReverse != nextReverse) && mounted) {
      // Trigger a single boundary rebuild on transition/settle changes so
      // Clip.none drops the GPU clip layer at rest without per-frame builds.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatusChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cachedChild = RepaintBoundary(
      child: HeroMode(enabled: false, child: widget.child),
    );
    final scaffoldBg = Theme.of(context).scaffoldBackgroundColor;

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final localOrigin = _clampOriginRect(widget.originRect, size);
        _hasOrigin = localOrigin != null;

        final Widget containerBody;
        if (localOrigin == null) {
          containerBody = _AnimatedSolidColorBox(
            opacity: _backdropOpacity,
            color: scaffoldBg,
            child: _ContainerTransform(
              progress: widget.animation,
              alignment: Alignment.center,
              origin: null,
              size: size,
              child: FadeTransition(
                opacity: _contentOpacity,
                child: cachedChild,
              ),
            ),
          );
        } else {
          final isSettledFull =
              widget.animation.status == AnimationStatus.completed;
          containerBody = ClipRRect(
            clipper: _OriginContainerClipper(
              progress: widget.animation,
              origin: localOrigin,
              cornerRadius: kSettingsContainerCornerRadius,
            ),
            clipBehavior: isSettledFull ? Clip.none : Clip.antiAlias,
            child: _AnimatedSolidColorBox(
              opacity: _backdropOpacity,
              color: scaffoldBg,
              child: _ContainerTransform(
                progress: widget.animation,
                alignment: Alignment.topCenter,
                origin: localOrigin,
                size: size,
                child: FadeTransition(
                  opacity: _contentOpacity,
                  child: cachedChild,
                ),
              ),
            ),
          );
        }

        return SizedBox.expand(
          child: IgnorePointer(
            ignoring: _effectiveStatus == AnimationStatus.reverse,
            child: containerBody,
          ),
        );
      },
    );
  }
}

/// Animates the covered root Settings page receding around
/// [originRect]'s center beneath a composited dark scrim (`0.0 -> 0.35`).
class SettingsContainerBackgroundTransition extends StatefulWidget {
  /// Creates a depth-recede wrapper for an underlying page.
  const SettingsContainerBackgroundTransition({
    super.key,
    required this.progress,
    required this.originRect,
    required this.child,
  });

  /// Transition progress (`0.0` when uncovered, `1.0` when covered).
  final Animation<double> progress;

  /// Origin row [Rect] in this container's coordinate space, or `null`.
  final Rect? originRect;

  /// Underlying page content cached via [RepaintBoundary].
  final Widget child;

  @override
  State<SettingsContainerBackgroundTransition> createState() =>
      _SettingsContainerBackgroundTransitionState();
}

class _SettingsContainerBackgroundTransitionState
    extends State<SettingsContainerBackgroundTransition> {
  late Animation<double> _scrimOpacity;

  @override
  void initState() {
    super.initState();
    _initScrimAnimation();
  }

  void _initScrimAnimation() {
    _scrimOpacity = _MappedProgressAnimation(
      parent: widget.progress,
      evaluate: (raw) => lerpDouble(0.0, 0.35, raw.clamp(0.0, 1.0))!,
    );
  }

  @override
  void didUpdateWidget(SettingsContainerBackgroundTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      _initScrimAnimation();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cachedChild = RepaintBoundary(child: widget.child);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final localOrigin = _clampOriginRect(widget.originRect, size);
        final originAlignment = _originAlignmentFor(localOrigin, size);

        return Stack(
          fit: StackFit.expand,
          children: [
            _BackgroundScaleTransform(
              progress: widget.progress,
              alignment: originAlignment,
              child: cachedChild,
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: _AnimatedSolidColorBox(
                  opacity: _scrimOpacity,
                  color: Colors.black,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _BackgroundScaleTransform extends AnimatedWidget {
  const _BackgroundScaleTransform({
    required Animation<double> progress,
    required this.alignment,
    required this.child,
  }) : super(listenable: progress);

  final Alignment alignment;
  final Widget child;

  Animation<double> get _progress => listenable as Animation<double>;

  @override
  Widget build(BuildContext context) {
    final settledZero = _progress.status == AnimationStatus.dismissed;
    final t = _settledRawProgress(_progress);
    final scale = useMobileSettings
        ? lerpDouble(1.0, 0.97, t.clamp(0.0, 1.0))!
        : settledZero
        ? 1.0
        : lerpDouble(1.0, 0.96, t)!;
    return Transform.scale(alignment: alignment, scale: scale, child: child);
  }
}

/// In-hub Origin-Anchored Container Expand / Collapse switcher driven by `cue`'s
/// interruptible [Cue.onToggle] spring physics ([settingsExpandMotion] forward /
/// [settingsCollapseMotion] reverse).
class SettingsContainerExpandSwitcher extends StatelessWidget {
  /// Creates an in-hub `cue` container expand/collapse switcher.
  const SettingsContainerExpandSwitcher({
    super.key,
    required this.isRoot,
    required this.pageKey,
    required this.originRect,
    required this.child,
  });

  /// Whether [child] is currently the root Settings view.
  final bool isRoot;

  /// Key distinguishing root vs section sub-pages (e.g. `ValueKey(section ?? '_root')`).
  final Key pageKey;

  /// Origin [Rect] of the tapped category row in this switcher's coordinates.
  final Rect? originRect;

  /// Active Settings view widget.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: child,
      );
    }

    return Cue.onToggle(
      toggled: !isRoot,
      motion: settingsExpandMotion(),
      reverseMotion: settingsCollapseMotion(),
      child: TweenActor<double>(
        from: 0.0,
        to: 1.0,
        builder: (context, animation) => _SettingsSwitcherStage(
          animation: animation,
          isRoot: isRoot,
          pageKey: pageKey,
          originRect: originRect,
          child: child,
        ),
      ),
    );
  }
}

class _SettingsSwitcherStage extends StatefulWidget {
  const _SettingsSwitcherStage({
    required this.animation,
    required this.isRoot,
    required this.pageKey,
    required this.originRect,
    required this.child,
  });

  final Animation<double> animation;
  final bool isRoot;
  final Key pageKey;
  final Rect? originRect;
  final Widget child;

  @override
  State<_SettingsSwitcherStage> createState() => _SettingsSwitcherStageState();
}

class _SettingsSwitcherStageState extends State<_SettingsSwitcherStage> {
  Widget? _rootChild;
  Widget? _sectionChild;
  Rect? _activeOriginRect;

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_onAnimationStatus);
    _activeOriginRect = widget.originRect;
    if (widget.isRoot) {
      _rootChild = widget.child;
    } else {
      _sectionChild = widget.child;
    }
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    if ((status == AnimationStatus.completed &&
            !widget.isRoot &&
            _rootChild != null) ||
        (status == AnimationStatus.dismissed &&
            widget.isRoot &&
            _sectionChild != null)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = widget.animation.status;
        if (current == AnimationStatus.completed && !widget.isRoot) {
          setState(() => _rootChild = null);
        } else if (current == AnimationStatus.dismissed && widget.isRoot) {
          setState(() {
            _sectionChild = null;
            _activeOriginRect = null;
          });
        }
      });
    }
  }

  @override
  void didUpdateWidget(_SettingsSwitcherStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_onAnimationStatus);
      widget.animation.addStatusListener(_onAnimationStatus);
    }

    if (oldWidget.pageKey == widget.pageKey) {
      if (widget.isRoot) {
        _rootChild = widget.child;
      } else {
        _sectionChild = widget.child;
      }
      return;
    }

    if (oldWidget.isRoot && !widget.isRoot) {
      // Root -> Section expand (including rapid retargeting mid-collapse).
      _rootChild = oldWidget.child;
      _sectionChild = widget.child;
      _activeOriginRect = widget.originRect;
    } else if (!oldWidget.isRoot && widget.isRoot) {
      // Section -> Root collapse back into the remembered origin row.
      _rootChild = widget.child;
      _sectionChild = oldWidget.child;
    } else {
      // Direct section-to-section switch.
      _sectionChild = widget.child;
      _activeOriginRect = widget.originRect;
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onAnimationStatus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_rootChild != null)
            SettingsContainerBackgroundTransition(
              progress: widget.animation,
              originRect: _activeOriginRect,
              child: _rootChild!,
            ),
          if (_sectionChild != null)
            SettingsContainerForegroundTransition(
              animation: widget.animation,
              originRect: _activeOriginRect,
              child: _sectionChild!,
            ),
        ],
      ),
    );
  }
}
