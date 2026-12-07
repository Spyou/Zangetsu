import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/theme/app_colors.dart';

/// Resolves the dynamic Material You primary colour for the wavy seekbar.
///
/// Zangetsu's theme puts white on `colorScheme.primary` and stores the active
/// Material You / accent colour in [AppColors.accent] (mirrored to
/// `colorScheme.secondary`). If a standalone [ThemeData] sets a non-white
/// `colorScheme.primary`, that takes precedence so isolated widget tests work.
Color resolveWavyPrimaryColor(BuildContext context) {
  final primary = Theme.of(context).colorScheme.primary;
  if (primary != AppColors.textPrimary &&
      primary != Colors.white &&
      primary != const Color(0xFF6750A4) &&
      primary != const Color(0xFFD0BCFF)) {
    return primary;
  }
  return AppColors.accent;
}

/// Parameters for one of the 3 overlapping aurora ribbons.
class WavyRibbonSpec {
  const WavyRibbonSpec({
    required this.strokeDp,
    required this.whiteBlend,
    required this.alpha,
    required this.ampDp,
    required this.freq,
    required this.phaseScale,
    required this.phaseOffset,
  });

  final double strokeDp;
  final double whiteBlend;
  final double alpha;
  final double ampDp;
  final double freq;
  final double phaseScale;
  final double phaseOffset;
}

/// Paints the 3-ribbon aurora wave seekbar on a horizontal track:
///  1. Straight rounded remaining (`white @ 18%`) & buffered (`white @ 40%`) bars.
///  2. `4dp` solid `primary` played base bar from `trackLeft` to `thumbX`.
///  3. Optional AniSkip chapter/skip notches (`marks`).
///  4. 3 overlapping ribbons rising strictly above `baseY` (hidden when
///     `thumbX < 24dp` or `ampMultiplier <= 0.001`).
///  5. Layered halo thumb (`20dp` `28%` halo + `12dp` solid center + `1.5dp`
///     crisp inner ring).
class WavySeekbarPainter extends CustomPainter {
  WavySeekbarPainter({
    required this.progress,
    this.buffered = 0.0,
    required this.primaryColor,
    double phase = 0.0,
    double ampMultiplier = 1.0,
    this.phaseListenable,
    this.ampListenable,
    this.horizontalPadding = 10.0,
    this.trackHeight = 4.0,
    this.marks = const [],
    this.showThumb = true,
  }) : _staticPhase = phase,
       _staticAmp = ampMultiplier,
       super(
         repaint: Listenable.merge([
           ?phaseListenable,
           ?ampListenable,
         ]),
       );

  final double progress;
  final double buffered;
  final Color primaryColor;
  final double _staticPhase;
  final double _staticAmp;
  final ValueListenable<double>? phaseListenable;
  final ValueListenable<double>? ampListenable;
  final double horizontalPadding;
  final double trackHeight;
  final List<double> marks;
  final bool showThumb;

  double get phase => phaseListenable?.value ?? _staticPhase;
  double get ampMultiplier =>
      (ampListenable?.value ?? _staticAmp).clamp(0.0, 1.0);

  /// Common period of `1.0`, `0.8`, and `0.6` (`10π` → `5×2π`, `4×2π`, `3×2π`).
  static const double phasePeriod = 10.0 * math.pi;

  /// Minimum played width (dp) before ribbons appear.
  static const double minWaveSpan = 24.0;

  /// Draw order: Back → Mid → Front so the front ribbon paints cleanly on top.
  static const List<WavyRibbonSpec> ribbonSpecs = [
    // Ribbon 3 (Back)
    WavyRibbonSpec(
      strokeDp: 1.3,
      whiteBlend: 0.25,
      alpha: 0.30,
      ampDp: 10.0,
      freq: 0.95,
      phaseScale: 0.6,
      phaseOffset: 2.5,
    ),
    // Ribbon 2 (Mid)
    WavyRibbonSpec(
      strokeDp: 1.6,
      whiteBlend: 0.40,
      alpha: 0.58,
      ampDp: 8.5,
      freq: 1.25,
      phaseScale: 0.8,
      phaseOffset: 1.3,
    ),
    // Ribbon 1 (Front)
    WavyRibbonSpec(
      strokeDp: 2.0,
      whiteBlend: 0.0,
      alpha: 0.95,
      ampDp: 9.0,
      freq: 1.6,
      phaseScale: 1.0,
      phaseOffset: 0.0,
    ),
  ];

