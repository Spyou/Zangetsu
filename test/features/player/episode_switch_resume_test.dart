import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/playback/title_prefs.dart';
import 'package:watch_app/features/player/engine/z_player.dart';
import 'package:watch_app/features/player/engine/z_types.dart' as mk;
import 'package:watch_app/features/player/mpv_player_pool.dart';
import 'package:watch_app/features/player/player_controller.dart';

class _Player extends Fake implements ZPlayer {
  @override
  void applyVideoConfig(ZVideoConfig Function() config) {}
  @override
  ZMpv? get mpv => null;

  final position = StreamController<Duration>.broadcast();
  final opens = StreamController<String>.broadcast();
  @override
  mk.PlayerState get state => const mk.PlayerState();
  @override
  late final stream = mk.PlayerStream(
    playing: const Stream.empty(),
    completed: const Stream.empty(),
    position: position.stream,
    duration: const Stream.empty(),
    volume: const Stream.empty(),
    rate: const Stream.empty(),
    buffering: const Stream.empty(),
    buffer: const Stream.empty(),
    track: const Stream.empty(),
    tracks: const Stream.empty(),
    width: const Stream.empty(),
    height: const Stream.empty(),
    subtitle: const Stream.empty(),
    error: const Stream.empty(),
  );
  @override
  Future<void> open(mk.Media media, {bool play = true}) async =>
      opens.add(media.uri);
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<void> setRate(double value) async {}
  @override
  Future<void> setSubtitleTrack(mk.SubtitleTrack track) async {}
  @override
  Future<void> setAudioTrack(mk.AudioTrack track) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late _Player player;
  PlayerCubit? cubit;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('episode_switch_resume');
    Hive.init(dir.path);
    await PlaybackPrefs.init();
    await ResumeStore.init();
    await TitlePrefsStore.init();
    await sl.reset();
    sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
    sl.registerSingleton<TitlePrefsStore>(TitlePrefsStore());
    player = _Player();
    sl.registerSingleton<MpvPlayerPool>(
      MpvPlayerPool(createPlayer: (_) => player),
    );
  });

  tearDown(() async {
    if (cubit != null) {
      await cubit!.close();
      await cubit!.nativeTeardown;
    }
    cubit = null;
    await player.position.close();
    await player.opens.close();
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'the old video still playing while the next episode loads does not become '
    "the next episode's resume point",
    () async {
      final gate = Completer<void>();
      cubit = PlayerCubit(
        sourceId: 'source',
        episodes: const [
          Episode(id: '1', title: 'First', url: 'episode-1'),
          Episode(id: '2', title: 'Second', url: 'episode-2'),
        ],
        resume: ResumeStore(),
        // Episode 2's sources take a while, like a slow server.
        resolveSources: (url) async {
          if (url == 'episode-2') await gate.future;
          return [VideoSource(url: 'https://cdn.test/$url.mp4')];
        },
        dio: Dio(),
      );
      final firstOpen = player.opens.stream.first;
      cubit!.init(0);
      await firstOpen;
      await Future<void>.delayed(Duration.zero);

      // The user taps episode 2 while episode 1 is at 3 minutes.
      unawaited(cubit!.openEpisode(1));
      await cubit!.stream.firstWhere((s) => s.currentIndex == 1);
      // Episode 1 is still playing under the loading screen and keeps reporting.
      player.position.add(const Duration(minutes: 3));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(ResumeStore().get('source', 'source', '2'), isNull);

      // Episode 2 opens, and from then on its own position is saved.
      final secondOpen = player.opens.stream.first;
      gate.complete();
      await secondOpen;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      player.position.add(const Duration(seconds: 30));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        ResumeStore().get('source', 'source', '2')?.position,
        const Duration(seconds: 30),
      );
    },
  );
}
