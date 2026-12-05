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
    expect(p.precachePrefetchedLink, isFalse);
    expect(p.cacheNextEpisodeEarly, isFalse);
  });

  test('toggles are off before the box is open', () {
    final p = PlaybackPrefs();
    expect(p.precachePrefetchedLink, isFalse);
    expect(p.cacheNextEpisodeEarly, isFalse);
  });

  test('toggles persist', () async {
    await PlaybackPrefs.init();
    final p = PlaybackPrefs();
    await p.setPrecachePrefetchedLink(true);
    final q = PlaybackPrefs();
    expect(q.precachePrefetchedLink, isTrue);
    expect(q.cacheNextEpisodeEarly, isFalse);
  });
}
