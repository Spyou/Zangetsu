import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart'
    show
        AudioTrack,
        Media,
        PlayerState,
        PlayerStream,
        SubtitleTrack,
        VideoTrack;

/// Raw access to the mpv core behind a player (null when an engine has none).
/// Only the two calls the app makes.
abstract class ZMpv {
  Future<void> setProperty(String name, String value);
  Future<String> getProperty(String name);
}

/// Video output settings that are decided when the player is first shown.
class ZVideoConfig {
  const ZVideoConfig({this.hwdec, this.vo, this.width, this.height});
  final String? hwdec;
  final String? vo;
  final int? width;
  final int? height;
}

/// What the player screen and [PlayerCubit] need from a video engine.
///
/// The shape follows the engine the app already used, so call sites did not
/// change when this was introduced. `media_kit`'s state and stream classes are
/// only used as plain data holders here.
abstract class ZPlayer {
  PlayerState get state;
  PlayerStream get stream;

  /// mpv properties, or null if this engine does not expose them.
  ZMpv? get mpv;

  Future<void> open(Media media, {bool play = true});
  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);

  /// Repeat the current file forever (banner trailers).
  Future<void> setLoop(bool loop);
  Future<void> setVolume(double volume);
  Future<void> setAudioTrack(AudioTrack track);
  Future<void> setSubtitleTrack(SubtitleTrack track);
  Future<void> setVideoTrack(VideoTrack track);
  Future<Uint8List?> screenshot({String? format});
  Future<void> dispose();

  // ---- picture ----------------------------------------------------------

  /// Gives the engine its output settings. [config] is read the first time the
  /// picture is needed, not now, so settings that can change between creating
  /// the player and showing it (Anime4K, TV size cap) are read fresh.
  void applyVideoConfig(ZVideoConfig Function() config);

  /// The video itself. [showEngineSubtitles] is for engines that draw their own
  /// subtitle overlay; the app normally draws subtitles itself.
  Widget buildVideo({required BoxFit fit, bool showEngineSubtitles = false});

  /// Completes when the first frame is on screen.
  Future<void> get firstFrame;

  /// Texture id of the video, where the platform needs it (iOS PiP). Null if unknown.
  int? get textureId;
}
