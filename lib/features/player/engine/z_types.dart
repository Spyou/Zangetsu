import 'package:flutter/foundation.dart';

/// What to play: a link plus the headers/start position that go with it.
/// The link is handed to the engine as it is.
@immutable
class Media {
  const Media(this.uri, {this.httpHeaders, this.start, this.extras});
  final String uri;
  final Map<String, String>? httpHeaders;
  final Duration? start;
  final Map<String, dynamic>? extras;
}

/// One audio, video or subtitle stream in a file. Two tracks are the same when
/// they are the same kind with the same [id] (and, for external ones, the same
/// uri/data flag) - the other fields are only for showing.
@immutable
abstract class _Track {
  const _Track(
    this.id,
    this.title,
    this.language, {
    this.codec,
    this.decoder,
    this.w,
    this.h,
    this.channelscount,
    this.channels,
    this.samplerate,
    this.fps,
    this.bitrate,
    this.audiochannels,
  });
  final String id;
  final String? title;
  final String? language;
  final String? codec;
  final String? decoder;
  final int? w;
  final int? h;
  final int? channelscount;
  final String? channels;
  final int? samplerate;
  final double? fps;
  final int? bitrate;
  final int? audiochannels;

  @override
  String toString() => '$runtimeType($id, $title, $language, codec: $codec)';
}

class VideoTrack extends _Track {
  const VideoTrack(
    super.id,
    super.title,
    super.language, {
    super.codec,
    super.decoder,
    super.w,
    super.h,
    super.channelscount,
    super.channels,
    super.samplerate,
    super.fps,
    super.bitrate,
    super.audiochannels,
  });
  factory VideoTrack.no() => const VideoTrack('no', null, null);
  factory VideoTrack.auto() => const VideoTrack('auto', null, null);

  @override
  bool operator ==(Object other) => other is VideoTrack && id == other.id;
  @override
  int get hashCode => 0x1 ^ id.hashCode;
}

class AudioTrack extends _Track {
  const AudioTrack(
    super.id,
    super.title,
    super.language, {
    super.codec,
    super.decoder,
    super.w,
    super.h,
    super.channelscount,
    super.channels,
    super.samplerate,
    super.fps,
    super.bitrate,
    super.audiochannels,
    this.uri = false,
  });
  factory AudioTrack.no() => const AudioTrack('no', null, null);
  factory AudioTrack.auto() => const AudioTrack('auto', null, null);

  /// An audio file to load alongside the video.
  factory AudioTrack.uri(String uri, {String? title, String? language}) =>
      AudioTrack(uri, title, language, uri: true);

  final bool uri;

  @override
  bool operator ==(Object other) =>
      other is AudioTrack && id == other.id && uri == other.uri;
  @override
  int get hashCode => 0x2 ^ id.hashCode ^ uri.hashCode;
}

class SubtitleTrack extends _Track {
  const SubtitleTrack(
    super.id,
    super.title,
    super.language, {
    super.codec,
    super.decoder,
    super.w,
    super.h,
    super.channelscount,
    super.channels,
    super.samplerate,
    super.fps,
    super.bitrate,
    super.audiochannels,
    this.uri = false,
    this.data = false,
  });
  factory SubtitleTrack.no() => const SubtitleTrack('no', null, null);
  factory SubtitleTrack.auto() => const SubtitleTrack('auto', null, null);

  /// A subtitle file to load (a link).
  factory SubtitleTrack.uri(String uri, {String? title, String? language}) =>
      SubtitleTrack(uri, title, language, uri: true);

  /// A subtitle given as its text.
  factory SubtitleTrack.data(String data, {String? title, String? language}) =>
      SubtitleTrack(data, title, language, data: true);

  final bool uri;
  final bool data;

  @override
  bool operator ==(Object other) =>
      other is SubtitleTrack &&
      id == other.id &&
      uri == other.uri &&
      data == other.data;
  @override
  int get hashCode => 0x3 ^ id.hashCode ^ uri.hashCode ^ data.hashCode;
}

