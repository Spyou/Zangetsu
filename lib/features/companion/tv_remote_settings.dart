import 'dart:async';

import '../../core/di/injector.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/tv_track_helpers.dart';
import '../player/subtitle_font_service.dart';
import 'apple_companion.dart';

/// A Dart TV player (the mpv PlayerScreen) the phone remote can drive.
abstract class TvRemotePlayer {
  /// Player id sent to the phone as `player`; `'mpv'` for PlayerScreen.
  String get kind;

  /// Current playback state with the shared player state keys (title,
  /// position, tracks, sources and so on), without `player` and
  /// `settingsVersion`, which [TvRemotePlayers.state] adds.
  ///
  /// Returns `{'active': false}` before the player is ready.
  Map<String, dynamic> state();

  /// Runs one phone playback command (`toggle`, `seek`, `track`, ...).
  ///
  /// Throws a [StateError] with the shared error text when it cannot run.
  Future<void> command(Map<String, dynamic> command);

  /// Live session values the prefs do not hold: `speed`, `subtitleDelayMs`,
  /// `audioDelayMs` and `sleepMinutes` (0 off, -1 end of episode, n minutes).
  Map<String, dynamic> liveValues();

  /// Applies an already validated setting [value] for [key] to the playing
  /// video.
  ///
  /// Style and skip prefs are already saved by [TvRemoteSettings]; for
  /// `speed`, `styledSubtitles` and `audioNormalize` the player saves them.
  Future<void> applySetting(String key, Object value);
}

/// Registry of the Dart TV player that is open, if any.
class TvRemotePlayers {
  /// The open Dart player, or null when none is open.
  static TvRemotePlayer? current;

  /// Makes [p] the open player and tells the native receiver to forward
  /// playback state and commands to Dart.
  static void register(TvRemotePlayer p) {
    current = p;
    unawaited(
      const CompanionChannel()
          .invokeMethod<void>('receiverDartPlayer', true)
          .catchError((_) {}),
    );
  }

  /// Clears [p] when it is still the open player and tells the native
  /// receiver that no Dart player is open.
  static void unregister(TvRemotePlayer p) {
    if (!identical(current, p)) return;
    current = null;
    unawaited(
      const CompanionChannel()
          .invokeMethod<void>('receiverDartPlayer', false)
          .catchError((_) {}),
    );
  }

  /// Playback state of the open player, with `player` and `settingsVersion`
  /// added while it is active; `{'active': false}` when none is open.
  static Map<String, dynamic> state() {
    final p = current;
    if (p == null) return {'active': false};
    final s = p.state();
    if (s['active'] != true) return s;
    return {...s, 'player': p.kind, 'settingsVersion': TvRemoteSettings.version};
  }

  /// Runs the phone command [c] on the open player and returns the fresh
  /// state with `ok: true`.
  static Future<Map<String, dynamic>> command(Map<String, dynamic> c) async {
    final p = current ?? (throw StateError('Start a video on the TV first'));
    await p.command(c);
    return {...state(), 'ok': true};
  }
}

/// TV-side apply and snapshot of player settings changed from the phone
/// remote. Writes only this TV's PlaybackPrefs.
class TvRemoteSettings {
  /// Settings protocol version, sent as `settingsVersion`; the phone shows
  /// the TV settings gear only for this version.
  static const int version = 1;

  /// Setting keys each TV player supports, in the phone's display order.
  static const Map<String, List<String>> supports = {
    'native': [
      'subtitleScale',
      'subtitlePosition',
      'subtitleFont',
      'subtitleColorHex',
      'subtitleOutlineType',
      'subtitleBgOpacity',
      'speed',
      'skipIntro',
      'megaSkip',
      'megaSkipSeconds',
      'sleepMinutes',
    ],
    'mpv': [
      'subtitleDelayMs',
      'subtitleScale',
      'subtitlePosition',
      'subtitleFont',
      'subtitleColorHex',
      'subtitleOutlineColorHex',
      'subtitleOutlineType',
      'subtitleOutlineWidth',
      'subtitleBgOpacity',
      'styledSubtitles',
      'audioDelayMs',
      'audioNormalize',
      'speed',
      'skipIntro',
      'megaSkip',
      'megaSkipSeconds',
      'sleepMinutes',
    ],
  };