  /// Smooth end-taper envelope: `sin(π * u)^1.4`, clamped against FP drift.
  static double envelope(double u) {
    final s = math.sin(math.pi * u.clamp(0.0, 1.0));
    if (s <= 1e-9) return 0.0;
    return math.pow(s, 1.4).toDouble();
  }

  /// Vertical coordinate for [spec] at normalised `u ∈ [0, 1]`.
  /// Strictly satisfies `y ∈ [baseY - spec.ampDp, baseY]` (never dips below).
  static double ribbonY({
    required double baseY,
    required double u,
    required double phase,
    required double ampMultiplier,
    required WavyRibbonSpec spec,
  }) {
    final env = envelope(u);
    final wave =
        0.5 +
        0.5 *
            math.sin(
              u * 2.0 * math.pi * spec.freq -
                  phase * spec.phaseScale +
                  spec.phaseOffset,
            );
    return baseY - wave * spec.ampDp * env * ampMultiplier;
  }

  /// Computes `baseY` so both the `10dp` peak rise above and `10dp` outer thumb
  /// halo below stay inside [size.height] whenever height permits.
  static double resolveBaseY(Size size) {
    if (size.height >= 22.0) {
      return (size.height * 0.5 + 1.0).clamp(11.0, size.height - 10.0);
    }
    return size.height * 0.5;
  }

  final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  final Paint _ringPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;
  final Paint _ribbonPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final Path _ribbonPath = Path();

