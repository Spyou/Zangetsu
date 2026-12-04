import 'package:flutter/services.dart';

import '../models/video_source.dart';
import 'playback_prefs.dart';
import 'playback_prefetch_service.dart';

/// Forwards 2–5s / 4–10s pre-cache requests to Android's [PhonePlaybackCache]
/// over `zangetsu/phone_player`. Safe no-op when no native handler is attached
/// (e.g. unit tests or non-Android platforms).
class ExoPlayerPrecacheBackend implements StreamPrecacheBackend {
  ExoPlayerPrecacheBackend({
    required PlaybackPrefs prefs,
    MethodChannel channel = const MethodChannel('zangetsu/phone_player'),
  }) : _prefs = prefs,
       _channel = channel;

  final PlaybackPrefs _prefs;
  final MethodChannel _channel;

  @override
  Future<void> precache({
    required PrecacheSlot slot,
    required VideoSource source,
    required int targetSeconds,
    required int maxBytes,
  }) async {
    try {
      await _channel.invokeMethod<bool>('precacheStream', {
        'slot': slot.name,
        'url': source.url,
        'headers': source.headers ?? const <String, String>{},
        'mimeType': _mimeFor(source),
        'targetSeconds': targetSeconds,
        'maxBytes': maxBytes,
        'diskCacheEnabled': _prefs.phoneDiskCacheEnabled,
        'diskCacheGb': _prefs.phoneDiskCacheGb,
      });
    } catch (_) {
      // Pre-caching is strictly best-effort and must never surface errors.
    }
  }

  @override
  Future<void> cancel(PrecacheSlot slot) async {
    try {
      await _channel.invokeMethod<bool>('cancelPrecache', {'slot': slot.name});
    } catch (_) {}
  }

  @override
  Future<void> cancelAll() async {
    try {
      await _channel.invokeMethod<bool>('cancelPrecache', {'slot': 'all'});
    } catch (_) {}
  }

  static String? _mimeFor(VideoSource source) {
    final u = source.url.toLowerCase();
    if (source.container == SourceContainer.hls || u.contains('.m3u8')) {
      return 'application/x-mpegURL';
    }
    if (u.contains('.mpd')) return 'application/dash+xml';
    if (u.contains('.mp4')) return 'video/mp4';
    return null;
  }
}
