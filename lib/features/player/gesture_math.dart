/// How far a finger has to travel for the mpv player's swipe gestures. The
/// Android player has the same numbers in PhoneGestureMath.kt.
library;

/// Time covered by one swipe across the whole width: a minute for an episode,
/// a minute and a half from half an hour, two minutes from an hour, and never
/// more than the video itself. The seek bar is for long jumps; a swipe is for
/// fine moves.
int scrubSpanMs(int durationMs) {
  if (durationMs <= 0) return 0;
  final span = durationMs >= 3600000
      ? 120000
      : (durationMs >= 1800000 ? 90000 : 60000);
  return span > durationMs ? durationMs : span;
}

/// Milliseconds to move for a horizontal drag step of [dxPx] on a surface
/// [widthPx] wide.
int scrubDeltaMs(double dxPx, double widthPx, int durationMs) {
  if (durationMs <= 0 || widthPx <= 0) return 0;
  return (dxPx / widthPx * scrubSpanMs(durationMs)).round();
}

/// A swipe of one full screen height moves brightness or volume by 0.65 of
/// its range, so the whole range takes about a height and a half.
const double _slideSensitivity = 0.65;

/// Heights of finger travel that cover the whole brightness range.
const double brightnessSlideHeights = 1 / _slideSensitivity;

/// Volume runs 0–200% on this player (system volume, then software boost), so
/// the same finger travel per percent needs twice the swipe.
const double volumeSlideHeights = 2 / _slideSensitivity;

/// The change in the 0..1 slide value for a drag step of [dragUpPx] (up is
/// positive) on a screen [heightPx] tall.
double slideDelta(double dragUpPx, double heightPx, double heights) {
  if (heightPx <= 0 || heights <= 0) return 0;
  return dragUpPx / (heightPx * heights);
}
