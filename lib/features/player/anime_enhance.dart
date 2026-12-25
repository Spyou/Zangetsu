import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/di/injector.dart';
import '../../core/logging/app_logger.dart';
import '../../core/platform/app_paths.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/provider_registry.dart';

/// Anime4K on Android: an upscaler and a line sharpener, each on its own
/// switch. The light "S" networks keep up on phones, and the bundled upscaler
/// is patched to aim for at least 1440p, so 1080p video gets it on a 1080p
/// screen too. (iOS still uses [ShaderPresets].)
class AnimeEnhance {
  AnimeEnhance._();

  /// Whether this video is anime. Continue Watching only has a [malId] when one
  /// was found, so a source with nothing but anime counts too. Mixed sources
  /// don't: their films and shows aren't all anime.
  static bool isAnime({int? malId, String? scrobbleTitle, String? sourceId}) {
    if (malId != null || scrobbleTitle != null) return true;
    if (sourceId == null) return false;
    if (sourceId.startsWith('ani:')) return true;
    try {
      if (sourceId.startsWith('cs:')) {
        final p = sl<CloudStreamManager>().get(sourceId);
        return p is CloudStreamProvider && p.animeOnly;
      }
      return sl<ProviderRegistry>().typeOf(sourceId) == 'anime';
    } catch (_) {
      return false; // Not knowing must never stop the video.
    }
  }

  /// Sharpen levels, lightest first.
  static const modes = ['performance', 'balanced', 'quality'];

  /// The shaders to run, in order: clean up, upscale, then the final sharpen.
  static List<String> files({
    required bool upscale,
    required bool sharpen,
    required String mode,
  }) => [
    if (sharpen && mode != 'performance') 'Anime4K_Restore_CNN_S.glsl',
    if (sharpen && mode == 'quality') ...[
      'Anime4K_Darken_HQ.glsl',
      'Anime4K_Thin_HQ.glsl',
    ],
    if (upscale) 'Anime4K_Upscale_CNN_x2_S.glsl',
    if (sharpen) 'Line_Sharpen.glsl',
  ];

  /// The mpv `glsl-shaders` value for the saved switches. Empty when both are
  /// off, or when the video isn't [anime] (the networks are trained on it).
  static Future<String> mpvValue(
    PlaybackPrefs prefs, {
    required bool anime,
  }) async {
    if (!anime) return '';
    final names = files(
      upscale: prefs.animeUpscale,
      sharpen: prefs.animeSharpen,
      mode: prefs.animeSharpenMode,
    );
    if (names.isEmpty) return '';
    try {
      final dir = await writableAppSubdir('shaders/anime');
      final paths = <String>[];
      for (final name in names) {
        // mpv reads files, not app assets. Rewritten when an update changes one.
        final data = await rootBundle.load('assets/anime4k/$name');
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        final file = File('${dir.path}/$name');
        if (!file.existsSync() ||
            !listEquals(await file.readAsBytes(), bytes)) {
          await file.writeAsBytes(bytes, flush: true);
        }
        paths.add(file.path);
      }
      return paths.join(':');
    } catch (e) {
      AppLogger.instance.log('[anime4k] shaders not ready: $e');
      return ''; // Plain video beats no video.
    }
  }
}
