import 'spyou_z_player.dart';
import 'z_player.dart';

/// The one place that decides which engine a player uses: the spyou_mpv plugin
/// (Android and iOS). [audioOnly] skips the video output (TTS). [libass] draws
/// styled subtitles inside mpv instead of the app's own overlay.
ZPlayer createZPlayer({bool libass = false, bool audioOnly = false}) =>
    SpyouZPlayer(libass: libass, audioOnly: audioOnly);