  @override
  void paint(Canvas canvas, Size size) {
    final trackLeft = horizontalPadding;
    final trackRight = math.max(trackLeft, size.width - horizontalPadding);
    final trackWidth = trackRight - trackLeft;
    if (trackWidth <= 0) return;

    final baseY = resolveBaseY(size);
    final halfBar = trackHeight * 0.5;
    final barTop = baseY - halfBar;
    final barBottom = baseY + halfBar;
    final barRadius = Radius.circular(halfBar);

    // 1. Straight remaining track (white @ 18%).
    _fillPaint.color = Colors.white.withValues(alpha: 0.18);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(trackLeft, barTop, trackRight, barBottom),
        barRadius,
      ),
      _fillPaint,
    );

    // 2. Straight buffered track (white @ 40%).
    final bufferedFrac = buffered.clamp(0.0, 1.0);
    if (bufferedFrac > 0.0) {
      final bufferedRight = trackLeft + trackWidth * bufferedFrac;
      _fillPaint.color = Colors.white.withValues(alpha: 0.40);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(trackLeft, barTop, bufferedRight, barBottom),
          Radius.circular(math.min(halfBar, (bufferedRight - trackLeft) * 0.5)),
        ),
        _fillPaint,
      );
    }

    // 3. Solid straight base played track (`4dp` rounded in primary @ 100%).
    final clampedProgress = progress.clamp(0.0, 1.0);
    final thumbX = trackWidth * clampedProgress;
    if (thumbX > 0.0) {
      final activeRight = trackLeft + thumbX;
      _fillPaint.color = primaryColor;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(trackLeft, barTop, activeRight, barBottom),
          Radius.circular(math.min(halfBar, thumbX * 0.5)),
        ),
        _fillPaint,
      );
    }

    // 4. Optional AniSkip OP/ED boundary notches.
    if (marks.isNotEmpty) {
      _fillPaint.color = Colors.white.withValues(alpha: 0.95);
      final notchH = trackHeight + 4.0;
      for (final m in marks) {
        final mx = trackLeft + trackWidth * m.clamp(0.0, 1.0);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset(mx, baseY),
              width: 3.0,
              height: notchH,
            ),
            const Radius.circular(1.5),
          ),
          _fillPaint,
        );
      }
    }

    // 5. 3 overlapping flowing ribbons strictly above baseY.
    final currentAmp = ampMultiplier;
    if (thumbX >= minWaveSpan && currentAmp > 0.001) {
      final currentPhase = phase;
      final steps = math.max(24, (thumbX / 1.5).ceil()).clamp(24, 240);
      for (final spec in ribbonSpecs) {
        _ribbonPath.reset();
        for (var i = 0; i <= steps; i++) {
          final u = i / steps;
          final x = trackLeft + thumbX * u;
          final y = ribbonY(
            baseY: baseY,
            u: u,
            phase: currentPhase,
            ampMultiplier: currentAmp,
            spec: spec,
          );
          if (i == 0) {
            _ribbonPath.moveTo(x, y);
          } else {
            _ribbonPath.lineTo(x, y);
          }
        }
        final tinted = spec.whiteBlend > 0.0
            ? Color.lerp(primaryColor, Colors.white, spec.whiteBlend)!
            : primaryColor;
        _ribbonPaint
          ..color = tinted.withValues(alpha: spec.alpha)
          ..strokeWidth = spec.strokeDp;
        canvas.drawPath(_ribbonPath, _ribbonPaint);
      }
    }

    // 6. Layered halo thumb: 20dp halo (28%) + 12dp center + 1.5dp white ring.
    if (showThumb) {
      final center = Offset(trackLeft + thumbX, baseY);
      _fillPaint.color = primaryColor.withValues(alpha: 0.28);
      canvas.drawCircle(center, 10.0, _fillPaint);

      _fillPaint.color = primaryColor;
      canvas.drawCircle(center, 6.0, _fillPaint);

      _ringPaint.color = Colors.white.withValues(alpha: 0.92);
      canvas.drawCircle(center, 6.0, _ringPaint);
    }
  }

  @override
  bool shouldRepaint(covariant WavySeekbarPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.buffered != buffered ||
        oldDelegate.primaryColor != primaryColor ||
        oldDelegate._staticPhase != _staticPhase ||
        oldDelegate._staticAmp != _staticAmp ||
        oldDelegate.phaseListenable != phaseListenable ||
        oldDelegate.ampListenable != ampListenable ||
        oldDelegate.horizontalPadding != horizontalPadding ||
        oldDelegate.trackHeight != trackHeight ||
        oldDelegate.showThumb != showThumb ||
        !listEquals(oldDelegate.marks, marks);
  }
}

/// Interactive 3-ribbon wavy seekbar for Flutter MPV playback.
///
/// Layers a [RepaintBoundary]-isolated [WavySeekbarPainter] beneath a
/// transparent Material [Slider] so 60fps wave motion pays zero widget rebuilds
/// while touch/drag, keyboard, accessibility semantics, and `find.byType(Slider)`
/// remain intact.
class WavySeekbar extends StatefulWidget {
  const WavySeekbar({
    super.key,
    required this.min,
    required this.max,
    required this.value,
    required this.buffered,
    required this.primaryColor,
    required this.isPlaying,
    required this.hudVisible,
    required this.isScrubbing,
    this.marks = const [],
    this.height = 28.0,
    this.horizontalPadding = 10.0,
    this.onChangeStart,
    this.onChanged,
    this.onChangeEnd,
  });

  final double min;
  final double max;
  final double value;
  final double buffered;
  final Color primaryColor;
  final bool isPlaying;
  final bool hudVisible;
  final bool isScrubbing;
  final List<double> marks;
  final double height;
  final double horizontalPadding;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  State<WavySeekbar> createState() => _WavySeekbarState();
}