/// The streams that are playing now.
@immutable
class Track {
  const Track({
    this.video = const VideoTrack('auto', null, null),
    this.audio = const AudioTrack('auto', null, null),
    this.subtitle = const SubtitleTrack('auto', null, null),
  });
  final VideoTrack video;
  final AudioTrack audio;
  final SubtitleTrack subtitle;

  Track copyWith({
    VideoTrack? video,
    AudioTrack? audio,
    SubtitleTrack? subtitle,
  }) => Track(
    video: video ?? this.video,
    audio: audio ?? this.audio,
    subtitle: subtitle ?? this.subtitle,
  );

  @override
  bool operator ==(Object other) =>
      other is Track &&
      video == other.video &&
      audio == other.audio &&
      subtitle == other.subtitle;
  @override
  int get hashCode => Object.hash(video, audio, subtitle);
}

/// Every stream in the file. Starts with the "auto" and "no" choices.
@immutable
class Tracks {
  const Tracks({
    this.video = const [
      VideoTrack('auto', null, null),
      VideoTrack('no', null, null),
    ],
    this.audio = const [
      AudioTrack('auto', null, null),
      AudioTrack('no', null, null),
    ],
    this.subtitle = const [
      SubtitleTrack('auto', null, null),
      SubtitleTrack('no', null, null),
    ],
  });
  final List<VideoTrack> video;
  final List<AudioTrack> audio;
  final List<SubtitleTrack> subtitle;

  @override
  bool operator ==(Object other) =>
      other is Tracks &&
      listEquals(video, other.video) &&
      listEquals(audio, other.audio) &&
      listEquals(subtitle, other.subtitle);
  @override
  int get hashCode => Object.hash(
    Object.hashAll(video),
    Object.hashAll(audio),
    Object.hashAll(subtitle),
  );
}

/// A snapshot of the player.
@immutable
class PlayerState {
  const PlayerState({
    this.playing = false,
    this.completed = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.volume = 100.0,
    this.rate = 1.0,
    this.buffering = false,
    this.buffer = Duration.zero,
    this.track = const Track(),
    this.tracks = const Tracks(),
    this.width,
    this.height,
    this.subtitle = const ['', ''],
  });
  final bool playing;
  final bool completed;
  final Duration position;
  final Duration duration;
  final double volume;
  final double rate;
  final bool buffering;
  final Duration buffer;
  final Track track;
  final Tracks tracks;
  final int? width;
  final int? height;
  final List<String> subtitle;

  // width/height may be set back to null, so they go through a sentinel.
  static const Object _keep = Object();

  PlayerState copyWith({
    bool? playing,
    bool? completed,
    Duration? position,
    Duration? duration,
    double? volume,
    double? rate,
    bool? buffering,
    Duration? buffer,
    Track? track,
    Tracks? tracks,
    Object? width = _keep,
    Object? height = _keep,
    List<String>? subtitle,
  }) => PlayerState(
    playing: playing ?? this.playing,
    completed: completed ?? this.completed,
    position: position ?? this.position,
    duration: duration ?? this.duration,
    volume: volume ?? this.volume,
    rate: rate ?? this.rate,
    buffering: buffering ?? this.buffering,
    buffer: buffer ?? this.buffer,
    track: track ?? this.track,
    tracks: tracks ?? this.tracks,
    width: identical(width, _keep) ? this.width : width as int?,
    height: identical(height, _keep) ? this.height : height as int?,
    subtitle: subtitle ?? this.subtitle,
  );
}

/// The same values as [PlayerState], as streams.
class PlayerStream {
  const PlayerStream({
    required this.playing,
    required this.completed,
    required this.position,
    required this.duration,
    required this.volume,
    required this.rate,
    required this.buffering,
    required this.buffer,
    required this.track,
    required this.tracks,
    required this.width,
    required this.height,
    required this.subtitle,
    required this.error,
  });
  final Stream<bool> playing;
  final Stream<bool> completed;
  final Stream<Duration> position;
  final Stream<Duration> duration;
  final Stream<double> volume;
  final Stream<double> rate;
  final Stream<bool> buffering;
  final Stream<Duration> buffer;
  final Stream<Track> track;
  final Stream<Tracks> tracks;
  final Stream<int?> width;
  final Stream<int?> height;
  final Stream<List<String>> subtitle;
  final Stream<String> error;
}
