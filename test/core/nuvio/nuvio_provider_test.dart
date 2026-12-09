import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';

const stream = NuvioStream(url: 'https://video.test/one.m3u8', title: 'Link');
const other = NuvioStream(url: 'https://video.test/two.mp4', title: 'Other');

class _Manager extends NuvioManager {
  _Manager() : super(dio: Dio());

  List<String> ids = ['one', 'two'];

  @override
  List<NuvioScraper> enabledScrapersFor(String type) => [
    for (final id in ids)
      NuvioScraper(
        uid: id,
        repoUrl: '',
        id: id,
        name: id,
        version: '1',
        filename: '$id.js',
        supportedTypes: const ['movie', 'series'],
        enabled: true,
        manifestEnabled: true,
        hasSettings: true,
      ),
  ];

  @override
  Future<String?> scriptOf(String uid) async => uid;

  @override
  Map<String, dynamic> settingsOf(String uid) => {'uid': uid};
}

class _Runtime extends NuvioRuntime {
  _Runtime() : super(fetch: (_) async => throw StateError('Unexpected fetch'));

  final calls = <String>[];
  Future<List<NuvioStream>> Function(String, CancelToken?) runScript =
      (_, _) async => [stream];

  @override
  Future<List<NuvioStream>> run({
    required String code,
    required String scraperUid,
    required NuvioQuery query,
    List<String> declaredTypes = const [],
    Map<String, dynamic> settings = const {},
    String? tmdbApiKey,
    CancelToken? cancel,
  }) async {
    calls.add(code);
    expect(scraperUid, code);
    expect(settings, {'uid': code});
    expect(declaredTypes, ['movie', 'series']);
    return runScript(code, cancel);
  }
}

void main() {
  late _Manager manager;
  late _Runtime runtime;
  late NuvioProvider provider;

  setUp(() {
    manager = _Manager();
    runtime = _Runtime();
    provider = NuvioProvider(
      manager: manager,
      runtime: runtime,
      tvEpisodes: (id) async {
        expect(id, '42');
        return [
          for (var i = 1; i <= 5; i++)
            Episode(
              id: '$i',
              title: 'Episode $i',
              number: i.toDouble(),
              url: '',
              season: i <= 3 ? 1 : 2,
            ),
        ];
      },
    );
  });

  test('round-trips movie, show and episode refs and rejects junk', () {
    expect(
      NuvioProvider.parseRef(NuvioProvider.movieRef('42')),
      const NuvioQuery(tmdbId: '42', mediaType: 'movie'),
    );
    expect(
      NuvioProvider.parseRef(NuvioProvider.showRef('42')),
      const NuvioQuery(tmdbId: '42', mediaType: 'tv'),
    );
    expect(
      NuvioProvider.parseRef(NuvioProvider.episodeRef('42', 2, 1)),
      const NuvioQuery(tmdbId: '42', mediaType: 'tv', season: 2, episode: 1),
    );
    for (final raw in [
      'junk',
      'https://video.test/42',
      'nuvio://anime/42',
      'nuvio://tv/42/2',
      'nuvio://movie/x',
      'nuvio://tv/42/2/0',
      'nuvio://tv/42?x=1',
    ]) {
      expect(NuvioProvider.parseRef(raw), isNull, reason: raw);
    }
  });

  test('maps flat episode 4 to season 2 episode 1', () async {
    final movie = await provider.getEpisodes(NuvioProvider.movieRef('42'));
    expect(movie.single.number, 1);
    expect(movie.single.url, 'nuvio://movie/42');
    final episodes = await provider.getEpisodes(NuvioProvider.showRef('42'));
    expect(episodes[3].number, 4);
    expect(episodes[3].season, 2);
    expect(episodes[3].url, 'nuvio://tv/42/2/1');
  });

  test(
    'detail of a pinned movie returns its episode list, not an error',
    () async {
      final movie = await provider.getDetail(NuvioProvider.movieRef('42'));
      expect(movie.episodes.single.url, 'nuvio://movie/42');
      final show = await provider.getDetail(NuvioProvider.showRef('42'));
      expect(show.episodes[3].url, 'nuvio://tv/42/2/1');
      await expectLater(
        provider.getDetail('https://video.test/42'),
        throwsUnsupportedError,
      );
    },
  );

  test('merges results and deduplicates by URL and headers', () async {
    const differentHeaders = NuvioStream(
      url: 'https://video.test/one.m3u8',
      title: 'Link',
      headers: {'referer': 'https://video.test'},
    );
    runtime.runScript = (uid, _) async =>
        uid == 'one' ? [stream] : [stream, differentHeaders, other];
    final values = await provider.getVideoSources(NuvioProvider.movieRef('42'));
    expect(values.map((value) => value.url), [
      stream.url,
      stream.url,
      other.url,
    ]);
  });

  test('keeps successful results when a scraper throws', () async {
    runtime.runScript = (uid, _) async {
      if (uid == 'one') throw StateError('Failed');
      return [other];
    };
    expect(
      (await provider.getVideoSources(NuvioProvider.movieRef('42'))).single.url,
      other.url,
    );
  });

  test(
    'fast playback cancels the slow scraper after a nonempty result',
    () async {
      final started = Completer<void>();
      CancelToken? slow;
      runtime.runScript = (uid, cancel) async {
        if (uid == 'one') {
          slow = cancel;
          started.complete();
          return Completer<List<NuvioStream>>().future;
        }
        await started.future;
        return [other];
      };
      final result = await provider
          .getVideoSources(NuvioProvider.movieRef('42'), fast: true)
          .timeout(const Duration(seconds: 1));
      expect(result.single.url, other.url);
      expect(slow?.isCancelled, isTrue);
    },
  );

  test(
    'returns empty without running plugins when no scraper is enabled',
    () async {
      manager.ids = [];
      expect(
        await provider.getVideoSources(NuvioProvider.movieRef('42')),
        isEmpty,
      );
      expect(runtime.calls, isEmpty);
    },
  );

  test('maps playback metadata and subtitles', () {
    final video = nuvioToVideoSource(
      const NuvioStream(
        url: 'https://video.test/one.m3u8?token=AbC',
        title: 'Link',
        quality: '1080p',
        size: '2 GB',
        language: 'English',
        headers: {'Referer': 'https://video.test'},
        subtitles: [
          NuvioSubtitle(
            url: 'https://video.test/en.vtt',
            language: 'en',
            name: 'English',
          ),
        ],
      ),
      scraperName: 'Scraper',
    );
    expect(video.quality, '1080p');
    expect(video.label, 'Scraper • 1080p • 2 GB • English');
    expect(video.container, SourceContainer.hls);
    expect(video.headers, {'Referer': 'https://video.test'});
    expect(
      video.subtitles.single,
      const Subtitle(
        url: 'https://video.test/en.vtt',
        lang: 'en',
        label: 'English',
        providerName: 'Scraper',
      ),
    );
  });
}