class _WavySeekbarState extends State<WavySeekbar>
    with TickerProviderStateMixin {
  static const double _phaseSpeedRadPerSec = 2.8;

  late final ValueNotifier<double> _phase = ValueNotifier<double>(0.0);
  late final AnimationController _ampController;
  late final CurvedAnimation _ampCurve;
  late final Ticker _ticker;
  Duration? _lastTickElapsed;

  bool get _wantsWave => widget.isPlaying && !widget.isScrubbing;

  @override
  void initState() {
    super.initState();
    _ampController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      value: _wantsWave ? 1.0 : 0.0,
    )..addStatusListener(_onAmpStatus);
    _ampCurve = CurvedAnimation(
      parent: _ampController,
      curve: Curves.easeOutCubic,
    );
    _ticker = createTicker(_onTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant WavySeekbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying ||
        oldWidget.hudVisible != widget.hudVisible ||
        oldWidget.isScrubbing != widget.isScrubbing) {
      _syncAnimation();
    }
  }

  void _onAmpStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_wantsWave) {
      _stopTicker();
    }
  }

  void _onTick(Duration elapsed) {
    final prev = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (prev == null) return;
    final dt = ((elapsed - prev).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _phase.value =
        (_phase.value + dt * _phaseSpeedRadPerSec) %
        WavySeekbarPainter.phasePeriod;
  }

  void _startTicker() {
    if (_ticker.isActive) return;
    _lastTickElapsed = null;
    _ticker.start();
  }

  void _stopTicker() {
    if (!_ticker.isActive) return;
    _ticker.stop();
    _lastTickElapsed = null;
  }

  void _syncAnimation() {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final target = _wantsWave ? 1.0 : 0.0;

    // Immediately stop every ticker/animator when HUD hides or reduced motion
    // is enabled so idle cost is 0%.
    if (!widget.hudVisible || disableAnimations) {
      _stopTicker();
      if (_ampController.isAnimating) {
        _ampController.stop();
      }
      if (disableAnimations) {
        _phase.value = 0.0;
        _ampController.value = target;
      }
      return;
    }

    if ((_ampController.value - target).abs() > 0.001) {
      _ampController.animateTo(target);
    }

    if (_wantsWave || _ampController.isAnimating || _ampController.value > 0.001) {
      _startTicker();
    } else {
      _stopTicker();
    }
  }

  @override
  void dispose() {
    _stopTicker();
    _ticker.dispose();
    _ampCurve.dispose();
    _ampController.dispose();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final span = widget.max - widget.min;
    final progress = span > 0
        ? ((widget.value - widget.min) / span).clamp(0.0, 1.0)
        : 0.0;
    final enabled =
        widget.onChanged != null ||
        widget.onChangeStart != null ||
        widget.onChangeEnd != null;

    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: WavySeekbarPainter(
                    progress: progress,
                    buffered: widget.buffered,
                    primaryColor: widget.primaryColor,
                    phaseListenable: _phase,
                    ampListenable: _ampCurve,
                    horizontalPadding: widget.horizontalPadding,
                    marks: widget.marks,
                  ),
                ),
              ),
            ),
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: widget.primaryColor,
              inactiveTrackColor: Colors.white24,
              disabledActiveTrackColor: widget.primaryColor,
              disabledInactiveTrackColor: Colors.white24,
              thumbColor: widget.primaryColor,
              disabledThumbColor: widget.primaryColor,
              overlayColor: widget.primaryColor.withValues(alpha: 0.16),
              trackHeight: 4,
              trackShape: _TransparentWavyTrackShape(),
              thumbShape: _InvisibleWavyThumbShape(
                radius: widget.horizontalPadding,
              ),
              overlayShape: SliderComponentShape.noOverlay,
            ),
            child: Slider(
              min: widget.min,
              max: widget.max,
              value: widget.value.clamp(widget.min, widget.max),
              padding: EdgeInsets.zero,
              onChangeStart: enabled ? widget.onChangeStart : null,
              onChanged: enabled ? widget.onChanged : null,
              onChangeEnd: enabled ? widget.onChangeEnd : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _InvisibleWavyThumbShape extends SliderComponentShape {
  const _InvisibleWavyThumbShape({required this.radius});

  final double radius;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      Size.fromRadius(radius);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {}
}

class _TransparentWavyTrackShape extends SliderTrackShape
    with BaseSliderTrackShape {
  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
  }) {}
}
