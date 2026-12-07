import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/metadata/episode_metadata_service.dart';
import 'package:watch_app/core/metadata/metadata_enrichment.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';
import 'package:watch_app/core/playback/source_health_store.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/zmode/anilist_catalogue.dart';
import 'package:watch_app/core/zmode/match_store.dart';
import 'package:watch_app/core/zmode/metadata_repository.dart';
import 'package:watch_app/core/zmode/playback_resolver.dart';
import 'package:watch_app/core/zmode/source_matcher.dart';
import 'package:watch_app/core/zmode/tmdb_catalogue.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:watch_app/core/zmode/zmode_source_prefs.dart';

class _EmptySrc implements SourceRepository {
  _EmptySrc({
    this.nonNuvioSources = const [],
    this.nuvioManager,
    this.onNonNuvioSources,
  });

  final List<({String id, String name})> nonNuvioSources;
  final NuvioManager? nuvioManager;
  final Future<List<VideoSource>> Function(String epUrl, String? sourceId)?
  onNonNuvioSources;
  final List<String> searchedSources = [];

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);

  List<({String id, String name})> get _nuvioEntries {
    final m = nuvioManager;
    if (m == null || !m.globalEnabled) return const [];
    if (m.groupByRepo) {
      return [
        for (final r in m.repos)
          if (m.enabledScrapersForRepo(r.id).isNotEmpty)
            (id: '$nuvioRepoPrefix${r.id}', name: r.name),
      ];
    }
    return [
      for (final s in m.enabledScrapers)
        (id: '$nuvioScraperPrefix${s.uid}', name: s.name),
    ];
  }

  @override
  List<({String id, String name})> get loadedSources => [
    ...nonNuvioSources,
    ..._nuvioEntries,
  ];

  @override
  List<({String id, String name})> get pickableSources => [
    ...nonNuvioSources,
    ..._nuvioEntries,
  ];

  @override
  bool hasSource(String sourceId) {
    if (sourceId == nuvioSourceId) {
      return nuvioManager != null &&
          nuvioManager!.globalEnabled &&
          nuvioManager!.enabledScrapers.isNotEmpty;
    }
    if (sourceId.startsWith(nuvioRepoPrefix)) {
      final repoId = sourceId.substring(nuvioRepoPrefix.length);
      return nuvioManager != null &&
          nuvioManager!.globalEnabled &&
          nuvioManager!.groupByRepo &&
          nuvioManager!.enabledScrapersForRepo(repoId).isNotEmpty;
    }
    if (sourceId.startsWith(nuvioScraperPrefix)) {
      final uid = sourceId.substring(nuvioScraperPrefix.length);
      final s = nuvioManager?.scraperByUid(uid);
      return nuvioManager != null &&
          nuvioManager!.globalEnabled &&
          !nuvioManager!.groupByRepo &&
          s != null &&
          s.enabled;
    }
    return nonNuvioSources.any((s) => s.id == sourceId);
  }

  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => hasSource(sourceId);

  @override
  Future<List<MediaItem>> search(
    String query, {
    String category = 'sub',
    String? sourceId,
  }) async {
    final id = sourceId ?? '';
    searchedSources.add(id);
    if (nonNuvioSources.any((s) => s.id == id)) {
      return [
        MediaItem(
          id: 'show-1',
          title: 'Show Title',
          url: 'https://src.test/$id/show-1',
          type: ProviderType.movie,
          sourceId: id,
        ),
      ];
    }
    return const [];
  }

  @override
  Future<List<Episode>> episodes(
    String url, {
    String category = 'sub',
    String? sourceId,
  }) async => [
    Episode(id: 'ep1', title: 'Episode 1', number: 1, url: '$url/ep1'),
  ];

  @override
  Future<List<VideoSource>> sources(
    String episodeUrl, {
    String? sourceId,
    bool fast = false,
  }) async {
    if (onNonNuvioSources != null) {
      return onNonNuvioSources!(episodeUrl, sourceId);
    }
    return [
      VideoSource(
        url: 'https://cdn.test/${sourceId ?? 'src'}.m3u8',
        quality: '1080p',
      ),
    ];
  }

  @override
  String displayName(String sourceId) {
    if (sourceId == nuvioSourceId) return 'Nuvio Plugins';
    if (sourceId.startsWith(nuvioScraperPrefix)) {
      final uid = sourceId.substring(nuvioScraperPrefix.length);
      return nuvioManager?.scraperByUid(uid)?.name ?? sourceId;
    }
    return nonNuvioSources
            .where((s) => s.id == sourceId)
            .firstOrNull
            ?.name ??
        sourceId;
  }
}

