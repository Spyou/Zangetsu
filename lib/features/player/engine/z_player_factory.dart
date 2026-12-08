import 'dart:io' show Platform;

import 'package:media_kit/media_kit.dart';

import 'media_kit_z_player.dart';
import 'spyou_z_player.dart';
import 'z_player.dart';

/// The one place that decides which engine a player uses.
///
/// Android and iOS play through the spyou_mpv plugin. Every other platform keeps media_kit.
/// [audioOnly] skips the video output (TTS). [libass] draws styled subtitles
/// inside mpv instead of the app's own overlay.
ZPlayer createZPlayer({bool libass = false, bool audioOnly = false}) {
  if (Platform.isAndroid || Platform.isIOS)
    return SpyouZPlayer(libass: libass, audioOnly: audioOnly);
  return MediaKitZPlayer(
    Player(
      configuration: PlayerConfiguration(
        libass: libass,
        vo: audioOnly ? 'null' : null,
        libassAndroidFont: 'assets/fonts/NotoSans-Regular.ttf',
        libassAndroidFontName: 'Noto Sans',
      ),
    ),
  );
}
