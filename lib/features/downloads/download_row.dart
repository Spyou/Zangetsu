import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_widgets.dart';

/// "Downloading · 4.2 MB/s          Pause all"
class DownloadGroupHeading extends StatelessWidget {
  const DownloadGroupHeading(
    this.label, {
    super.key,
    this.detail,
    this.action,
    this.onAction,
  });

  final String label;
  final String? detail;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(20, 10, 12, 0),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                text: label,
                children: [
                  if (detail != null)
                    TextSpan(
                      text: ' · $detail',
                      style: TextStyle(
                        color: SettingsPresentation.subtitleColor(context),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.body.copyWith(
                color: AppColors.accent,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (action != null)
            TextButton(
              onPressed: onAction,
              child: Text(
                action!,
                style: AppText.body.copyWith(
                  color: AppColors.accent,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// The one button on a download row. Rounds into a circle when [round].
class DownloadRowButton extends StatelessWidget {
  const DownloadRowButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.round = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool round;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon, size: 22),
    style: IconButton.styleFrom(
      backgroundColor: AppColors.accentSoft,
      foregroundColor: AppColors.accent,
      fixedSize: const Size.square(40),
      minimumSize: Size.zero,
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(round ? 20 : 14),
      ),
    ),
  );
}

/// Progress as a wave that flows while [moving] and settles flat when it isn't.
class DownloadWave extends StatefulWidget {
  const DownloadWave({super.key, required this.value, required this.moving});

  /// Null = busy with no known end: a full wave and no percent.
  final double? value;
  final bool moving;

  @override
  State<DownloadWave> createState() => _DownloadWaveState();
}

class _DownloadWaveState extends State<DownloadWave>
    with TickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );
  late final _height = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: widget.moving ? 1 : 0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(DownloadWave old) {
    super.didUpdateWidget(old);
    if (old.moving != widget.moving) _sync();
  }

  void _sync() {
    final target = widget.moving ? 1.0 : 0.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _phase.stop();
      _height.value = target;
      return;
    }
    if (widget.moving) {
      if (!_phase.isAnimating) _phase.repeat();
      _height.animateTo(target);
    } else {
      // Keep flowing until it's flat, then cost nothing.
      _height.animateTo(target).whenComplete(() {
        if (mounted && !widget.moving) _phase.stop();
      });
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    _height.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.value?.clamp(0.0, 1.0);
    final color = widget.moving
        ? AppColors.accent
        : SettingsPresentation.subtitleColor(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 9, end: 10),
      child: Row(
        children: [
          Expanded(
            child: RepaintBoundary(
              // Progress arrives about once a second; glide between the steps.
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: value ?? 1),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 600),
                builder: (context, shown, _) => CustomPaint(
                  size: const Size(double.infinity, 12),
                  painter: _WavePainter(
                    value: shown,
                    phase: _phase,
                    height: _height,
                    color: color,
                    track: AppColors.accent.withValues(alpha: .18),
                    dot: AppColors.accent,
                    rtl: Directionality.of(context) == TextDirection.rtl,
                  ),
                ),
              ),
            ),
          ),
          if (value != null)
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 46),
              child: Text(
                '${(value * 100).round()}%',
                textAlign: TextAlign.end,
                style: AppText.caption.copyWith(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.value,
    required this.phase,
    required this.height,
    required this.color,
    required this.track,
    required this.dot,
    required this.rtl,
  }) : super(repaint: Listenable.merge([phase, height]));

  final double value;
  final Animation<double> phase;
  final Animation<double> height;
  final Color color;
  final Color track;
  final Color dot;
  final bool rtl;

  static const _stroke = 4.0;
  static const _length = 34.0;
  static const _gap = 8.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (rtl) {
      canvas
        ..translate(size.width, 0)
        ..scale(-1, 1);
    }
    const left = _stroke / 2;
    final right = size.width - left;
    final mid = size.height / 2;
    final end = math.max(left + .1, left + (right - left) * value);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = _stroke;

    if (end + _gap < right) {
      canvas
        ..drawLine(
          Offset(end + _gap, mid),
          Offset(right, mid),
          paint..color = track,
        )
        ..drawCircle(Offset(right, mid), left, Paint()..color = dot);
    }

    final rise = 3.4 * height.value;
    final path = Path()..moveTo(left, mid);
    if (rise > .05) {
      for (var x = left; x < end; x += 1.5) {
        // Flat at both ends so the round caps sit on the line.
        final ease = math.min(1.0, math.min(x - left, end - x) / 8);
        final turn = (x / _length - phase.value) * 2 * math.pi;
        path.lineTo(x, mid + rise * ease * math.sin(turn));
      }
    }
    path.lineTo(end, mid);
    canvas.drawPath(path, paint..color = color);
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.value != value ||
      old.color != color ||
      old.track != track ||
      old.dot != dot ||
      old.rtl != rtl;
}