class _FakeNuvioManager extends NuvioManager {
  _FakeNuvioManager({
    List<NuvioScraper>? scrapers,
    List<NuvioRepo>? repos,
    bool globalEnabled = true,
    bool groupByRepo = true,
  }) : _scrapersList =
           scrapers ??
           const [
             NuvioScraper(
               uid: 'r1:s1',
               repoId: 'r1',
               manifestId: 's1',
               name: 'TestScraper',
               scriptUrl: 'https://r.test/s1.js',
               filename: 's1.js',
               supportedTypes: ['movie', 'tv'],
               updatedAtMs: 1,
             ),
           ],
       _reposList =
           repos ??
           const [
             NuvioRepo(
               id: 'r1',
               name: 'RepoOne',
               manifestUrl: 'https://r1.test/manifest.json',
               addedAtMs: 1,
               updatedAtMs: 1,
             ),
           ],
       _global = globalEnabled,
       _groupByRepo = groupByRepo;

  final List<NuvioScraper> _scrapersList;
  final List<NuvioRepo> _reposList;
  bool _global;
  bool _groupByRepo;

  @override
  bool get globalEnabled => _global;

  @override
  bool get groupByRepo => _groupByRepo;

  @override
  Future<void> setGroupByRepo(bool enabled) async {
    _groupByRepo = enabled;
    notifyListeners();
  }

  set globalEnabledOverride(bool v) => _global = v;

  @override
  List<NuvioRepo> get repos => _reposList;

  @override
  NuvioRepo? repoById(String repoId) =>
      _reposList.where((r) => r.id == repoId).firstOrNull;

  @override
  List<NuvioScraper> get scrapers => _scrapersList;

  @override
  List<NuvioScraper> get enabledScrapers =>
      _global ? _scrapersList.where((s) => s.enabled).toList() : const [];

  @override
  List<NuvioScraper> enabledScrapersFor(String mediaType) =>
      enabledScrapers.where((s) => s.supportsMediaType(mediaType)).toList();

  @override
  List<NuvioScraper> enabledScrapersForRepo(String repoId) =>
      enabledScrapers.where((s) => s.repoId == repoId).toList();

  @override
  NuvioScraper? scraperByUid(String uid) =>
      _scrapersList.where((s) => s.uid == uid).firstOrNull;
}

class _StubNuvioProvider extends NuvioProvider {
  _StubNuvioProvider(
    this.onFetch, {
    NuvioManager? manager,
  }) : super(
         manager: manager ?? _FakeNuvioManager(),
         runtime: NuvioRuntime(useBackgroundIsolate: false),
       );

  final Future<List<VideoSource>> Function(
    NuvioTmdbQuery query, {
    CancelToken? cancelToken,
    void Function(List<VideoSource> batch)? onPartialStreams,
    String? specificScraperUid,
    String? specificRepoId,
  })
  onFetch;

  @override
  bool get hasEnabledScrapers => manager.enabledScrapers.isNotEmpty;

  @override
  Future<List<VideoSource>> fetchStreamsForTmdb(
    NuvioTmdbQuery query, {
    CancelToken? cancelToken,
    Duration? perScraperTimeout,
    void Function(List<VideoSource> batch)? onPartialStreams,
    String? specificScraperUid,
    String? specificRepoId,
  }) => onFetch(
    query,
    cancelToken: cancelToken,
    onPartialStreams: onPartialStreams,
    specificScraperUid: specificScraperUid,
    specificRepoId: specificRepoId,
  );
}

class _CrossIdAdapter implements HttpClientAdapter {
  final List<Uri> requests = [];

