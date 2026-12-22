import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/app_text.dart';

const Duration _sweep = Duration(milliseconds: 400);

/// Longest the ink waits for [playInkSlash]'s switch before clearing anyway.
const Duration _switchLimit = Duration(milliseconds: 700);

/// Whatever goes wrong, the ink is gone by then.
const Duration _hardLimit = Duration(seconds: 3);

bool _playing = false;

/// Sweeps a brush of ink over the screen, runs [onCovered] while nothing can be
/// seen, then clears it. Any hitch in the switch happens behind the ink.
///
/// [onCovered] always runs, exactly once. With animations off (system setting
/// or Performance mode) or a slash already playing it runs right away.
Future<void> playInkSlash(
  BuildContext context, {
  required String label,
  required Future<void> Function() onCovered,
}) async {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (_playing || overlay == null || MediaQuery.disableAnimationsOf(context)) {
    return onCovered();
  }
  _playing = true;
  final finished = Completer<void>();
  void finish() {
    if (!finished.isCompleted) finished.complete();
  }

  Future<void>? switched;
  Future<void> switchOnce() =>
      switched ??= Future.sync(onCovered).catchError((Object e) {
        debugPrint('[ink] switch failed: $e');
      });

  final entry = OverlayEntry(
    builder: (_) =>
        _InkSlash(label: label, onCovered: switchOnce, onDone: finish),
  );
  // A timer, not the animation: it still fires if frames stop coming.
  final guard = Timer(_hardLimit, finish);
  overlay.insert(entry);
  await finished.future;
  guard.cancel();
  if (overlay.mounted) entry.remove();
  entry.dispose();
  _playing = false;
  await switchOnce();
}

class _InkSlash extends StatefulWidget {
  const _InkSlash({
    required this.label,
    required this.onCovered,
    required this.onDone,
  });

  final String label;
  final Future<void> Function() onCovered;
  final VoidCallback onDone;

  @override
  State<_InkSlash> createState() => _InkSlashState();
}

class _InkSlashState extends State<_InkSlash>
    with SingleTickerProviderStateMixin {
  /// 0 to 1 covers the screen, 1 to 2 clears it.
  late final AnimationController _c = AnimationController(
    vsync: this,
    upperBound: 2,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    await _c.animateTo(1, duration: _sweep, curve: Curves.easeInOutCubic);
    await widget.onCovered().timeout(_switchLimit, onTimeout: () {});
    // Let the new page's first, heaviest frames go by behind the ink.
    for (var i = 0; i < 3 && mounted; i++) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted) return;
    await _c.animateTo(2, duration: _sweep, curve: Curves.easeInOutCubic);
    widget.onDone();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AbsorbPointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: InkSlashPainter(_c),
          child: Center(
            child: FadeTransition(
              // Only while the ink covers everything.
              opacity: _c.drive(
                Animatable<double>.fromCallback(
                  (v) => (1 - ((v - 1).abs() - .02) / .16).clamp(0.0, 1.0),
                ),
              ),
              child: Text(
                widget.label,
                textAlign: TextAlign.center,
                style: AppText.title.copyWith(
                  color: const Color(0xFFF5F3EC),
                  fontSize: 42,
                  fontWeight: FontWeight.w800,
                  decoration: TextDecoration.none,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// One bristle: how far its front and back lag behind the brush, 0 to 1.
typedef _Bristle = ({double front, double back, double streak});

/// Draws the stroke from bottom-left to top-right as a row of thin bristles.
/// Everything random is made once, so a frame only moves points around.
class InkSlashPainter extends CustomPainter {
  InkSlashPainter(this.progress) : super(repaint: progress);

  final Animation<double> progress;

  static const Color _ink = Color(0xFF08080A);
  static const double _angle = -1.05;
  static const double _tip = 26;

  static final List<_Bristle> _bristles = () {
    final r = math.Random(77);
    return [
      for (var i = 0; i < 230; i++)
        (
          front:
              .1 +
              .05 * math.sin(i * .055) +
              .03 * math.sin(i * .17 + 2) +
              .05 * math.pow(r.nextDouble(), 2),
          back:
              .12 +
              .06 * math.sin(i * .05 + 1) +
              .035 * math.sin(i * .21) +
              .16 * math.pow(r.nextDouble(), 3),
          streak: r.nextDouble(),
        ),
    ];
  }();

  static final List<({double ahead, double across, double radius})> _drops =
      () {
        final r = math.Random(5);
        return [
          for (var i = 0; i < 36; i++)
            (
              ahead: r.nextDouble() * 85 - 25,
              across: r.nextDouble() - .5,
              radius: .8 + r.nextDouble() * r.nextDouble() * 6,
            ),
        ];
      }();

  @override
  void paint(Canvas canvas, Size size) {
    final p = progress.value;
    if (p <= 0 || p >= 2) return;
    final cos = math.cos(_angle).abs(), sin = math.sin(_angle).abs();
    // The screen's size measured along and across the stroke.
    final length = size.width * cos + size.height * sin + 2 * _tip;
    final width = size.width * sin + size.height * cos;
    final start = -length / 2;
    final head = math.min(p, 1.0), tail = math.max(p - 1, 0.0);
    final lane = width / _bristles.length;

    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..rotate(_angle);

    // Plain triangles in one call, so there is no path to work out per frame.
    final points = Float32List(_bristles.length * 24);
    var n = 0;
    void add(double x, double y) {
      points[n++] = x;
      points[n++] = y;
    }

    final streaks = <Offset>[];
    for (var i = 0; i < _bristles.length; i++) {
      final b = _bristles[i];
      final y = -width / 2 + (i + .5) * lane, half = lane / 2 + .9;
      final to = start + (head * 1.35 - b.front) * length;
      final from = math.max(start, start + (tail * 1.5 - b.back) * length);
      if (to <= from) continue;
      final tip = math.min(_tip, (to - from) / 2);
      final l = from + (from > start ? tip : 0), r = to - tip;
      add(from, y);
      add(l, y - half);
      add(l, y + half);
      add(l, y - half);
      add(r, y - half);
      add(r, y + half);
      add(l, y - half);
      add(r, y + half);
      add(l, y + half);
      add(r, y - half);
      add(to, y);
      add(r, y + half);
      if (b.streak > .8 && to - from > 220) {
        streaks
          ..add(Offset(from + 90 * b.streak, y))
          ..add(Offset(to - 110 * b.streak, y));
      }
    }
    final ink = Paint()..color = _ink;
    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      Float32List.sublistView(points, 0, n),
    );
    canvas.drawVertices(vertices, BlendMode.srcOver, ink);
    vertices.dispose();
    canvas.drawPoints(
      ui.PointMode.lines,
      streaks,
      Paint()
        ..color = const Color(0x0AFFFFFF)
        ..strokeWidth = 1.1,
    );
    if (p < 1) {
      final front = start + (head * 1.35 - .1) * length;
      for (final d in _drops) {
        canvas.drawCircle(
          Offset(front + d.ahead, d.across * width),
          d.radius,
          ink,
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(InkSlashPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