  /// Subtitle outline style ids each TV player can draw.
  static const Map<String, List<String>> outlineTypes = {
    'native': ['none', 'outline', 'shadow', 'raised', 'depressed'],
    'mpv': ['none', 'soft', 'outline', 'bold', 'shadow', 'glow'],
  };

  /// Colour check for the `#RRGGBBAA` wire format.
  static final RegExp _hex = RegExp(r'^#[0-9A-Fa-f]{8}$');

  /// The TV player that is playing and its live values: the native player
  /// first, then the Dart player, else `('none', {})`.
  static Future<(String, Map<String, dynamic>)> _player() async {
    Map<String, dynamic>? live;
    try {
      live = await const CompanionChannel().invokeMapMethod<String, dynamic>(
        'receiverPlayerLive',
      );
    } catch (_) {
      live = null;
    }
    if (live != null) return ('native', live);
    final current = TvRemotePlayers.current;
    if (current != null) return (current.kind, current.liveValues());
    return ('none', <String, dynamic>{});
  }

  /// Current values of every pref-backed setting on this TV.
  static Map<String, dynamic> _prefValues(PlaybackPrefs p) => {
    'subtitleScale': p.subtitleScale,
    'subtitlePosition': p.subtitlePosition,
    'subtitleFont': p.subtitleFont,
    'subtitleColorHex': p.subtitleColorHex,
    'subtitleTextOpacity': p.subtitleTextOpacity,
    'subtitleOutlineColorHex': p.subtitleOutlineColorHex,
    'subtitleOutlineType': p.subtitleOutlineType,
    'subtitleOutlineWidth': p.subtitleOutlineWidth,
    'subtitleBgOpacity': p.subtitleBgOpacity,
    'styledSubtitles': p.styledSubtitles,
    'audioNormalize': p.audioNormalize,
    'skipIntro': p.skipIntro,
    'megaSkip': p.megaSkip,
    'megaSkipSeconds': p.megaSkipSeconds,
    'speed': p.defaultSpeed,
  };

  /// Entries of [source] whose key is in [keys].
  static Map<String, dynamic> _pick(
    Map<String, dynamic> source,
    List<String> keys,
  ) => {
    for (final k in keys)
      if (source.containsKey(k)) k: source[k],
  };

  /// Settings snapshot for the phone: the playing player, the keys it
  /// supports, their current values, the bundled fonts and outline ids.
  ///
  /// Never holds an `active` key, so it cannot overwrite playback state on
  /// the phone.
  static Future<Map<String, dynamic>> snapshot() async {
    final (kind, live) = await _player();
    final keys = supports[kind] ?? const <String>[];
    final values = <String, dynamic>{
      ..._pick(_prefValues(sl<PlaybackPrefs>()), keys),
      ..._pick(live, keys),
    };
    // The shared pref may hold another player's id (default 'soft' is
    // mpv-only); show it as the 'outline' style that player draws instead.
    final outline = values['subtitleOutlineType'];
    final ids = outlineTypes[kind];
    if (outline is String && ids != null && !ids.contains(outline)) {
      values['subtitleOutlineType'] = 'outline';
    }
    return {
      'settingsVersion': version,
      'player': kind,
      'supports': keys,
      'values': values,
      'fonts': kBundledSubtitleFonts,
      'outlineTypes': outlineTypes[kind] ?? const <String>[],
    };
  }

