import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/features/settings/buffer_cache_screen.dart';

void main() {
  test('custom values keep ExoPlayer ordering: start/stall <= min <= max', () {
    // Slider order the user could pick: minimum below start, maximum below min.
    final p = PlaybackPrefs.customExoBufferParamsFor(
      minSecs: 5,
      maxSecs: 5,
      startSecs: 20,
      rebufferSecs: 40,
      backSecs: 30,
      memoryMb: 256,
    );
    expect(p['startBufferMs'], 20000);
    expect(p['rebufferMs'], 40000);
    expect(
      p['minBufferMs'],
      40000,
      reason: 'lifted to the larger of the three',
    );
    expect(p['maxBufferMs'], 40000, reason: 'never below the minimum');
    expect(p['targetBufferBytes'], 256 * 1024 * 1024);
    expect(p['backBufferMs'], 30000);
  });

  test('twenty minutes is allowed and passes through', () {
    final p = PlaybackPrefs.customExoBufferParamsFor(
      minSecs: 600,
      maxSecs: 1200,
      startSecs: 3,
      rebufferSecs: 5,
      backSecs: 120,
      memoryMb: 1024,
    );
    expect(p['minBufferMs'], 600000);
    expect(p['maxBufferMs'], 1200000);
  });

  test('buffer sliders read in seconds, memory in MB or GB', () {
    expect(formatBufferSeconds(45), '45 s');
    expect(formatBufferSeconds(150), '150 s');
    expect(formatBufferSeconds(1200), '1200 s');
    expect(formatBufferMemory(512), '512 MB');
    expect(formatBufferMemory(1024), '1 GB');
  });
}
