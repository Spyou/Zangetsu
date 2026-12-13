import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';

void main() {
  test('Glass preferences normalize and persist independently', () async {
    final directory = await Directory.systemTemp.createTemp('glass_prefs');
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Hive.init(directory.path);
    final prefs = PlaybackPrefs();

    expect(prefs.playerUiStyle, 'classic');
    expect(prefs.playerGlassBlur, 'auto');
    await PlaybackPrefs.init();
    expect(prefs.playerUiStyle, 'classic');
    expect(prefs.playerGlassBlur, 'auto');

    final box = Hive.box(PlaybackPrefs.boxName);
    await box.put('playerUiStyle', 42);
    await box.put('playerGlassBlur', false);
    expect(prefs.playerUiStyle, 'classic');
    expect(prefs.playerGlassBlur, 'auto');

    await prefs.setPlayerGlassBlur('live');
    await prefs.setPlayerUiStyle('glass_dock');
    expect(prefs.playerUiStyle, 'glass_dock');
    await prefs.setPlayerUiStyle('invalid');
    expect(prefs.playerUiStyle, 'classic');
    expect(prefs.playerGlassBlur, 'live');
    await prefs.setPlayerGlassBlur('off');
    expect(prefs.playerGlassBlur, 'off');
    await prefs.setPlayerGlassBlur('invalid');
    expect(prefs.playerGlassBlur, 'auto');
  });

  group('Respect display cutout', () {
    late PlaybackPrefs prefs;

    setUp(() async {
      final directory = await Directory.systemTemp.createTemp('notch_prefs');
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      prefs = PlaybackPrefs();
    });

    test('defaults to false before and after opening the box', () async {
      expect(prefs.playerRespectNotch, isFalse);
      await PlaybackPrefs.init();
      expect(prefs.playerRespectNotch, isFalse);
    });

    test('ignores non-bool values', () async {
      await PlaybackPrefs.init();
      final box = Hive.box(PlaybackPrefs.boxName);
      for (final value in ['true', 1, null]) {
        await box.put('playerRespectNotch', value);
        expect(prefs.playerRespectNotch, isFalse);
      }
    });

    test('persists true and false across box reopen', () async {
      await PlaybackPrefs.init();
      for (final value in [true, false]) {
        await prefs.setPlayerRespectNotch(value);
        await Hive.box(PlaybackPrefs.boxName).close();
        await PlaybackPrefs.init();
        expect(Hive.box(PlaybackPrefs.boxName).get('playerRespectNotch'), value);
        expect(prefs.playerRespectNotch, value);
      }
    });
  });
}
