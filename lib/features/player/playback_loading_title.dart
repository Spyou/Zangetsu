import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'loading_mark.dart';

Map<String, String>? playbackArtworkHeaders(
  String? artwork,
  String? cover,
  Map<String, String>? headers,
) {
  final image = Uri.tryParse(artwork ?? '');
  final original = Uri.tryParse(cover ?? '');
  if (image == null || original == null || image.host.isEmpty) return null;
  if (image.scheme != 'http' && image.scheme != 'https') return null;
  return image.scheme == original.scheme &&
          image.host == original.host &&
          image.port == original.port
      ? headers
      : null;
}

/// Startup screen content: the Zangetsu mark breathing slowly, the
/// status line under it and a speed line under that. One widget for every
/// player path so mpv and the Flutter TV launch look the same.
///
/// The mark, the status and the speed each have a fixed slot, so nothing moves
/// when the speed line comes and goes or the status text changes.
class PlaybackLoadingTitle extends StatelessWidget {
  const PlaybackLoadingTitle({
    super.key,
    required this.title,
    required this.status,
    this.logo,
    this.speed,
  });

  /// Only read aloud; the loader shows the app's mark, not the show's title.
  final String title;
  final String status;

  /// Kept so callers don't change; the show's own logo is no longer drawn.
  final String? logo;

  /// Reads the current download speed in bytes/s (null if unknown). Polled
  /// every 700 ms; its slot is always reserved so the layout never shifts.
  final Future<String?> Function()? speed;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    // Sized from the box it sits in, so the small portrait video box doesn't
    // get a full-screen-sized mark.
    builder: (context, c) {
      final w = c.maxWidth.isFinite
          ? c.maxWidth
          : MediaQuery.sizeOf(context).width;
      final h = c.maxHeight.isFinite
          ? c.maxHeight
          : MediaQuery.sizeOf(context).height;
      return _build(context, math.min(w, h));
    },
  );

  Widget _build(BuildContext context, double shortSide) {
    // A third of the short side, 56-140; a big screen (TV) is allowed up to 200.
    final markSize = (shortSide * 0.34).clamp(
      56.0,
      shortSide >= 500 ? 200.0 : 140.0,
    );
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // A soft black pool behind the mark so it reads over any artwork.
            // It is drawn larger than the slot and doesn't take layout space.
            SizedBox(
              width: markSize,
              height: markSize,
              child: OverflowBox(
                maxWidth: markSize * 3,
                maxHeight: markSize * 3,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    IgnorePointer(
                      child: Container(
                        key: const ValueKey('loading-fade'),
                        width: markSize * 3,
                        height: markSize * 3,
                        decoration: const BoxDecoration(
                          // Many gentle steps, so there is no visible edge.
                          gradient: RadialGradient(
                            colors: [
                              Color(0x59000000),
                              Color(0x40000000),
                              Color(0x24000000),
                              Color(0x0F000000),
                              Color(0x00000000),
                            ],
                            stops: [0, 0.3, 0.55, 0.8, 1],
                          ),
                        ),
                      ),
                    ),
                    Semantics(
                      label: title,
                      child: ExcludeSemantics(
                        child: LoadingMark(
                          key: const ValueKey('loading-mark'),
                          size: markSize,
                          animate: !MediaQuery.disableAnimationsOf(context),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              child: SizedBox(
                key: ValueKey(status),
                height: 40,
                child: Center(
                  child: Text(
                    status,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    style: const TextStyle(
                      color: Color(0xB8FFFFFF),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
            // Reserved even when no reader is wired yet, so the line appearing
            // later can't push the mark and the status up.
            SizedBox(
              height: 16,
              child: speed == null ? null : _SpeedLine(read: speed!),
            ),
          ],
        ),
      ),
    );
  }
}

/// The mark fades in after a short beat, then breathes slowly (1.0 → 1.04 over
/// two seconds) while the screen waits. It is drawn once and only scaled, so it
/// costs next to nothing. Reduced motion shows it still.
class LoadingMark extends StatefulWidget {
  const LoadingMark({super.key, required this.size, this.animate = true});

  final double size;
  final bool animate;

  @override
  State<LoadingMark> createState() => _LoadingMarkState();
}

class _LoadingMarkState extends State<LoadingMark>
    with TickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  );
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
    value: widget.animate ? 0 : 1,
  );
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _fade,
    curve: const Interval(400 / 1100, 1),
  );

  @override
  void initState() {
    super.initState();
    if (widget.animate) {
      _pulse.repeat(reverse: true);
      _fade.forward();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: widget.size,
    height: widget.size,
    child: FadeTransition(
      opacity: _opacity,
      child: ScaleTransition(
        scale: Tween<double>(begin: 1, end: 1.04).animate(_pulse),
        child: RepaintBoundary(child: LoadingMarkPaint(size: widget.size)),
      ),
    ),
  );
}

class _SpeedLine extends StatefulWidget {
  const _SpeedLine({required this.read});

  final Future<String?> Function() read;

  @override
  State<_SpeedLine> createState() => _SpeedLineState();
}

class _SpeedLineState extends State<_SpeedLine> {
  /// A dip to nothing shorter than this keeps the last value on screen, so a
  /// bursty connection doesn't make the line blink.
  static const _hold = Duration(milliseconds: 2500);

  String? _text;
  DateTime _lastSeen = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _timer;
  bool _reading = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 700), (_) => _poll());
  }

  Future<void> _poll() async {
    if (_reading) return;
    _reading = true;
    final bytes = double.tryParse(await widget.read() ?? '') ?? 0;
    _reading = false;
    if (!mounted) return;
    final now = DateTime.now();
    final String? next;
    if (bytes > 0) {
      _lastSeen = now;
      next = bytes >= 1024 * 1024
          ? '${(bytes / 1048576).toStringAsFixed(1)} MB/s'
          : '${(bytes / 1024).round()} KB/s';
    } else {
      next = now.difference(_lastSeen) < _hold ? _text : null;
    }
    if (next != _text) setState(() => _text = next);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: _text == null,
    child: AnimatedOpacity(
      opacity: _text == null ? 0 : 1,
      duration: const Duration(milliseconds: 300),
      child: Text(
        _text ?? '0 KB/s',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Color(0x8FFFFFFF), fontSize: 11),
      ),
    ),
  );
}