  @override
  Future<ResponseBody> fetch(RequestOptions options, _, _) async {
    requests.add(options.uri);
    final path = options.uri.path;
    if (options.uri.host == 'api.themoviedb.org' &&
        path.contains('/3/find/tt0137523')) {
      return _json({
        'movie_results': [
          {'id': 550},
        ],
        'tv_results': [],
      });
    }
    if (options.uri.host == 'api.themoviedb.org' &&
        path.contains('/3/find/tt0944947')) {
      return _json({
        'movie_results': [],
        'tv_results': [
          {'id': 1399},
        ],
      });
    }
    if (options.uri.host == 'api.ani.zip') {
      final mal = options.uri.queryParameters['mal_id'];
      final al = options.uri.queryParameters['anilist_id'];
      if (mal == '35760' || al == '99147') {
        return _json({
          'mappings': {'themoviedb_id': 1429, 'type': 'TV'},
          'episodes': {
            '5': {'seasonNumber': 3, 'episodeNumber': 5},
          },
        });
      }
      if (mal == '999999') {
        return _json({
          'mappings': {'mal_id': 999999},
          'episodes': {},
        });
      }
    }
    return _json({});
  }

  ResponseBody _json(Object body) => ResponseBody.fromString(
    jsonEncode(body),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory dir;
  late MatchStore store;
  late ZSourcePrefs prefs;
  late SourceHealthStore health;

  setUp(() async {
    await sl.reset();
    dir = await Directory.systemTemp.createTemp('nuvio-pipeline-');
    Hive.init(dir.path);
    await SourceHealthStore.init();
    health = SourceHealthStore();
    store = await MatchStore.open();
    prefs = await ZSourcePrefs.open();
  });

  tearDown(() async {
    await sl.reset();
    await Hive.close();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  PlaybackResolver buildResolver(
    NuvioProvider nuvio, {
    _EmptySrc? src,
    List<({String id, String name})> Function(ZKind)? candidates,
  }) {
    final repo = src ?? _EmptySrc();
    final candFn = candidates ?? ((_) => repo.pickableSources);
    final matcher = SourceMatcher(
      sources: repo,
      store: store,
      prefs: prefs,
      candidates: candFn,
    );
    final resolver = PlaybackResolver(
      matcher: matcher,
      sources: repo,
      store: store,
      prefs: prefs,
      health: health,
      candidates: candFn,
      nuvioProvider: nuvio,
    );
    resolver.bindTitleLookup(
      (_) async => (title: 'Show Title', alt: null, malId: null),
    );
    return resolver;
  }

  test(
    'resolves TV season/episode coordinates and preserves stream headers',
    () async {
      NuvioTmdbQuery? capturedQuery;
      final nuvio = _StubNuvioProvider((
        query, {
        cancelToken,
        onPartialStreams,
        specificScraperUid,
        specificRepoId,
      }) async {
        capturedQuery = query;
        const batch = [
          VideoSource(
            url: 'https://cdn.test/s2e5.m3u8',
            quality: '1080p',
            headers: {'Referer': 'https://ref.test/', 'User-Agent': 'Zang/1'},
          ),
        ];
        onPartialStreams?.call(batch);
        return batch;
      });

      final resolver = buildResolver(nuvio);
      resolver.bindTmdbLookup(
        (c, ep) async => NuvioTmdbQuery(
          tmdbId: c.id.substring(5),
          mediaType: 'tv',
          season: 2,
          episode: 5,
        ),
      );

      final events = await resolver
          .resolveProgressive('zm://tv/tmdb:1399/ep/15')
          .toList();

      expect(capturedQuery?.tmdbId, '1399');
      expect(capturedQuery?.mediaType, 'tv');
      expect(capturedQuery?.season, 2);
      expect(capturedQuery?.episode, 5);
      expect(events, isNotEmpty);
      expect(events.last.done, isTrue);
      expect(events.last.match.sourceId, nuvioSourceId);
      expect(events.last.streams.single.headers, {
        'Referer': 'https://ref.test/',
        'User-Agent': 'Zang/1',
      });

      final polled = await resolver.polledSources('zm://tv/tmdb:1399/ep/15');
      expect(polled.done, isTrue);
      expect(polled.sources.single.url, 'https://cdn.test/s2e5.m3u8');
    },
  );

  test('does NOT cache empty or failed Nuvio responses', () async {
    var calls = 0;
    final nuvio = _StubNuvioProvider((
      query, {
      cancelToken,
      onPartialStreams,
      specificScraperUid,
      specificRepoId,
    }) async {
      calls++;
      if (calls == 1) return const [];
      const ok = [VideoSource(url: 'https://cdn.test/recovered.mp4')];
      onPartialStreams?.call(ok);
      return ok;
    });

    final resolver = buildResolver(nuvio);

    await expectLater(
      resolver.resolveForPlayback('zm://movie/tmdb:550/ep/1'),
      throwsA(isA<NoSourceMatch>()),
    );
    expect(calls, 1);

    final recovered = await resolver.resolveForPlayback(
      'zm://movie/tmdb:550/ep/1',
    );
    expect(calls, 2);
    expect(recovered.streams.single.url, 'https://cdn.test/recovered.mp4');
  });

  test('abortSweeps cancels in-flight Nuvio CancelToken cleanly', () async {
    final started = Completer<void>();
    CancelToken? capturedToken;
    var cancelledByToken = false;

    final nuvio = _StubNuvioProvider((
      query, {
      cancelToken,
      onPartialStreams,
      specificScraperUid,
      specificRepoId,
    }) async {
      capturedToken = cancelToken;
      cancelToken?.whenCancel.then((_) {
        cancelledByToken = true;
      });
      if (!started.isCompleted) started.complete();
      await Future<void>.delayed(const Duration(seconds: 5));
      return const [];
    });

    final resolver = buildResolver(nuvio);
    final future = resolver.resolveForPlayback('zm://movie/tmdb:550/ep/1');
    await started.future;
    resolver.abortSweeps();

    await expectLater(future, throwsA(isA<PlaybackAborted>()));
    await Future<void>.delayed(Duration.zero);
    expect(capturedToken?.isCancelled, isTrue);
    expect(cancelledByToken, isTrue);
  });

  test('non-Nuvio source selection runs ZERO Nuvio plugins', () async {
    var nuvioCalls = 0;
    final nuvioMgr = _FakeNuvioManager(
      groupByRepo: false,
      scrapers: const [
        NuvioScraper(
          uid: 'r1:vid',
          repoId: 'r1',
          manifestId: 'vid',
          name: 'VidSrc',
          scriptUrl: 'https://r.test/vid.js',
          filename: 'vid.js',
          updatedAtMs: 1,
        ),
        NuvioScraper(
          uid: 'r1:emb',
          repoId: 'r1',
          manifestId: 'emb',
          name: 'AutoEmbed',
          scriptUrl: 'https://r.test/emb.js',
          filename: 'emb.js',
          updatedAtMs: 1,
        ),
      ],
    );
    final nuvio = _StubNuvioProvider((
      query, {
      cancelToken,
      onPartialStreams,
      specificScraperUid,
      specificRepoId,
    }) async {
      nuvioCalls++;
      return const [VideoSource(url: 'https://nuvio.test/stream.m3u8')];
    }, manager: nuvioMgr);

    final src = _EmptySrc(
      nonNuvioSources: const [(id: 'cs:anikoto', name: 'AniKoto')],
      nuvioManager: nuvioMgr,
    );
    const canonical = ZCanonical(ZKind.movie, 'tmdb:550');
    await store.pin(
      canonical,
      const SourceMatch(
        sourceId: 'cs:anikoto',
        showUrl: 'https://src.test/cs:anikoto/show-1',
        showId: 'show-1',
        showTitle: 'Show Title',
        pinned: true,
      ),
    );

    final resolver = buildResolver(nuvio, src: src);
    final events = await resolver
        .resolveProgressive('zm://movie/tmdb:550/ep/1')
        .toList();
    expect(events.last.match.sourceId, 'cs:anikoto');
    expect(nuvioCalls, 0);

    // Also test resolveForPlayback on another title using kind default.
    await prefs.set(ZKind.movie, 'cs:anikoto');
    final direct = await resolver.resolveForPlayback(
      'zm://movie/tmdb:551/ep/1',
    );
    expect(direct.match.sourceId, 'cs:anikoto');
    expect(nuvioCalls, 0);
  });

  test('single Nuvio plugin selection runs ONLY that plugin', () async {
    final invokedUids = <String?>[];
    final nuvioMgr = _FakeNuvioManager(
      groupByRepo: false,
      scrapers: const [
        NuvioScraper(
          uid: 'r1:vid',
          repoId: 'r1',
          manifestId: 'vid',
          name: 'VidSrc',
          scriptUrl: 'https://r.test/vid.js',
          filename: 'vid.js',
          updatedAtMs: 1,
        ),
        NuvioScraper(
          uid: 'r1:emb',
          repoId: 'r1',
          manifestId: 'emb',
          name: 'AutoEmbed',
          scriptUrl: 'https://r.test/emb.js',
          filename: 'emb.js',
          updatedAtMs: 1,
        ),
      ],
    );
    final nuvio = _StubNuvioProvider((
      query, {
      cancelToken,
      onPartialStreams,
      specificScraperUid,
      specificRepoId,
    }) async {
      invokedUids.add(specificScraperUid);
      const batch = [VideoSource(url: 'https://vidsrc.test/only-one.m3u8')];
      onPartialStreams?.call(batch);
      return batch;
    }, manager: nuvioMgr);

    final src = _EmptySrc(
      nonNuvioSources: const [(id: 'cs:anikoto', name: 'AniKoto')],
      nuvioManager: nuvioMgr,
    );
    final matcher = SourceMatcher(
      sources: src,
      store: store,
      prefs: prefs,
      candidates: (_) => src.pickableSources,
    );
    const canonical = ZCanonical(ZKind.movie, 'tmdb:550');
    final pinned = await matcher.pinTitleToSource(
      canonical,
      'nuvio:r1:vid',
      title: 'Fight Club',
    );
    expect(pinned?.sourceId, 'nuvio:r1:vid');
    expect(src.searchedSources, isEmpty);

    final resolver = PlaybackResolver(
      matcher: matcher,
      sources: src,
      store: store,
      prefs: prefs,
      health: health,
      candidates: (_) => src.pickableSources,
      nuvioProvider: nuvio,
    )..bindTitleLookup((_) async => (title: 'Fight Club', alt: null, malId: null));

    final events = await resolver
        .resolveProgressive('zm://movie/tmdb:550/ep/1')
        .toList();
    expect(invokedUids, ['r1:vid']);
    expect(events.last.match.sourceId, 'nuvio:r1:vid');
    expect(events.last.streams.single.url, 'https://vidsrc.test/only-one.m3u8');

    invokedUids.clear();
    final direct = await resolver.resolveForPlayback(
      'zm://movie/tmdb:550/ep/1',
    );
    expect(invokedUids, ['r1:vid']);
    expect(direct.match.sourceId, 'nuvio:r1:vid');
  });

  test('Auto Resolve includes enabled Nuvio plugins in provider wave order', () async {
    final invokedUids = <String?>[];
    final nuvioMgr = _FakeNuvioManager(
      groupByRepo: false,
      scrapers: const [
        NuvioScraper(
          uid: 'r1:vid',
          repoId: 'r1',
          manifestId: 'vid',
          name: 'VidSrc',
          scriptUrl: 'https://r.test/vid.js',
          filename: 'vid.js',
          updatedAtMs: 1,
        ),
        NuvioScraper(
          uid: 'r1:off',
          repoId: 'r1',
          manifestId: 'off',
          name: 'DisabledScraper',
          scriptUrl: 'https://r.test/off.js',
          filename: 'off.js',
          enabled: false,
          updatedAtMs: 1,
        ),
      ],
    );
    final nuvio = _StubNuvioProvider((
      query, {
      cancelToken,
      onPartialStreams,
      specificScraperUid,
      specificRepoId,
    }) async {
      invokedUids.add(specificScraperUid);
      return const [VideoSource(url: 'https://vidsrc.test/auto.m3u8')];
    }, manager: nuvioMgr);

    final src = _EmptySrc(
      nonNuvioSources: const [(id: 'cs:empty', name: 'EmptyCS')],
      nuvioManager: nuvioMgr,
      onNonNuvioSources: (_, _) async => const [],
    );

    final resolver = buildResolver(nuvio, src: src);
    expect(
      src.pickableSources.map((s) => s.id),
      containsAll(['cs:empty', 'nuvio:r1:vid']),
    );
    expect(src.pickableSources.map((s) => s.id), isNot(contains('nuvio:r1:off')));

    final result = await resolver.resolveForPlayback(
      'zm://movie/tmdb:550/ep/1',
    );
    expect(invokedUids, ['r1:vid']);
    expect(result.match.sourceId, 'nuvio:r1:vid');
  });

  test(
    'MetadataRepository.nuvioQueryFor maps IMDb, AniList, and MAL IDs to TMDB and skips unmapped anime cleanly',
    () async {
      final adapter = _CrossIdAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      sl.registerSingleton<MetadataEnrichment>(MetadataEnrichment(dio));
      sl.registerSingleton<EpisodeMetadataService>(EpisodeMetadataService(dio));

      final src = _EmptySrc();
      final matcher = SourceMatcher(
        sources: src,
        store: store,
        prefs: prefs,
        candidates: (_) => const [],
      );
      final repo = MetadataRepository(
        anilist: AniListCatalogue((q, v) async {
          final vars = Map<String, dynamic>.from(v);
          if (vars['id'] == 99147) {
            return {
              'Media': {
                'id': 99147,
                'idMal': 35760,
                'title': {'romaji': 'Shingeki no Kyojin 3', 'english': null},
                'coverImage': {'large': 'c'},
                'episodes': 12,
                'status': 'FINISHED',
                'genres': [],
              },
            };
          }
          if (vars['id'] == 888888) {
            return {
              'Media': {
                'id': 888888,
                'idMal': 999999,
                'title': {'romaji': 'Unmapped OVA', 'english': null},
                'coverImage': {'large': 'c'},
                'episodes': 1,
                'status': 'FINISHED',
                'genres': [],
              },
            };
          }
          return null;
        }),
        tmdb: TmdbCatalogue((p, q) async => {'results': []}),
        sources: src,
        matcher: matcher,
        matchStore: store,
        sourcePrefs: prefs,
        health: health,
        browseKind: () => ZKind.anime,
      );

      final imdbMovie = await repo.nuvioQueryFor(
        const ZCanonical(ZKind.movie, 'tt0137523'),
        1,
      );
      expect(imdbMovie?.tmdbId, '550');
      expect(imdbMovie?.mediaType, 'movie');

      final imdbTv = await repo.nuvioQueryFor(
        const ZCanonical(ZKind.tv, 'imdb:tt0944947'),
        4,
      );
      expect(imdbTv?.tmdbId, '1399');
      expect(imdbTv?.mediaType, 'tv');
      expect(imdbTv?.season, 1);
      expect(imdbTv?.episode, 4);

      final malAnime = await repo.nuvioQueryFor(
        const ZCanonical(ZKind.anime, 'mal:35760'),
        5,
      );
      expect(malAnime?.tmdbId, '1429');
      expect(malAnime?.mediaType, 'tv');
      expect(malAnime?.season, 3);
      expect(malAnime?.episode, 5);

      final alAnime = await repo.nuvioQueryFor(
        const ZCanonical(ZKind.anime, 'al:99147'),
        5,
      );
      expect(alAnime?.tmdbId, '1429');
      expect(alAnime?.mediaType, 'tv');
      expect(alAnime?.season, 3);
      expect(alAnime?.episode, 5);

      final unmapped = await repo.nuvioQueryFor(
        const ZCanonical(ZKind.anime, 'al:888888'),
        1,
      );
      expect(unmapped, isNull);
    },
  );

  test(
    'grouped repo selection runs ONLY enabled plugins from that repo and falls back cleanly on toggle switch',
    () async {
      final repoDir = await Directory.systemTemp.createTemp('nuvio_repo_exec_');
      addTearDown(() async {
        if (await repoDir.exists()) await repoDir.delete(recursive: true);
      });
      final scriptStore = NuvioScriptStore(directoryProvider: () async => repoDir);
      final nuvioMgr = NuvioManager(scriptStore: scriptStore);
      await nuvioMgr.init();

      await Hive.box<Map>(NuvioManager.reposBoxName).putAll({
        'r1': const NuvioRepo(
          id: 'r1',
          name: 'RepoAlpha',
          manifestUrl: 'https://r1.test/manifest.json',
          addedAtMs: 1,
          updatedAtMs: 1,
        ).toMap(),
        'r2': const NuvioRepo(
          id: 'r2',
          name: 'RepoBeta',
          manifestUrl: 'https://r2.test/manifest.json',
          addedAtMs: 1,
          updatedAtMs: 1,
        ).toMap(),
      });
      await Hive.box<Map>(NuvioManager.scrapersBoxName).putAll({
        'r1:s1': const NuvioScraper(
          uid: 'r1:s1',
          repoId: 'r1',
          manifestId: 's1',
          name: 'AlphaOne',
          scriptUrl: 'https://r1.test/s1.js',
          filename: 's1.js',
          supportedTypes: ['movie'],
          enabled: true,
          updatedAtMs: 1,
        ).toMap(),
        'r1:off': const NuvioScraper(
          uid: 'r1:off',
          repoId: 'r1',
          manifestId: 'off',
          name: 'AlphaDisabled',
          scriptUrl: 'https://r1.test/off.js',
          filename: 'off.js',
          supportedTypes: ['movie'],
          enabled: false,
          updatedAtMs: 1,
        ).toMap(),
        'r2:s1': const NuvioScraper(
          uid: 'r2:s1',
          repoId: 'r2',
          manifestId: 's1',
          name: 'BetaLeak',
          scriptUrl: 'https://r2.test/s1.js',
          filename: 's1.js',
          supportedTypes: ['movie'],
          enabled: true,
          updatedAtMs: 1,
        ).toMap(),
      });

      await nuvioMgr.init();
      await nuvioMgr.setGroupByRepo(true);

      final executedLabels = <String>[];
      // Seed cached scripts so no HTTP fetch is needed; track which scraper runs.
      await scriptStore.writeScript(
        'r1:s1',
        'function getStreams() { return [{ name: "CDN1", title: "1080p", url: "https://r1.cdn/1.m3u8" }]; }',
      );
      await scriptStore.writeScript(
        'r1:off',
        'function getStreams() { return [{ name: "Off", url: "https://r1.cdn/off.m3u8" }]; }',
      );
      await scriptStore.writeScript(
        'r2:s1',
        'function getStreams() { return [{ name: "Beta", url: "https://r2.cdn/beta.m3u8" }]; }',
      );

      final stubCalls = <({String? uid, String? repoId})>[];
      final stubNuvio = _StubNuvioProvider((
        query, {
        cancelToken,
        onPartialStreams,
        specificScraperUid,
        specificRepoId,
      }) async {
        stubCalls.add((uid: specificScraperUid, repoId: specificRepoId));
        final targets = nuvioMgr
            .enabledScrapersForRepo(specificRepoId!)
            .where((s) => s.supportsMediaType(query.mediaType));
        final batch = [
          for (final s in targets)
            VideoSource(
              url: 'https://${s.repoId}.cdn/${s.manifestId}.m3u8',
              quality: '1080p',
              label: 'Nuvio · ${s.name}',
            ),
        ];
        executedLabels.addAll(batch.map((e) => e.label!));
        if (batch.isNotEmpty) onPartialStreams?.call(batch);
        return batch;
      }, manager: nuvioMgr);

      final src = _EmptySrc(
        nonNuvioSources: const [(id: 'cs:anikoto', name: 'AniKoto')],
        nuvioManager: nuvioMgr,
      );
      final matcher = SourceMatcher(
        sources: src,
        store: store,
        prefs: prefs,
        candidates: (_) => src.pickableSources,
      );
      const canonical = ZCanonical(ZKind.movie, 'tmdb:550');
      await matcher.pinTitleToSource(
        canonical,
        'nuvio_repo:r1',
        title: 'Fight Club',
      );
      expect(matcher.sourceForTitle(canonical), 'nuvio_repo:r1');

      final resolver = PlaybackResolver(
        matcher: matcher,
        sources: src,
        store: store,
        prefs: prefs,
        health: health,
        candidates: (_) => src.pickableSources,
        nuvioProvider: stubNuvio,
      )..bindTitleLookup((_) async => (title: 'Fight Club', alt: null, malId: null));

      final events = await resolver
          .resolveProgressive('zm://movie/tmdb:550/ep/1')
          .toList();
      expect(stubCalls, [(uid: null, repoId: 'r1')]);
      expect(executedLabels, ['Nuvio · AlphaOne']);
      expect(events.last.streams.single.url, 'https://r1.cdn/s1.m3u8');
      expect(events.last.streams.single.label, 'Nuvio · AlphaOne');

      // Flipping groupByRepo to false while nuvio_repo:r1 was pinned falls back
      // cleanly to Auto Resolve without throwing or serving a stale ID.
      await nuvioMgr.setGroupByRepo(false);
      expect(matcher.sourceForTitle(canonical), isNull);
    },
  );

  test(
    'Anime Mode excludes TMDB Season 0 specials for regular episodes and populates 1..N episodes for Nuvio',
    () async {
      final tmdbSeason0Payload = {
        'mappings': {'themoviedb_id': 95479, 'type': 'TV'},
        'episodes': {
          'S1': {'seasonNumber': 0, 'episodeNumber': 1},
          '0': {'seasonNumber': 0, 'episodeNumber': 2},
          '1': {'seasonNumber': 0, 'episodeNumber': 1},
          '2': {'seasonNumber': 1, 'episodeNumber': 2},
          '3': {'seasonNumber': 1, 'episodeNumber': 3},
        },
      };

      // Regular episode mapping must never return TMDB Season 0.
      final mappedEp1 = EpisodeMetadataService.parseAniZipTmdbMapping(
        tmdbSeason0Payload,
        flatEpisode: 1,
      );
      expect(mappedEp1, isNotNull);
      expect(mappedEp1!.tmdbId, 95479);
      expect(mappedEp1.mediaType, 'tv');
      expect(mappedEp1.season, 1);
      expect(mappedEp1.episode, 1);

      expect(
        EpisodeMetadataService.parseAniZipRegularEpisodeCount(
          tmdbSeason0Payload,
        ),
        3,
      );

      final dio = Dio()
        ..httpClientAdapter = _LambdaHttpAdapter((options) async {
          if (options.uri.host == 'api.ani.zip') {
            return ResponseBody.fromString(
              jsonEncode(tmdbSeason0Payload),
              200,
              headers: {
                Headers.contentTypeHeader: [Headers.jsonContentType],
              },
            );
          }
          return ResponseBody.fromString('{}', 200);
        });
      sl.registerSingleton<MetadataEnrichment>(MetadataEnrichment(dio));
      sl.registerSingleton<EpisodeMetadataService>(EpisodeMetadataService(dio));

      final nuvioMgr = _FakeNuvioManager();
      final nuvioProv = _StubNuvioProvider(
        (_, {cancelToken, onPartialStreams, specificScraperUid, specificRepoId}) async =>
            const [],
        manager: nuvioMgr,
      );
      sl.registerSingleton<NuvioManager>(nuvioMgr);
      sl.registerSingleton<NuvioProvider>(nuvioProv);

      final src = _EmptySrc(nuvioManager: nuvioMgr);
      final matcher = SourceMatcher(
        sources: src,
        store: store,
        prefs: prefs,
        candidates: (_) => src.pickableSources,
      );
      const animeCanonical = ZCanonical(ZKind.anime, 'al:113415');
      await matcher.pinTitleToSource(
        animeCanonical,
        'nuvio_repo:r1',
        title: 'Jujutsu Kaisen',
      );

      final repo = MetadataRepository(
        anilist: AniListCatalogue((q, v) async {
          return {
            'Media': {
              'id': 113415,
              'idMal': 40748,
              'title': {'romaji': 'Jujutsu Kaisen', 'english': null},
              'coverImage': {'large': 'c'},
              // Ongoing / missing episode count so catalogue returns 0 episodes.
              'episodes': null,
              'status': 'RELEASING',
              'genres': [],
            },
          };
        }),
        tmdb: TmdbCatalogue((p, q) async => {'results': []}),
        sources: src,
        matcher: matcher,
        matchStore: store,
        sourcePrefs: prefs,
        health: health,
        browseKind: () => ZKind.anime,
        nuvioProvider: nuvioProv,
      );

      final detail = await repo.detail(ZmodeIds.showUrl(animeCanonical));
      expect(detail.episodes.map((e) => e.id).toList(), ['1', '2', '3']);
      expect(detail.episodes.map((e) => e.url).toList(), [
        'zm://anime/al:113415/ep/1',
        'zm://anime/al:113415/ep/2',
        'zm://anime/al:113415/ep/3',
      ]);

      final ep1Query = await repo.nuvioQueryFor(animeCanonical, 1);
      expect(ep1Query?.tmdbId, '95479');
      expect(ep1Query?.mediaType, 'tv');
      expect(ep1Query?.season, 1);
      expect(ep1Query?.episode, 1);
    },
  );
}

class _LambdaHttpAdapter implements HttpClientAdapter {
  _LambdaHttpAdapter(this._onFetch);
  final Future<ResponseBody> Function(RequestOptions options) _onFetch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) => _onFetch(options);

  @override
  void close({bool force = false}) {}
}
