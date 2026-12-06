import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('prefetch_prefs');
    Hive.init(dir.path);
  });
  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('every prefetch toggle is off by default', () async {
    await PlaybackPrefs.init();
    final p = PlaybackPrefs();
    expect(p.cacheNextEpisodeEarly, isFalse);
  });

  test('toggles are off before the box is open', () {
    final p = PlaybackPrefs();
    expect(p.cacheNextEpisodeEarly, isFalse);
  });

  test('toggles persist', () async {
    await PlaybackPrefs.init();
    final p = PlaybackPrefs();
    await p.setCacheNextEpisodeEarly(true);
    final q = PlaybackPrefs();
    expect(q.cacheNextEpisodeEarly, isTrue);
  });

  test('the Up Next card is on by default with a 6 second countdown', () async {
    await PlaybackPrefs.init();
    final p = PlaybackPrefs();
    expect(p.showNextEpisodePopup, isTrue);
    expect(p.nextEpisodeCountdownSeconds, 6);
  });

  test('the countdown is kept between 3 and 30 seconds', () async {
    await PlaybackPrefs.init();
    final p = PlaybackPrefs();
    await p.setNextEpisodeCountdownSeconds(99);
    expect(p.nextEpisodeCountdownSeconds, 30);
    await p.setNextEpisodeCountdownSeconds(1);
    expect(p.nextEpisodeCountdownSeconds, 3);
  });

  test('the card and countdown are on and 6s before the box opens', () {
    final p = PlaybackPrefs();
    expect(p.showNextEpisodePopup, isTrue);
    expect(p.nextEpisodeCountdownSeconds, 6);
  });
}
