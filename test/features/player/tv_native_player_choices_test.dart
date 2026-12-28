import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/playback/subtitle_download_service.dart';
import 'package:watch_app/core/playback/title_prefs.dart';
import 'package:watch_app/core/playback/watch_history.dart';
import 'package:watch_app/core/privacy/incognito_mode.dart';
import 'package:watch_app/core/supabase/supabase_service.dart';
import 'package:watch_app/core/tracker/tracker.dart';
import 'package:watch_app/core/tracker/tracker_hub.dart';
import 'package:watch_app/features/player/tv_native_player.dart';

/// What the TV player starts a show with, and what it saves from a pick.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('zangetsu/tv_player');
  const show = 'https://show';
  late Directory directory;
  late Completer<Map<String, dynamic>> closed;
  late Map<String, dynamic> launched;
  late _Hub hub;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tv-choices-test');
    Hive.init(directory.path);
    await PlaybackPrefs.init();
    await TitlePrefsStore.init();
    await WatchHistory.init();
    sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
    sl.registerSingleton<TitlePrefsStore>(TitlePrefsStore());
    sl.registerSingleton<WatchHistory>(
      WatchHistory(SupabaseService(), () => null),
    );
    hub = _Hub();
    sl.registerSingleton<TrackerHub>(hub);
    closed = Completer();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) {
      if (call.method != 'launch') return Future.value();
      launched = Map<String, dynamic>.from(call.arguments as Map);
      return closed.future;
    });
  });

  tearDown(() async {
    if (!closed.isCompleted) closed.complete({'launched': true});
    await Future<void>.delayed(Duration.zero);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await sl.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> play({List<Subtitle> subtitles = const [], int? tmdbId}) async {
    unawaited(
      TvNativePlayer.play(
        sourceId: 'src',
        episodes: const [
          Episode(id: '1', title: 'A', url: 'u/1', number: 11, season: 2),
          Episode(id: '2', title: 'B', url: 'u/2', number: 12, season: 2),
        ],
        startIndex: 0,
        resume: _Resume(),
        resolveSources: (_) async => [
          VideoSource(url: 'https://h/a', subtitles: subtitles),
        ],
        showUrl: show,
        showTitle: 'Show',
        tmdbId: tmdbId,
        tmdbIsTv: true,
      ),
    );
    await pumpEventQueue();
  }

  Future<dynamic> native(String method, Map<String, dynamic> args) =>
      TvNativePlayer.debugHandleNativeCall(MethodCall(method, args));

  test('starts from Settings when the show has nothing saved', () async {
    final prefs = sl<PlaybackPrefs>();
    await prefs.setSubtitlePreference('off');
    await prefs.setDefaultQuality('720p');
    await play();
    expect(launched['subtitlePreference'], 'off');
    expect(launched['preferredQuality'], 720);
    expect(launched['audioPreference'], '');
    expect(launched['autoTranslateTo'], '');
  });

  test('follows the autoplay setting', () async {
    await play();
    expect(launched['autoplayNext'], isTrue);
    closed.complete({'launched': true});
    await pumpEventQueue();
    closed = Completer();

    await sl<PlaybackPrefs>().setAutoplayNext(false);
    await play();
    expect(launched['autoplayNext'], isFalse);
  });

  test('picks made in the player come back on the next launch', () async {
    await play();
    await native('rememberSubtitle', {'choice': 'es'});
    await native('rememberAudio', {'choice': 'ja|stereo'});
    await native('rememberQuality', {'quality': 480});
    closed.complete({'launched': true});
    await pumpEventQueue();
    closed = Completer();

    await play();
    expect(launched['subtitlePreference'], 'es');
    expect(launched['audioPreference'], 'ja|stereo');
    expect(launched['preferredQuality'], 480);
  });

  test('picks made in incognito are not saved', () async {
    IncognitoMode.notifier.value = true;
    addTearDown(() => IncognitoMode.notifier.value = false);
    await play();
    await native('rememberSubtitle', {'choice': 'es'});
    await native('rememberAudio', {'choice': 'ja|stereo'});
    await native('rememberQuality', {'quality': 480});
    final saved = sl<TitlePrefsStore>();
    expect(saved.subtitleChoice('src', show), isNull);
    expect(saved.audioTrack('src', show), isNull);
    expect(saved.quality('src', show), isNull);
  });

  test('a slow subtitle lookup does not hold up the episode', () async {
    await sl<PlaybackPrefs>().setSubtitlePreference('en');
    final lookup = _Lookup();
    final before = TvNativePlayer.subtitleDownloads;
    TvNativePlayer.subtitleDownloads = lookup;
    addTearDown(() => TvNativePlayer.subtitleDownloads = before);
    await play();

    // Starts without it, and the player can still ask for it.
    final reply = await native('resolveEpisode', {'index': 0, 'opening': true});
    expect((reply as Map)['url'], 'https://h/a');
    expect(reply['subtitles'], isEmpty);
    lookup.answer.complete([(lang: 'eng', url: 'https://s/1')]);
    final found = await native('findSubtitle', {'index': 0});
    expect((found as Map)['url'], 'https://s/1');

    // The other servers carry it too, from the same single lookup.
    final servers = await native('sourcesFor', {'index': 0}) as List;
    expect(((servers.single as Map)['subtitles'] as List), hasLength(1));
    expect(lookup.calls, 1);
  });

  test('the translate language is sent only while the setting is on', () async {
    final prefs = sl<PlaybackPrefs>();
    await prefs.setTranslateSubtitleTo('hi');
    await prefs.setAutoTranslateSubtitles(true);
    await play();
    expect(launched['autoTranslateTo'], 'hi');
  });

  test('subtitles keep their type and default mark', () async {
    await play(
      subtitles: const [
        Subtitle(
          url: 'https://h/s',
          lang: 'en',
          format: 'ass',
          isDefault: true,
        ),
      ],
    );
    final reply = await native('resolveEpisode', {'index': 0, 'opening': true});
    final sub = ((reply as Map)['subtitles'] as List).single as Map;
    expect(sub['format'], 'ass');
    expect(sub['isDefault'], isTrue);
  });

  test('an episode played to its end counts without a known length', () async {
    await play(tmdbId: 7);
    await native('saveProgress', {
      'index': 1,
      'positionMs': 0,
      'durationMs': 0,
      'playing': false,
      'completed': true,
    });
    // Season 2, second episode there; the source's own number stays 12.
    expect(hub.scrobbles, [(12, 2, 2)]);
  });
}

class _Hub extends TrackerHub {
  _Hub() : super(const []);

  final scrobbles = <(int, int?, int?)>[];

  @override
  Future<void> scrobble({
    int? malId,
    String? title,
    int? tmdbId,
    bool tmdbIsTv = false,
    String? imdbId,
    required int episode,
    int? season,
    int? seasonEpisode,
    MediaKind kind = MediaKind.anime,
    bool novel = false,
    bool auto = true,
    bool simklLive = false,
  }) async => scrobbles.add((episode, season, seasonEpisode));
}

class _Resume implements ResumeStore {
  @override
  Future<void> save(
    String sourceId,
    String showId,
    String episodeId,
    Duration position,
    Duration duration,
  ) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Lookup extends SubtitleDownloadService {
  final answer = Completer<List<({String lang, String url})>>();
  int calls = 0;

  @override
  Future<List<({String lang, String url})>> find({
    String? imdbId,
    int? tmdbId,
    bool isTv = false,
    int? season,
    int? episode,
    String? title,
    int? year,
    required String iso2,
    String iso1 = '',
  }) {
    calls++;
    return answer.future;
  }
}
