import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/features/player/phone_playback_launch.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('seekbar_style_pref');
    Hive.init(dir.path);
  });

  tearDown(() async {
    await Hive.close();
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  test('seekbarStyle defaults to normal and safely falls back when closed', () async {
    expect(PlaybackPrefs().seekbarStyle, PlaybackPrefs.seekbarStyleNormal);

    await PlaybackPrefs.init();
    expect(PlaybackPrefs().seekbarStyle, PlaybackPrefs.seekbarStyleNormal);
  });

  test('seekbarStyle round-trips wavy and normal and normalizes legacy', () async {
    await PlaybackPrefs.init();
    final prefs = PlaybackPrefs();

    await prefs.setSeekbarStyle(PlaybackPrefs.seekbarStyleNormal);
    expect(PlaybackPrefs().seekbarStyle, PlaybackPrefs.seekbarStyleNormal);

    await prefs.setSeekbarStyle(PlaybackPrefs.seekbarStyleWavy);
    expect(PlaybackPrefs().seekbarStyle, PlaybackPrefs.seekbarStyleWavy);

    // Legacy 'default' token normalizes to 'normal'; bogus falls back to 'normal'.
    expect(
      PlaybackPrefs.normalizeSeekbarStyle('default'),
      PlaybackPrefs.seekbarStyleNormal,
    );
    expect(
      PlaybackPrefs.normalizeSeekbarStyle('bogus'),
      PlaybackPrefs.seekbarStyleNormal,
    );
  });

  test('phonePlayerArgs forwards seekbarStyle with normal default', () {
    final defaultArgs = phonePlayerArgs(
      title: 'Show',
      episodeLabel: 'Ep 1',
      episodeLabels: const ['Ep 1'],
      startIndex: 0,
      accentColor: 0xFFFF4D57,
      softwareDecoding: false,
      defaultSpeed: 1.0,
      bufferParams: const {},
      subtitleScale: 1.0,
      subtitleFgColor: 0xFFFFFFFF,
      subtitleBgColor: 0x00000000,
      subtitleEdgeColor: 0xFF000000,
      subtitlePreference: '',
      autoResume: true,
      keepScreenOn: true,
      autoplayNext: true,
      seekSeconds: 10,
    );
    expect(defaultArgs['seekbarStyle'], PlaybackPrefs.seekbarStyleNormal);
    expect(defaultArgs['playerUiStyle'], 'classic');
    expect(defaultArgs['playerGlassBlur'], 'auto');
    expect(defaultArgs.containsKey('glassTitleLogo'), isFalse);

    final normalArgs = phonePlayerArgs(
      title: 'Show',
      episodeLabel: 'Ep 1',
      episodeLabels: const ['Ep 1'],
      startIndex: 0,
      accentColor: 0xFFFF4D57,
      softwareDecoding: false,
      defaultSpeed: 1.0,
      bufferParams: const {},
      subtitleScale: 1.0,
      subtitleFgColor: 0xFFFFFFFF,
      subtitleBgColor: 0x00000000,
      subtitleEdgeColor: 0xFF000000,
      subtitlePreference: '',
      autoResume: true,
      keepScreenOn: true,
      autoplayNext: true,
      seekSeconds: 10,
      seekbarStyle: PlaybackPrefs.seekbarStyleNormal,
      playerUiStyle: 'glass_dock',
      playerGlassBlur: 'live',
      glassTitleLogo: true,
      glassEpisodeLabels: const ['S1 E1 • Pilot'],
      cover: 'https://example.org/cover.jpg',
      loadingLogo: 'https://example.org/title.png',
      coverHeaders: const {'Referer': 'https://example.org/'},
    );
    expect(normalArgs['seekbarStyle'], PlaybackPrefs.seekbarStyleNormal);
    expect(normalArgs['playerUiStyle'], 'glass_dock');
    expect(normalArgs['playerGlassBlur'], 'live');
    expect(normalArgs['glassEpisodeLabels'], ['S1 E1 • Pilot']);
    expect(normalArgs['glassLogoHeaders'], {'Referer': 'https://example.org/'});
  });
}
