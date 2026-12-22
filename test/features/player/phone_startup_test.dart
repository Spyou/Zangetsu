import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/filler_service.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/playback/skip_service.dart';
import 'package:watch_app/core/playback/title_prefs.dart';
import 'package:watch_app/core/tracker/simkl_service.dart';
import 'package:watch_app/core/tracker/tracker_hub.dart';
import 'package:watch_app/features/player/phone_playback_launch.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('zangetsu/phone_player');
  late Directory dir;
  late Future<bool> playback;
  late List<String> resolved;
  VideoSource? savedDownload;
  Map<String, dynamic>? launchArgs;

  Future<dynamic> send(String method, Map<String, dynamic> args) {
    final result = Completer<dynamic>();
    messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (data) {
        try {
          result.complete(
            data == null
                ? null
                : const StandardMethodCodec().decodeEnvelope(data),
          );
        } catch (error, stack) {
          result.completeError(error, stack);
        }
      },
    );
    return result.future;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('phone_startup');
    Hive.init(dir.path);
    await PlaybackPrefs.init();
    await ResumeStore.init();
    await TitlePrefsStore.init();
    await sl.reset();
    sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
    sl.registerSingleton<TitlePrefsStore>(TitlePrefsStore());
    await sl<PlaybackPrefs>().setDefaultQuality('1080p');
    resolved = [];
    savedDownload = null;
    final launched = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'launch') {
        launchArgs = Map<String, dynamic>.from(call.arguments as Map);
        if (!launched.isCompleted) launched.complete();
      }
      return true;
    });
    playback = PhoneNativePlayer.play(
      sourceId: 'source',
      episodes: const [
        Episode(id: '1', title: 'First', url: 'https://site/sub/1', number: 1),
        Episode(id: '2', title: 'Second', url: 'https://site/sub/2', number: 2),
      ],
      startIndex: 0,
      resume: ResumeStore(),
      resolveSources: (url) async {
        resolved.add(url);
        return [
          VideoSource(
            url: 'https://high.test/video',
            quality: '1080p',
            kind: AudioKind.dub,
          ),
          VideoSource(
            url: 'https://low.test/video',
            quality: '480p',
            kind: AudioKind.dub,
          ),
        ];
      },
      resolveDownloadedSources: (url) async =>
          url == 'https://site/sub/1' && savedDownload != null
          ? [savedDownload!]
          : null,
      category: 'dub',
      availableCategories: ['sub', 'dub'],
      showUrl: 'https://show/title',
      showTitle: 'Title',
      showDescription: 'Synopsis',
      malId: 21,
      imdbId: 'tt1234567',
    );
    await launched.future;
  });

  tearDown(() async {
    await send('playerClosed', {'index': 0, 'positionMs': 0, 'durationMs': 0});
    await playback;
    messenger.setMockMethodCallHandler(channel, null);
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('the saved quality is sent to the player as a height', () {
    expect(launchArgs!['preferredQuality'], 1080);
    expect(phoneQualityHeight('auto'), 0);
    expect(phoneQualityHeight('highest'), -1);
    expect(phoneQualityHeight('4K'), 2160);
    expect(phoneQualityHeight('nonsense'), 0);
  });

  test('a quality picked in the player is remembered', () async {
    final prefs = sl<PlaybackPrefs>();
    final titles = sl<TitlePrefsStore>();
    final session = launchArgs!['sessionId'];

    await send('rememberQuality', {'sessionId': -1, 'quality': 480});
    expect(prefs.defaultQuality, '1080p');

    await send('rememberQuality', {'sessionId': session, 'quality': 720});
    expect(titles.quality('source', 'https://show/title'), '720p');
    expect(prefs.defaultQuality, '720p');

    await send('rememberQuality', {'sessionId': session, 'quality': 0});
    expect(titles.quality('source', 'https://show/title'), 'auto');
    expect(prefs.defaultQuality, 'auto');
  });

  test('close, quality label and auto translate settings are sent', () {
    expect(launchArgs!['closeConfirmation'], 'direct');
    expect(launchArgs!['showQuality'], isFalse);
    expect(launchArgs!['autoTranslateTo'], '');
  });

  test('swipe settings are sent, and Next is left alone by default', () {
    expect(launchArgs!['gestureControls'], isTrue);
    expect(launchArgs!['swipeSeek'], isTrue);
    expect(launchArgs!.containsKey('nextEpisodes'), isFalse);
  });

  test('Next jumps past filler, but never past everything that is left', () {
    Episode ep(double n, {bool filler = false}) =>
        Episode(id: '$n', title: '', url: 'u$n', number: n, filler: filler);
    final episodes = [ep(1), ep(2), ep(3, filler: true), ep(4), ep(5)];
    expect(phoneNextEpisodes(episodes, {2}, skipFiller: false), isNull);
    expect(phoneNextEpisodes(episodes, {2, 5}, skipFiller: true), [
      3,
      3,
      3,
      4,
      5,
    ]);
  });

  test(
    'with filler skip on, the player and the preload agree on Next',
    () async {
      await send('playerClosed', {
        'index': 0,
        'positionMs': 0,
        'durationMs': 0,
      });
      await playback;
      await sl<PlaybackPrefs>().setAutoSkipFiller(true);
      FillerService.instance.debugSeedCache(21, {2});
      addTearDown(FillerService.instance.debugClearCache);
      launchArgs = null;
      resolved.clear();
      playback = PhoneNativePlayer.play(
        sourceId: 'source',
        episodes: const [
          Episode(id: '1', title: '', url: 'https://site/sub/1', number: 1),
          Episode(id: '2', title: '', url: 'https://site/sub/2', number: 2),
          Episode(id: '3', title: '', url: 'https://site/sub/3', number: 3),
        ],
        startIndex: 0,
        resume: ResumeStore(),
        resolveSources: (url) async {
          resolved.add(url);
          return const [];
        },
        showTitle: 'Title',
        malId: 21,
      );
      for (var i = 0; launchArgs == null && i < 400; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(launchArgs!['nextEpisodes'], [2, 2, 3]);

      await send('preheatNext', {'index': 0});
      await Future<void>.delayed(Duration.zero);
      expect(resolved, contains(endsWith('/3')));
      expect(resolved, isNot(contains(endsWith('/2'))));
    },
  );

  test('sound and speed are remembered for the show only', () async {
    final prefs = sl<PlaybackPrefs>();
    final titles = sl<TitlePrefsStore>();
    final session = launchArgs!['sessionId'];
    const show = 'https://show/title';
    final speedBefore = prefs.defaultSpeed;
    expect(launchArgs!['audioPreference'], '');
    expect(launchArgs!['defaultSpeed'], speedBefore);

    await send('rememberAudio', {'sessionId': -1, 'choice': 'en|'});
    await send('rememberSpeed', {'sessionId': -1, 'speed': 2.0});
    expect(titles.audioTrack('source', show), isNull);
    expect(titles.speed('source', show), isNull);

    await send('rememberAudio', {'sessionId': session, 'choice': 'en|dub'});
    await send('rememberSpeed', {'sessionId': session, 'speed': 1.5});
    expect(titles.audioTrack('source', show), 'en|dub');
    expect(titles.speed('source', show), 1.5);
    expect(prefs.defaultSpeed, speedBefore);

    // Auto forgets the pick.
    await send('rememberAudio', {'sessionId': session, 'choice': ''});
    expect(titles.audioTrack('source', show), isNull);
  });

  test(
    'native segment lookup uses the active session and separate skip settings',
    () async {
      final prefs = sl<PlaybackPrefs>();
      await prefs.setSkipIntro(false);
      await prefs.setAutoSkipRecap(true);
      final dio = Dio();
      addTearDown(dio.close);
      var requests = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            handler.resolve(
              Response(
                requestOptions: options,
                data: options.method == 'POST'
                    ? {
                        'data': {
                          'Media': {'idMal': 21},
                        },
                      }
                    : {
                        'found': true,
                        'results': [
                          {
                            'skipType': 'op',
                            'interval': {'startTime': 20, 'endTime': 80},
                          },
                          {
                            'skipType': 'recap',
                            'interval': {'startTime': 0, 'endTime': 19},
                          },
                        ],
                      },
              ),
            );
          },
        ),
      );
      sl.registerSingleton(SkipService(dio));
      final args = {
        'sessionId': launchArgs!['sessionId'],
        'index': 0,
        'durationMs': 1400000,
      };
      expect(await send('skipsFor', {...args, 'sessionId': -1}), isNull);
      expect(requests, 0);
      expect(await send('skipsFor', args), {
        'manual': false,
        'segments': [
          {'start': 20000, 'end': 80000, 'type': 'op', 'auto': false},
          {'start': 0, 'end': 19000, 'type': 'recap', 'auto': true},
        ],
      });
      expect(requests, 2);
    },
  );

  test('Stremio resume reuses the picked link only for that episode', () async {
    await send('playerClosed', {'index': 0, 'positionMs': 0, 'durationMs': 0});
    await playback;
    final launched = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'launch') {
        launchArgs = Map<String, dynamic>.from(call.arguments as Map);
        launched.complete();
      }
      return true;
    });
    const picked = VideoSource(
      url: 'https://chosen.test/file',
      label: 'Chosen',
      quality: '480p',
    );
    const other = VideoSource(
      url: 'https://other.test/file',
      label: 'Other',
      quality: '1080p',
    );
    playback = PhoneNativePlayer.play(
      sourceId: 'stremio',
      episodes: const [
        Episode(id: 'one', title: 'First', url: 'episode-one'),
        Episode(id: 'two', title: 'Second', url: 'episode-two'),
      ],
      startIndex: 0,
      resume: ResumeStore(),
      initialSource: picked,
      resolveSources: (url) async {
        resolved.add(url);
        return [other, picked];
      },
      showUrl: 'stremio-show',
    );
    await launched.future;
    expect(launchArgs!['stremioSubtitles'], isTrue);
    final session = launchArgs!['sessionId'];
    expect(
      (await send('resolveEpisode', {'index': 0}) as Map)['url'],
      picked.url,
    );
    expect(resolved, isEmpty);
    await send('rememberStremioLink', {
      'sessionId': session,
      'index': 0,
      'url': picked.url,
    });
    expect(
      (await send('resolveEpisode', {'index': 1}) as Map)['url'],
      other.url,
    );
    expect(
      (await send('resolveEpisode', {'index': 0}) as Map)['url'],
      picked.url,
    );
    expect(resolved, ['episode-two', 'episode-one']);
    await send('rememberStremioLink', {
      'sessionId': -1,
      'index': 1,
      'url': picked.url,
    });
    expect(
      sl<TitlePrefsStore>().preferredStremioLink('episode-two', [
        other,
        picked,
      ]),
      isNull,
    );
  });

  test('native initial pick respects the saved quality preference', () async {
    await sl<PlaybackPrefs>().setDefaultQuality('480p');
    final payload = await send('resolveEpisode', {'index': 0}) as Map;
    expect(payload['url'], 'https://low.test/video');
    expect(resolved, ['https://site/dub/1']);
  });

  test('native playback opens a saved download before online lookup', () async {
    final prefs = sl<PlaybackPrefs>();
    await prefs.setAutoDownloadSubtitles(true);
    await prefs.setPreferredSubtitleLanguage('en');
    savedDownload = const VideoSource(url: 'content://downloads/episode.mp4');
    var networkAttempts = 0;
    final payload = await HttpOverrides.runZoned(
      () async => await send('resolveEpisode', {'index': 0}) as Map,
      createHttpClient: (_) {
        networkAttempts++;
        throw const SocketException('Offline');
      },
    );
    expect(payload['url'], savedDownload!.url);
    expect(resolved, isEmpty);
    expect(networkAttempts, 0);
  });

  test(
    'native Simkl tracks live episode switches without first-frame history',
    () async {
      await SimklService.init();
      await Hive.box(
        SimklService.boxName,
      ).putAll({'accessToken': 'test', 'viewerName': 'tester'});
      final requests = <RequestOptions>[];
      final stopped = Completer<void>();
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              requests.add(options);
              handler.resolve(
                Response(requestOptions: options, statusCode: 201),
              );
              if (options.path.endsWith('/stop') &&
                  options.data['episode']['number'] == 2) {
                stopped.complete();
              }
            },
          ),
        );
      final simkl = SimklService(dio);
      sl.registerSingleton<TrackerHub>(TrackerHub([simkl]));
      addTearDown(simkl.dispose);
      final session = launchArgs!['sessionId'];
      Future<dynamic> state(
        int index,
        int position,
        bool playing, {
        int? sessionId,
      }) => send('discordPresence', {
        'sessionId': sessionId ?? session,
        'index': index,
        'positionMs': position,
        'durationMs': 100000,
        'actualPlaying': playing,
        'playing': playing,
      });
      await state(0, 1000, true, sessionId: -1);
      await state(0, 1000, true);
      await send('playbackStarted', {'index': 0});
      await state(0, 30000, false);
      await state(0, 30000, true);
      await state(1, 1000, true);
      await send('playerClosed', {
        'sessionId': session,
        'episodeIndex': 1,
        'positionMs': 2000,
        'durationMs': 100000,
      });
      await stopped.future.timeout(const Duration(seconds: 3));
      expect(requests.map((r) => r.uri.path), [
        '/scrobble/start',
        '/scrobble/pause',
        '/scrobble/start',
        '/scrobble/stop',
        '/scrobble/start',
        '/scrobble/stop',
      ]);
      expect(requests.map((r) => r.data['episode']['number']), [
        1,
        1,
        1,
        1,
        2,
        2,
      ]);
      expect(requests.last.data['progress'], 2);
    },
  );

  test('native title quality wins over global preference', () async {
    await sl<TitlePrefsStore>().setQuality(
      'source',
      'https://show/title',
      '480p',
    );
    final payload = await send('resolveEpisode', {'index': 0}) as Map;
    expect(payload['url'], 'https://low.test/video');
  });

  test(
    'native prefetch waits until near the end and runs once for the cut',
    () async {
      await send('resolveEpisode', {'index': 0});
      await send('playbackStarted', {'index': 0});
      await send('playbackStarted', {'index': 0});
      expect(resolved, ['https://site/dub/1']);
      await send('saveProgress', {
        'index': 0,
        'positionMs': 1000,
        'durationMs': 100000,
      });
      expect(resolved, hasLength(1));
      await send('saveProgress', {
        'index': 0,
        'positionMs': 86000,
        'durationMs': 100000,
      });
      await send('saveProgress', {
        'index': 0,
        'positionMs': 90000,
        'durationMs': 100000,
      });
      expect(resolved, ['https://site/dub/1', 'https://site/dub/2']);
    },
  );

  test('a film launches with isMovie and no episode pill label', () async {
    await send('playerClosed', {'index': 0, 'positionMs': 0, 'durationMs': 0});
    await playback;
    final relaunch = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'launch') {
        launchArgs = Map<String, dynamic>.from(call.arguments as Map);
        relaunch.complete();
      }
      return true;
    });
    final relaunched = PhoneNativePlayer.play(
      sourceId: 'source',
      episodes: const [
        Episode(
          id: '1',
          title: 'Episode 1',
          number: 1,
          url: 'https://site/sub/1',
        ),
      ],
      startIndex: 0,
      resume: ResumeStore(),
      resolveSources: (url) async => const [],
      showTitle: 'Film',
      isMovie: true,
    );
    await relaunch.future;
    expect(launchArgs?['isMovie'], isTrue);
    expect(launchArgs?['episodeLabel'], 'Film');
    await send('playerClosed', {'index': 0, 'positionMs': 0, 'durationMs': 0});
    await relaunched;
  });
}
