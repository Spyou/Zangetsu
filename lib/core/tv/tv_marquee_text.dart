import 'package:flutter/material.dart';

/// One line of text that scrolls sideways in a loop when it is too long to
/// fit, like a long song title on a music player; text that fits is drawn
/// as a plain [Text].
///
/// Each loop pauses for [pause] at the start, then slides the text left at
/// [speed] logical pixels per second until the repeated copy (after [gap])
/// is back where the text began. With animations disabled it falls back to
/// an ellipsis.
class TvMarqueeText extends StatefulWidget {
  const TvMarqueeText(
    this.text, {
    super.key,
    this.style,
    this.gap = 32,
    this.speed = 40,
    this.pause = const Duration(milliseconds: 1200),
  });

  /// The text shown.
  final String text;

  /// Style for [text]; merged over the ambient [DefaultTextStyle].
  final TextStyle? style;

  /// Space between the end of the text and its repeated copy.
  final double gap;

  /// Scroll speed in logical pixels per second.
  final double speed;

  /// Still time at the start of every loop.
  final Duration pause;

  @override
  State<TvMarqueeText> createState() => _TvMarqueeTextState();
}

class _TvMarqueeTextState extends State<TvMarqueeText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  /// Distance one loop travels; 0 while the text fits.
  double _distance = 0;

  // Built here, not lazily: a `late final` initializer would first run inside
  // dispose() when the text fits, creating a ticker on a dying State.
  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Starts (or restarts) the loop for [distance], or stops it when the
  /// text fits.
  void _run(double distance) {
    if (distance == _distance) return;
    _distance = distance;
    _controller.stop();
    if (distance <= 0) {
      _controller.value = 0;
      return;
    }
    final slideMs = (distance / widget.speed * 1000).round();
    _controller.duration = Duration(
      milliseconds: widget.pause.inMilliseconds + slideMs,
    );
    _controller.repeat();
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final textWidth = painter.width;
        final height = painter.height;
        painter.dispose();
        final maxWidth = constraints.maxWidth;
        final fits = !maxWidth.isFinite || textWidth <= maxWidth;
        final still = MediaQuery.disableAnimationsOf(context);
        final distance = fits || still ? 0.0 : textWidth + widget.gap;
        // Started after this frame: changing the controller during build
        // would mark the AnimatedBuilder below dirty mid-build.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _run(distance);
        });
        if (fits || still) {
          return Text(
            widget.text,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            softWrap: false,
          );
        }
        final pauseShare =
            widget.pause.inMilliseconds /
            (widget.pause.inMilliseconds + distance / widget.speed * 1000);
        return SizedBox(
          width: maxWidth,
          height: height,
          child: ClipRect(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) {
                final t = _controller.value;
                final slide = t <= pauseShare
                    ? 0.0
                    : (t - pauseShare) / (1 - pauseShare);
                return Transform.translate(
                  offset: Offset(-distance * slide, 0),
                  child: child,
                );
              },
              child: OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                minWidth: 0,
                maxWidth: double.infinity,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(widget.text, style: style, maxLines: 1),
                    SizedBox(width: widget.gap),
                    // The trailing copy only closes the loop visually:
                    // painted text, hidden from screen readers and finders.
                    ExcludeSemantics(
                      child: RichText(
                        text: TextSpan(text: widget.text, style: style),
                        maxLines: 1,
                        textScaler: MediaQuery.textScalerOf(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
