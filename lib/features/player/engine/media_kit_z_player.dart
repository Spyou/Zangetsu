import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'z_player.dart';

class _KitMpv implements ZMpv {
  _KitMpv(this._p);
  final NativePlayer _p;

  @override
  Future<void> setProperty(String name, String value) =>
      _p.setProperty(name, value);
  @override
  Future<String> getProperty(String name) => _p.getProperty(name);
}

/// The existing media_kit player behind [ZPlayer]. Behaviour is unchanged.
class MediaKitZPlayer implements ZPlayer {
  MediaKitZPlayer(this._p);

  final Player _p;
  ZVideoConfig Function()? _videoConfig;

  @override
  void applyVideoConfig(ZVideoConfig Function() config) =>
      _videoConfig = config;

  late final VideoController _vc = VideoController(
    _p,
    configuration: () {
      final c = _videoConfig?.call() ?? const ZVideoConfig();
      return VideoControllerConfiguration(
        // Hardware decoding pinned on: smoother high-res playback, less heat.
        enableHardwareAcceleration: true,
        hwdec: c.hwdec,
        // Attach the Android surface only once the video size is known, so it
        // is not created then resized on the first frame.
        androidAttachSurfaceAfterVideoParameters: true,
        // SurfaceTexture, not SurfaceProducer: the producer path pins the panel
        // at the UI refresh rate (the "fps lock" regression).
        enableAndroidSurfaceProducer: false,
        vo: c.vo,
        width: c.width,
        height: c.height,
      );
    }(),
  );

  late final _KitMpv? _mpv = _p.platform is NativePlayer
      ? _KitMpv(_p.platform as NativePlayer)
      : null;

  @override
  PlayerState get state => _p.state;
  @override
  PlayerStream get stream => _p.stream;
  @override
  ZMpv? get mpv => _mpv;

  @override
  Future<void> open(Media media, {bool play = true}) =>
      _p.open(media, play: play);
  @override
  Future<void> play() => _p.play();
  @override
  Future<void> pause() => _p.pause();
  @override
  Future<void> playOrPause() => _p.playOrPause();
  @override
  Future<void> stop() => _p.stop();
  @override
  Future<void> seek(Duration position) => _p.seek(position);
  @override
  Future<void> setRate(double rate) => _p.setRate(rate);
  @override
  Future<void> setLoop(bool loop) =>
      _p.setPlaylistMode(loop ? PlaylistMode.single : PlaylistMode.none);
  @override
  Future<void> setVolume(double volume) => _p.setVolume(volume);
  @override
  Future<void> setAudioTrack(AudioTrack track) => _p.setAudioTrack(track);
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) =>
      _p.setSubtitleTrack(track);
  @override
  Future<void> setVideoTrack(VideoTrack track) => _p.setVideoTrack(track);
  @override
  Future<Uint8List?> screenshot({String? format}) =>
      format == null ? _p.screenshot() : _p.screenshot(format: format);
  @override
  Future<void> dispose() => _p.dispose();

  @override
  Widget buildVideo({required BoxFit fit, bool showEngineSubtitles = false}) =>
      Video(
        controller: _vc,
        controls: NoVideoControls,
        fit: fit,
        subtitleViewConfiguration: SubtitleViewConfiguration(
          visible: showEngineSubtitles,
        ),
      );

  @override
  Future<void> get firstFrame => _vc.waitUntilFirstFrameRendered;
  @override
  int? get textureId => _vc.id.value;
}