  /// Checks [value] for [key] on the [kind] player, then clamps and coerces
  /// it; throws a [StateError] when the type or value is not allowed.
  static Object _validate(String key, Object? value, String kind) {
    Never invalid() => throw StateError('Invalid value for $key');
    num number() => value is num ? value : invalid();
    bool flag() => value is bool ? value : invalid();
    String color() =>
        value is String && _hex.hasMatch(value) ? value : invalid();
    switch (key) {
      case 'subtitleScale':
        return number().toDouble().clamp(0.25, 5.0);
      case 'subtitlePosition':
        return number().toInt().clamp(0, 100);
      case 'subtitleFont':
        if (value is! String || !kBundledSubtitleFonts.contains(value)) {
          throw StateError('Invalid value for $key');
        }
        return value;
      case 'subtitleColorHex':
      case 'subtitleOutlineColorHex':
        return color();
      case 'subtitleTextOpacity':
        return number().toDouble().clamp(0.1, 1.0);
      case 'subtitleOutlineType':
        if (value is! String ||
            !(outlineTypes[kind] ?? const <String>[]).contains(value)) {
          throw StateError('Invalid value for $key');
        }
        return value;
      case 'subtitleOutlineWidth':
        return number().toDouble().clamp(0.0, 8.0);
      case 'subtitleBgOpacity':
        return number().toDouble().clamp(0.0, 1.0);
      case 'subtitleDelayMs':
      case 'audioDelayMs':
        return number().toInt().clamp(-60000, 60000);
      case 'speed':
        return number().toDouble().clamp(0.25, 4.0);
      case 'megaSkipSeconds':
        return number().toInt().clamp(
          PlaybackPrefs.megaSkipMin,
          PlaybackPrefs.megaSkipMax,
        );
      case 'sleepMinutes':
        final minutes = number().toInt();
        if (minutes < -1) invalid();
        return minutes.clamp(-1, 600);
      case 'styledSubtitles':
      case 'audioNormalize':
      case 'skipIntro':
      case 'megaSkip':
        return flag();
    }
    throw StateError('Invalid value for $key');
  }

  /// Applies the phone's [value] for setting [key] on this TV: saves the
  /// pref, updates the playing player live, and returns the fresh
  /// [snapshot].
  static Future<Map<String, dynamic>> apply(String key, Object? value) async {
    final (kind, _) = await _player();
    if (kind == 'none') throw StateError('Start a video on the TV first.');
    if (!(supports[kind]?.contains(key) ?? false)) {
      throw StateError('This TV player does not support that setting.');
    }
    final v = _validate(key, value, kind);
    final p = sl<PlaybackPrefs>();
    if (key == 'subtitleFont' && v != '') {
      await SubtitleFontService.instance.ensure(v as String);
    }
    switch (key) {
      case 'subtitleScale':
        await p.setSubtitleScale(v as double);
      case 'subtitlePosition':
        await p.setSubtitlePosition(v as int);
      case 'subtitleFont':
        await p.setSubtitleFont(v as String);
      case 'subtitleColorHex':
        await p.setSubtitleColorHex(v as String);
      case 'subtitleTextOpacity':
        await p.setSubtitleTextOpacity(v as double);
      case 'subtitleOutlineColorHex':
        await p.setSubtitleOutlineColorHex(v as String);
      case 'subtitleOutlineType':
        await p.setSubtitleOutlineType(v as String);
      case 'subtitleOutlineWidth':
        await p.setSubtitleOutlineWidth(v as double);
      case 'subtitleBgOpacity':
        await p.setSubtitleBgOpacity(v as double);
      case 'skipIntro':
        await p.setSkipIntro(v as bool);
      case 'megaSkip':
        await p.setMegaSkip(v as bool);
      case 'megaSkipSeconds':
        await p.setMegaSkipSeconds(v as int);
      case 'speed':
        // The mpv player remembers its own speed (per title and global).
        if (kind == 'native') await p.setDefaultSpeed(v as double);
    }
    if (kind == 'mpv') {
      await TvRemotePlayers.current!.applySetting(key, v);
    } else if (kind == 'native' &&
        key != 'skipIntro' &&
        key != 'megaSkip' &&
        key != 'megaSkipSeconds') {
      // Skip prefs reach the native player through remoteSkipChanges.
      await const CompanionChannel().invokeMethod<void>(
        'receiverPlayerSettings',
        {
          key: v,
          if (key == 'subtitleOutlineType')
            'subtitleEdgeType': tvEdgeTypeFromOutlinePref(v as String),
        },
      );
    }
    return snapshot();
  }
}
