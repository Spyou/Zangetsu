import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/features/player/engine/z_types.dart' as mk;
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/playback/title_prefs.dart';
import 'package:watch_app/features/player/mpv_player_pool.dart';
import 'package:watch_app/features/player/engine/z_player.dart';
import 'package:watch_app/features/player/player_controller.dart';

class _Player extends Fake implements ZPlayer {
  @override
  void applyVideoConfig(ZVideoConfig Function() config) {}
  @override
  ZMpv? get mpv => null;

  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

class _Cubit extends PlayerCubit {
  _Cubit(Dio dio)
    : super(
        sourceId: 'cs:AniKoto',
        showUrl: 'show',
        episodes: const [Episode(id: '1', title: 'Episode 4', url: 'ep-4')],
        resume: ResumeStore(),
        resolveSources: (_) async => [],
        dio: dio,
      );

  void seedSources(List<VideoSource> sources, {VideoSource? active}) {
    emit(state.copyWith(sources: sources, active: () => active));
  }
}

const _mediaPlaylist = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:6
#EXTINF:6.0,
seg0.ts
#EXT-X-ENDLIST
''';

const _masterPlaylist = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Japanese",URI="audio.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,AUDIO="a"
1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,AUDIO="a"
720/index.m3u8
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory dir;
  late Dio dio;
  late _Cubit cubit;
  late List<String> requestedUrls;

  setUp(() async {
    await sl.reset();
    dir = await Directory.systemTemp.createTemp('quality_probe');
    Hive.init(dir.path);
    await PlaybackPrefs.init();
    await TitlePrefsStore.init();
    sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
    sl.registerSingleton<TitlePrefsStore>(TitlePrefsStore());
    await sl<PlaybackPrefs>().setDefaultQuality('auto');
    sl.registerSingleton<MpvPlayerPool>(
      MpvPlayerPool(createPlayer: (_) => _Player()),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (_) async => dir.path);

    requestedUrls = <String>[];
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final url = options.uri.toString();
            requestedUrls.add(url);
            final body = url.contains('master.m3u8')
                ? _masterPlaylist
                : _mediaPlaylist;
            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: 200,
                data: body,
              ),
            );
          },
        ),
      );
    cubit = _Cubit(dio);
  });

  tearDown(() async {
    await cubit.close();
    await cubit.nativeTeardown;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'falls through a single-variant media playlist to a real master',
    () async {
      const mediaSource = VideoSource(
        url: 'https://cdn.test/1080/media.m3u8',
        label: 'Vidstream-1 [Sub]',
        container: SourceContainer.hls,
      );
      const masterSource = VideoSource(
        url: 'https://cdn.test/master.m3u8',
        label: 'Vidstream-2 [Sub]',
        container: SourceContainer.hls,
      );

      cubit.seedSources(const [mediaSource, masterSource]);
      await cubit.buildQualityMenuForTest();

      expect(requestedUrls, [
        'https://cdn.test/1080/media.m3u8',
        'https://cdn.test/master.m3u8',
      ]);
      expect(cubit.state.qualities.map((v) => v.quality), ['1080p', '720p']);
      expect(cubit.hlsMasterForTest, masterSource);
    },
  );

  test(
    'prefers active HLS source over earlier single-variant sources',
    () async {
      const mediaSource = VideoSource(
        url: 'https://cdn.test/1080/media.m3u8',
        label: 'Mirror-1',
        container: SourceContainer.hls,
      );
      const activeMaster = VideoSource(
        url: 'https://cdn.test/master.m3u8',
        label: 'Mirror-2',
        container: SourceContainer.hls,
      );

      cubit.seedSources(const [
        mediaSource,
        activeMaster,
      ], active: activeMaster);
      await cubit.buildQualityMenuForTest();

      expect(requestedUrls, ['https://cdn.test/master.m3u8']);
      expect(cubit.state.qualities.map((v) => v.quality), ['1080p', '720p']);
      expect(cubit.hlsMasterForTest, activeMaster);
    },
  );

  test(
    'clears _hlsMaster when every HLS candidate has at most one variant',
    () async {
      const single = VideoSource(
        url: 'https://cdn.test/1080/media.m3u8',
        label: 'SingleOnly',
        container: SourceContainer.hls,
      );
      cubit.seedSources(const [single], active: single);
      await cubit.buildQualityMenuForTest();

      expect(requestedUrls, ['https://cdn.test/1080/media.m3u8']);
      expect(cubit.state.qualities, isEmpty);
      expect(cubit.hlsMasterForTest, isNull);
    },
  );
}
