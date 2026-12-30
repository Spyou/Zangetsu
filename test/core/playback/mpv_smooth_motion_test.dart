import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';

void main() {
  test('off sends mpv nothing at all', () {
    expect(mpvSmoothMotionOptions(on: false, refreshRate: 120), isEmpty);
  });

  test('on blends to the screen refresh rate', () {
    expect(mpvSmoothMotionOptions(on: true, refreshRate: 120), {
      'override-display-fps': '120.000',
      'video-sync': 'display-resample',
      'interpolation': 'yes',
    });
  });

  test('skipped when mpv cannot do it', () {
    expect(mpvSmoothMotionOptions(on: true, refreshRate: 0), isEmpty);
    expect(
      mpvSmoothMotionOptions(on: true, refreshRate: 60, vo: 'mediacodec_embed'),
      isEmpty,
    );
  });
}
