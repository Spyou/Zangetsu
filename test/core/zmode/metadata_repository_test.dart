import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:watch_app/features/home/tv_search_input_screen.dart';
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/home_section.dart';
import 'package:watch_app/core/models/media_detail.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/source_health_store.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/zmode/anilist_catalogue.dart';
import 'package:watch_app/core/zmode/mal_catalogue.dart';
import 'package:watch_app/core/provider/cf_solve_needed.dart';
import 'package:watch_app/core/ui/streaming_prefs.dart';
import 'package:watch_app/core/zmode/match_store.dart';
import 'package:watch_app/core/zmode/zmode_source_prefs.dart';
import 'package:watch_app/core/zmode/metadata_repository.dart';
import 'package:watch_app/core/zmode/metadata_filters.dart';
import 'package:watch_app/core/zmode/playback_resolver.dart';
import 'package:watch_app/core/zmode/source_matcher.dart';
import 'package:watch_app/core/zmode/tmdb_catalogue.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';

Map<String, dynamic> _al({int? chapters, int? episodes = 12}) => {
  'id': 1, 'idMal': 100, 'title': {'romaji': 'FMA', 'english': null},
  'coverImage': {'large': 'c'}, 'episodes': episodes, 'chapters': chapters,
  'status': 'FINISHED', 'genres': [], 'description': null, 'seasonYear': 2009,
  'studios': {'nodes': []}, 'nextAiringEpisode': null,
  // Fields the reading path used to drop on the floor — see the copyWith
  // test below.
  'averageScore': 88, 'synonyms': ['Hagane no Renkinjutsushi'],
  'countryOfOrigin': 'JP', 'format': 'MANGA',
};

const _stream = [VideoSource(url: 'https://stream/1')];

MetadataRepository _metaRepo({
  required SourceRepository sources,
  required SourceMatcher matcher,
  required MatchStore store,
  required ZSourcePrefs prefs,
  required ZKind Function() browseKind,
  AniListCatalogue? anilist,
  TmdbCatalogue? tmdb,
  MalCatalogue? mal,
  void Function(String message)? onProviderFallback,
  List<({String id, String name})> Function(ZKind)? candidates,
}) => MetadataRepository(
  anilist:
      anilist ??
      AniListCatalogue((q, v) async {
        if (q.contains('Media(')) {
          return {
            'Media': _al(chapters: browseKind() == ZKind.anime ? null : 5),
          };
        }
        final aliases = RegExp(
          r'(r\d+):',
        ).allMatches(q).map((m) => m.group(1)!);
        return {
          for (final a in aliases)
            a: {
              'media': [_al()],
            },
        };
      }),
  tmdb: tmdb ?? TmdbCatalogue((p, q) async => {'results': []}),
  mal: mal,
  onProviderFallback: onProviderFallback,
  sources: sources,
  matcher: matcher,
  matchStore: store,
  sourcePrefs: prefs,
  health: SourceHealthStore(),
  candidates: candidates ?? ((_) => [(id: 'allanime', name: 'AllAnime')]),
  browseKind: browseKind,
);

/// An installed source that can answer while both metadata services are down.
class _ContingencySource extends _Src {
  int searches = 0;
  @override
  Future<({List<MediaItem> items, SourceOutcome outcome})> searchStatus(
    String query, {
    String category = 'sub',
    String? sourceId,
    String? filtersJson,
    bool cache = false,
    int page = 1,
  }) async {
    searches++;
    return (
      items: [
        MediaItem(
          id: 'naruto',
          title: 'Naruto',
          url: 'https://source.example/naruto',
          sourceId: 'contingency',
          type: ProviderType.anime,
        ),
      ],
      outcome: SourceOutcome.ok,
    );
  }
}

class _Src implements SourceRepository {
  List<VideoSource> streams = _stream;
  final log = <String>[];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  // Named in the row when an episode is past the end of this source's list.
  @override
  String displayName(String sourceId) => sourceId;

  @override
  List<({String id, String name})> get loadedSources => [
    (id: 'allanime', name: 'AllAnime'),
  ];
  @override
  List<({String id, String name})> get pickableSources => loadedSources;
  @override
  bool hasSource(String sourceId) => true;
  @override
  Future<List<MediaItem>> search(
    String q, {
    String category = 'sub',
    String? sourceId,
  }) async {
    // What the real SourceRepository does with an id no provider is loaded
    // for. `zm` is this router's own pseudo id, so asking a provider for it
    // is always a bug — this is the throw that made every Z Mode download
    // fail before the router was wired in.
    if (sourceId != null && sourceId != 'allanime') {
      throw StateError('Provider not loaded: $sourceId');
    }
    return [
      MediaItem(
        id: 'fma',
        title: 'FMA',
        url: 'https://src/fma',
        type: ProviderType.anime,
        sourceId: 'allanime',
      ),
    ];
  }

  @override
  Future<List<Episode>> episodes(
    String url, {
    String category = 'sub',
    String? sourceId,
  }) async {
    log.add('episodes:$url:$category');
    return _eps;
  }

  static const _eps = [
    Episode(id: 'a', title: 'Ep 1', number: 1, url: 'https://src/fma/1'),
    Episode(id: 'b', title: 'Ep 2', number: 2, url: 'https://src/fma/2'),
  ];

  // Detail, not episodes, is what Z Mode asks for now — same request either
  // way (a provider's getEpisodes IS getDetail), and it carries the sub/dub
  // counts the Sub/Dub toggle is built from.
  @override
  Future<MediaDetail> detail(
    String url, {
    String category = 'sub',
    String? sourceId,
    void Function(MediaDetail)? onPartial,
    bool Function()? abandoned,
  }) async {
    log.add('detail:$url:$category');
    return MediaDetail(
      id: 'fma',
      title: 'FMA',
      url: url,
      type: ProviderType.anime,
      sourceId: 'allanime',
      episodes: _eps,
      subCount: 2,
      dubCount: 2,
    );
  }

  @override
  Future<List<VideoSource>> sources(
    String episodeUrl, {
    String? sourceId,
    bool fast = false,
  }) async {
    log.add('sources:$episodeUrl:$sourceId');
    return streams;
  }
}

class _EpSrc implements SourceRepository {
  _EpSrc(this._eps);
  final List<Episode> _eps;
  final List<VideoSource> streams = _stream;
  final log = <String>[];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  // Named in the row when an episode is past the end of this source's list.
  @override
  String displayName(String sourceId) => sourceId;

  @override
  List<({String id, String name})> get loadedSources => [
    (id: 'allanime', name: 'AllAnime'),
  ];
  @override
  List<({String id, String name})> get pickableSources => loadedSources;
  @override
  bool hasSource(String sourceId) => true;
  @override
  Future<List<MediaItem>> search(
    String q, {
    String category = 'sub',
    String? sourceId,
  }) async => [
    MediaItem(
      id: 'fma',
      title: 'FMA',
      url: 'https://src/fma',
      type: ProviderType.anime,
      sourceId: 'allanime',
    ),
  ];
  @override
  Future<List<Episode>> episodes(
    String url, {
    String category = 'sub',
    String? sourceId,
  }) async => _eps;

  @override
  Future<MediaDetail> detail(
    String url, {
    String category = 'sub',
    String? sourceId,
    void Function(MediaDetail)? onPartial,
    bool Function()? abandoned,
  }) async {
    log.add('detail:$url:$category');
    return MediaDetail(
      id: 'fma',
      title: 'FMA',
      url: url,
      type: ProviderType.anime,
      sourceId: 'allanime',
      episodes: _eps,
    );
  }

  @override
  Future<List<VideoSource>> sources(
    String episodeUrl, {
    String? sourceId,
    bool fast = false,
  }) async {
    log.add('sources:$episodeUrl:$sourceId');
    return streams;
  }
}

void main() {
  late Directory dir;
  late _Src src;
  late MetadataRepository repo;
  late MatchStore store;
  late ZSourcePrefs prefs;
  var kind = ZKind.anime;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('metarepo');
    Hive.init(dir.path);
    await SourceHealthStore.init();
    src = _Src();
    store = await MatchStore.open();
    prefs = await ZSourcePrefs.open();
    repo = _metaRepo(
      sources: src,
      store: store,
      prefs: prefs,
      browseKind: () => kind,
      matcher: SourceMatcher(
        sources: src,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
      ),
    );
  });

  // ── Home loading: no duplicate work, and a failure must not stick ────────
  //
  // Both measured in the field on 2026-09-19: a quarter of home loads were
  // duplicates of one already running, and a quarter of the cache HITS were
  // serving zero rows — a home that failed once stayed empty for the session.

  /// A repo whose AniList home query is controlled by [gate] and counted.
  ({MetadataRepository repo, List<int> calls}) gatedRepo(
    Future<void> Function() gate,
    bool Function() returnRows,
  ) {
    final calls = <int>[];
    final r = _metaRepo(
      sources: src,
      store: store,
      prefs: prefs,
      browseKind: () => kind,
      matcher: SourceMatcher(
        sources: src,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
      ),
      anilist: AniListCatalogue((q, v) async {
        final aliases = RegExp(
          r'(r\d+):',
        ).allMatches(q).map((m) => m.group(1)!);
        if (aliases.isEmpty) return {'Media': _al()};
        calls.add(1);
        await gate();
        if (!returnRows()) return <String, dynamic>{}; // no rows -> empty home
        return {
          for (final a in aliases)
            a: {
              'media': [_al()],
            },
        };
      }),
    );
    return (repo: r, calls: calls);
  }

  test('an empty home is NOT cached — the next call retries', () async {
    var ok = false;
    final g = gatedRepo(() async {}, () => ok);

    final first = await g.repo.home();
    expect(first, isEmpty, reason: 'the catalogue gave nothing');

    ok = true; // the network comes back
    final second = await g.repo.home();
    expect(second, isNotEmpty, reason: 'a failed home must not stick');
    expect(
      g.calls.length,
      2,
      reason: 'it must actually retry, not serve empty',
    );
  });

  test('a successful home IS still cached — one fetch, not two', () async {
    final g = gatedRepo(() async {}, () => true);
    final a = await g.repo.home();
    final b = await g.repo.home();
    expect(a, isNotEmpty);
    expect(b, same(a));
    expect(g.calls.length, 1, reason: 'the second read came from the cache');
  });

  test(
    'streaming service search stays on TMDB and checks its provider',
    () async {
      StreamingPrefs.deviceRegion = () => 'IN';
      addTearDown(StreamingPrefs.resetDeviceRegionForTest);
      final calls = <String>[];
      final tmdb = TmdbCatalogue((path, params) async {
        calls.add(path);
        return switch (path) {
          '/search/multi' => {
            'results': [
              {'id': 11, 'media_type': 'movie', 'title': 'The Office'},
            ],
          },
          '/movie/11/watch/providers' => {
            'results': {
              'IN': {
                'flatrate': [
                  {'provider_id': 8},
                ],
              },
            },
          },
          _ => null,
        };
      });
      final r = _metaRepo(
        sources: src,
        store: store,
        prefs: prefs,
        browseKind: () => ZKind.anime,
        matcher: SourceMatcher(
          sources: src,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
        ),
        tmdb: tmdb,
      );

      final items = (await r.streamingServicePage(
        8,
        query: 'The Office',
      )).items;

      expect(items.single.title, 'The Office');
      expect(calls, ['/search/multi', '/movie/11/watch/providers']);
    },
  );

  test('clearing home cache discards an older in-flight result', () async {
    final oldGate = Completer<void>();
    var calls = 0;
    final catalogue = AniListCatalogue((query, variables) async {
      final aliases = RegExp(
        r'(r\d+):',
      ).allMatches(query).map((match) => match.group(1)!);
      if (aliases.isEmpty) return {'Media': _al()};
      final call = ++calls;
      if (call == 1) await oldGate.future;
      final title = call == 1 ? 'old cached title' : 'fresh safe title';
      return {
        for (final alias in aliases)
          alias: {
            'media': [
              {
                ..._al(),
                'title': {'romaji': title, 'english': title},
              },
            ],
          },
      };
    });
    final r = _metaRepo(
      sources: src,
      store: store,
      prefs: prefs,
      browseKind: () => kind,
      matcher: SourceMatcher(
        sources: src,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
      ),
      anilist: catalogue,
    );

    final oldLoad = r.home();
    r.clearHomeCache();
    final freshLoad = r.home();
    oldGate.complete();

    final fresh = await freshLoad;
    await oldLoad;
    final cached = await r.home();
    expect(fresh.first.items.first.title, 'fresh safe title');
    expect(cached.first.items.first.title, 'fresh safe title');
    expect(calls, 2);
  });

  test(
    'two callers during one load share it instead of both fetching',
    () async {
      final open = Completer<void>();
      final g = gatedRepo(() => open.future, () => true);

      final a = g.repo.home(); // starts the load
      final b = g.repo.home(); // arrives while it is still running
      open.complete();
      final rowsA = await a;
      final rowsB = await b;

      expect(g.calls.length, 1, reason: 'the second caller must not refetch');
      expect(rowsB, same(rowsA), reason: 'both get the one answer');
      expect(rowsA, isNotEmpty);
    },
  );

  test(
    'a load that throws frees the slot, so the next call really retries',
    () async {
      var boom = true;
      final calls = <int>[];
      final r = _metaRepo(
        sources: src,
        store: store,
        prefs: prefs,
        browseKind: () => kind,
        matcher: SourceMatcher(
          sources: src,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
        ),
        anilist: AniListCatalogue((q, v) async {
          final aliases = RegExp(
            r'(r\d+):',
          ).allMatches(q).map((m) => m.group(1)!);
          if (aliases.isEmpty) return {'Media': _al()};
          calls.add(1);
          if (boom) throw StateError('network down');
          return {
            for (final a in aliases)
              a: {
                'media': [_al()],
              },
          };
        }),
      );

      await r.home().catchError((_) => <HomeSection>[]);
      boom = false;
      final after = await r.home();
      expect(
        calls.length,
        2,
        reason: 'a dead future must not be handed out again',
      );
      expect(after, isNotEmpty);
    },
  );
  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  // The home banner's caption — genres, a count, a year — is drawn from
  // detail(), and detail() also pairs the title with an installed source
  // before it returns. That pairing searches sources one at a time; one
  // report spent 18 seconds on a title nothing carried, with the caption
  // blank the whole time. So the caption takes the PARTIAL, and this is the
  // guarantee it rests on: everything the caption needs is handed over
  // before the search starts, not after it finishes.
  test(
    'the partial carries genres, year and the count before any match',
    () async {
      kind = ZKind.anime;
      // A source whose search never answers — the pairing hangs, exactly like
      // the stall this was measured against.
      final stuck = _StuckSrc();
      final r = _metaRepo(
        sources: stuck,
        store: store,
        prefs: prefs,
        browseKind: () => ZKind.anime,
        matcher: SourceMatcher(
          sources: stuck,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
        ),
      );

      MediaDetail? partial;
      var finished = false;
      unawaited(
        r
            .detail('zm://anime/mal:100', onPartial: (d) => partial = d)
            .then((_) => finished = true),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(
        partial,
        isNotNull,
        reason: 'the caption still has nothing to draw',
      );
      expect(partial!.episodes.length, 12);
      expect(partial!.year, '2009');
      expect(partial!.genres, isNotNull);
      // And the point of all of it: the search it did not wait for is still
      // going.
      expect(finished, isFalse);
    },
  );

  test('home follows browseKind', () async {
    kind = ZKind.anime;
    expect((await repo.home()).first.items.single.type, ProviderType.anime);
    kind = ZKind.manga;
    expect((await repo.home()).first.items.single.type, ProviderType.manga);
  });

  test('home falls back to MAL when AniList returns empty', () async {
    kind = ZKind.anime;
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(
            Response(
              requestOptions: options,
              data: {
                'data': [
                  {
                    'node': {
                      'id': 100,
                      'title': 'FMA',
                      'main_picture': {'large': 'https://example.com/c.jpg'},
                      'alternative_titles': {},
                      'genres': [],
                    },
                    'ranking': {'rank': 1},
                  },
                ],
              },
            ),
          );
        },
      ),
    );
    String? fallback;
    final r = _metaRepo(
      sources: src,
      store: store,
      prefs: prefs,
      browseKind: () => kind,
      matcher: SourceMatcher(
        sources: src,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
      ),
      anilist: AniListCatalogue((q, v) async => null),
      mal: MalCatalogue(dio),
      onProviderFallback: (name) => fallback = name,
    );
    final rows = await r.home();
    expect(rows, isNotEmpty);
    expect(fallback, 'MyAnimeList');
  });

  for (final status in [403, 200, 429, 408]) {
    test('TV search recovers from AniList outage $status', () async {
      var backupCalls = 0;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            final anilist = request.uri.host == 'graphql.anilist.co';
            if (anilist && status == 408) {
              return; // A provider that never responds.
            }
            if (!anilist) backupCalls++;
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: anilist ? status : 200,
                data: anilist
                    ? {
                        'errors': [
                          {
                            'message': 'API temporarily disabled',
                            'status': status,
                          },
                        ],
                      }
                    : {
                        'data': [
                          {
                            'node': {
                              'id': 20,
                              'title': 'Naruto',
                              'media_type': 'tv',
                            },
                          },
                        ],
                      },
              ),
            );
          },
        ),
      );
      addTearDown(() => dio.close(force: true));
      final r = _metaRepo(
        sources: src,
        store: store,
        prefs: prefs,
        browseKind: () => ZKind.anime,
        matcher: SourceMatcher(
          sources: src,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
        ),
        anilist: AniListCatalogue(AniListCatalogue.dioGql(dio)),
        mal: MalCatalogue(dio),
      );
      expect(
        (await r.tvSearchWithSourceRecovery('Naruto')).single.title,
        'Naruto',
      );
      expect(backupCalls, 1);
    });
  }
  test(
    'TV search uses installed source when both metadata providers are down',
    () async {
      final source = _ContingencySource();
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 403,
                data: {
                  'errors': [
                    {'message': 'Service unavailable'},
                  ],
                },
              ),
            );
          },
        ),
      );
      addTearDown(() => dio.close(force: true));
      String? label;
      final r = _metaRepo(
        sources: source,
        store: store,
        prefs: prefs,
        browseKind: () => ZKind.anime,
        candidates: (_) => [(id: 'contingency', name: 'Installed source')],
        matcher: SourceMatcher(
          sources: source,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'contingency', name: 'Installed source')],
        ),
        anilist: AniListCatalogue(AniListCatalogue.dioGql(dio)),
        mal: MalCatalogue(dio),
        onProviderFallback: (name) => label = name,
      );
      final items = await r.tvSearchWithSourceRecovery('Naruto');
      expect(items.single.title, 'Naruto');
      expect(items.single.sourceId, 'contingency');
      expect(items.single.url, 'https://source.example/naruto');
      expect(source.searches, 1);
      expect(label, contains('source catalogue'));
    },
  );

  test(
    'legitimate empty metadata search does not query source catalogues',
    () async {
      final source = _ContingencySource();
      final r = _metaRepo(
        sources: source,
        store: store,
        prefs: prefs,
        browseKind: () => ZKind.anime,
        candidates: (_) => [(id: 'contingency', name: 'Installed source')],
        matcher: SourceMatcher(
          sources: source,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'contingency', name: 'Installed source')],
        ),
        anilist: AniListCatalogue(
          (q, v) async => {
            'Page': {'media': []},
          },
        ),
      );
      expect(await r.search('no such title'), isEmpty);
      expect(await r.searchFiltered('no such title'), isEmpty);
      expect(source.searches, 0);
    },
  );
  test(
    'filtered mobile search never substitutes unfiltered source items',
    () async {
      final source = _ContingencySource();
      final r = _metaRepo(
        sources: source,
        store: store,
        prefs: prefs,
        browseKind: () => ZKind.anime,
        candidates: (_) => [(id: 'contingency', name: 'Installed source')],
        matcher: SourceMatcher(
          sources: source,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'contingency', name: 'Installed source')],
        ),
        anilist: AniListCatalogue((q, v) async => throw StateError('offline')),
      );
      try {
        await r.searchFiltered(
          'Naruto',
          filters: const MetaFilters(genres: ['Action']),
        );
      } catch (_) {}
      expect(source.searches, 0);
    },
  );
  testWidgets(
    'Apple TV keyboard recovers suggestions and cards from source catalogue',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final source = _ContingencySource();
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              handler.resolve(
                Response(
                  requestOptions: request,
                  statusCode: 403,
                  data: {
                    'errors': [
                      {'message': 'Service unavailable'},
                    ],
                  },
                ),
              );
            },
          ),
        );
        addTearDown(() => dio.close(force: true));
        final repository = _metaRepo(
          sources: source,
          store: store,
          prefs: prefs,
          browseKind: () => ZKind.anime,
          candidates: (_) => [(id: 'contingency', name: 'Installed source')],
          matcher: SourceMatcher(
            sources: source,
            store: store,
            prefs: prefs,
            candidates: (_) => [(id: 'contingency', name: 'Installed source')],
          ),
          anilist: AniListCatalogue(AniListCatalogue.dioGql(dio)),
          mal: MalCatalogue(dio),
        );
        MediaItem? opened;
        await tester.pumpWidget(
          MaterialApp(
            home: TvSearchInputScreen(
              initialQuery: 'Naruto',
              compactStyle: true,
              inlineSearch: true,
              loadRecommendations: (query) =>
                  repository.tvSearchWithSourceRecovery(query),
              onRecommendationSelected: (item) => opened = item,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('tv-key-a')), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.text('Naruto'), findsNWidgets(3));
        final card = find.byKey(
          const ValueKey('tv-recommendation-contingency-naruto'),
        );
        expect(card, findsOneWidget);
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(opened?.sourceId, 'contingency');
        expect(opened?.url, 'https://source.example/naruto');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
  test('sourceId is the pseudo id and displayName is human', () {
    expect(repo.sourceId, ZmodeIds.sourceId);
    expect(repo.displayName(ZmodeIds.sourceId), isNotEmpty);
    expect(repo.hasSource(ZmodeIds.sourceId), isTrue);
  });

  test(
    'sources() resolves the show then plays the same-numbered episode',
    () async {
      kind = ZKind.anime;
      await repo.sources('zm://anime/mal:100/ep/2', fast: true);
      expect(src.log, [
        'episodes:https://src/fma:sub',
        'sources:https://src/fma/2:allanime',
      ]);
    },
  );

  test('a named source is the one asked, not the remembered winner', () async {
    // A user report: "I'm on a different source and it gives me other source
    // download links." The downloader stores the source you were looking at
    // and asks for it by name; this dropped the name and answered from the
    // resolver's winner — whichever source last PLAYED the episode.
    kind = ZKind.anime;
    await repo.sources('zm://anime/mal:100/ep/2', fast: true);
    src.log.clear();

    await repo.sources(
      'zm://anime/mal:100/ep/2',
      sourceId: 'allanime',
      fast: true,
    );
    expect(
      src.log.where((l) => l.startsWith('sources:')),
      everyElement(endsWith(':allanime')),
      reason: 'the named source was ignored',
    );
  });

  test(
    'a manually selected source does not auto-resolve after a miss',
    () async {
      kind = ZKind.anime;
      src.streams = const [];
      await store.pin(
        const ZCanonical(ZKind.anime, 'mal:100'),
        const SourceMatch(
          sourceId: 'allanime',
          showUrl: 'https://src/fma',
          showId: 'fma',
          showTitle: 'FMA',
          pinned: true,
        ),
      );

      await expectLater(
        repo.sources(
          'zm://anime/mal:100/ep/2',
          sourceId: 'allanime',
          fast: true,
        ),
        completion(isEmpty),
      );

      expect(
        src.log.where((call) => call.startsWith('sources:')),
        hasLength(1),
        reason:
            'a failed hand-picked source must not trigger an Auto Resolve sweep',
      );
    },
  );

  test('the router\'s own id means "no preference", not a source', () async {
    // `zm` is this repository's pseudo id, not something any provider has.
    // Treating it as a named source would make every ordinary play fail.
    kind = ZKind.anime;
    final out = await repo.sources(
      'zm://anime/mal:100/ep/2',
      sourceId: ZmodeIds.sourceId,
      fast: true,
    );
    expect(out, isNotEmpty);
    // Behaviour only — deliberately not asserting that no provider was asked
    // for "zm". Without the guard the matcher still swallows the resulting
    // `Provider not loaded: zm` and the sweep answers anyway, so the two are
    // indistinguishable from out here. The guard earns its place by not
    // making that throwing call at all, which no test can see.
  });

  test('sources() with no match throws NoSourceMatch', () async {
    final dead = _NoHits();
    final r = _metaRepo(
      sources: dead,
      store: await MatchStore.open(),
      prefs: await ZSourcePrefs.open(),
      browseKind: () => ZKind.anime,
      candidates: (_) => [(id: 'x', name: 'X')],
      matcher: SourceMatcher(
        sources: dead,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'x', name: 'X')],
      ),
      anilist: AniListCatalogue((q, v) async => {'Media': _al()}),
    );
    expect(
      () => r.sources('zm://anime/mal:100/ep/1'),
      throwsA(isA<NoSourceMatch>()),
    );
  });

  group('a Cloudflare wall belongs to the source reading uses', () {
    tearDown(() => CfSolveNeeded.clear('blocked.test'));

    Future<MetadataRepository> readingRepoWith(String flaggedSourceId) async {
      CfSolveNeeded.needsSolve(
        'blocked.test',
        'https://blocked.test/x',
        sourceId: flaggedSourceId,
      );
      final dead = _NoHits();
      return _metaRepo(
        sources: dead,
        store: await MatchStore.open(),
        prefs: await ZSourcePrefs.open(),
        browseKind: () => ZKind.manga,
        candidates: (_) => [
          (id: 'mine', name: 'Mine'),
          (id: 'other', name: 'Other'),
        ],
        matcher: SourceMatcher(
          sources: dead,
          store: store,
          prefs: prefs,
          candidates: (_) => [
            (id: 'mine', name: 'Mine'),
            (id: 'other', name: 'Other'),
          ],
        ),
        anilist: AniListCatalogue((q, v) async => {'Media': _al()}),
      );
    }

    test(
      'a flag on a source this title never touched does not wall the page',
      () async {
        // The old check asked "is ANY source of this kind flagged", so one
        // Cloudflare-gated extension anywhere in the library turned every
        // unmatched manga into a Cloudflare screen naming a source the reader
        // has never opened. Video never behaved this way.
        final r = await readingRepoWith('other');

        final d = await r.detail('zm://manga/mal:100');

        expect(d.episodes, isEmpty, reason: 'no match is still no chapters');
        expect(d.title, isNotEmpty, reason: 'but the page renders');
      },
    );
  });

  test('manga detail carries the matched source chapters and ids', () async {
    kind = ZKind.manga;
    final d = await repo.detail('zm://manga/mal:100');
    expect(d.sourceId, 'allanime');
    expect(d.id, 'fma');
    expect(d.episodes.length, 2);
    expect(d.episodes.first.url, 'https://src/fma/1');
    expect(d.title, 'FMA');
    // Everything the CATALOGUE knew survives the swap to source chapters.
    // Building a fresh MediaDetail by hand here silently dropped 24 fields —
    // score, tags, cast, relations, synonyms, dates, and coverHeaders, which
    // header-locked cover hosts need to render at all.
    expect(d.score, isNotNull, reason: 'score must survive the chapter swap');
    expect(d.synonyms, isNotEmpty);
    expect(d.country, 'JP');
    expect(d.format, isNotNull);
  });

  test('the Sub/Dub switch asks the source for that cut', () async {
    // The exact call the player makes when you pick Dub, for sources that
    // keep separate lists per cut (HiAnime, AniKoto — both read opts.category
    // and quietly answer with sub when it is missing). This dropped the
    // argument and re-asked for `detail(url)`, which defaults to sub: the
    // switch fetched the sub list again, found the same episode and replayed
    // Japanese under a Dub badge.
    kind = ZKind.anime;
    await repo.episodes('zm://anime/mal:100', category: 'dub');
    expect(
      src.log.where((l) => l.startsWith('detail:')),
      contains(endsWith(':dub')),
      reason: 'the source was asked for sub',
    );
  });

  test('sources() uses the cut Detail last showed', () async {
    // zm:// episode urls carry no sub/dub. CatalogueRepository.sources has no
    // category arg either, so the cut is remembered when Detail fetches it and
    // sources() reuses that. Without this, Default audio / a Dub badge can
    // resolve the sub list and still play Japanese.
    kind = ZKind.anime;
    await repo.detail('zm://anime/mal:100', category: 'dub');
    src.log.clear();
    await repo.sources('zm://anime/mal:100/ep/1', fast: true);
    expect(
      src.log,
      contains('episodes:https://src/fma:dub'),
      reason: 'sources() ignored the dub cut Detail remembered',
    );
  });

  test(
    'Sub/Dub switch via CatalogueRepository.episodes updates the cut',
    () async {
      // Phone PlayerCubit.switchCategory and TV (Exo + native) setCategory both
      // call CatalogueRepository.episodes with the new category before
      // resolveSources. That re-runs detail() and updates the remembered cut.
      // Going through SourceRepository instead left the cut on sub — Dub badge,
      // Japanese audio. Regression for that TV bug.
      kind = ZKind.anime;
      await repo.detail('zm://anime/mal:100', category: 'sub');
      await repo.episodes('zm://anime/mal:100', category: 'dub');
      src.log.clear();
      await repo.sources('zm://anime/mal:100/ep/1', fast: true);
      expect(
        src.log,
        contains('episodes:https://src/fma:dub'),
        reason: 'Sub/Dub switch left the cut on sub',
      );
    },
  );

  test('anime detail takes its episode list from the matched source', () async {
    // The catalogue says 12, the source has 2 — and the source is the one that
    // can actually be played. The catalogue count is an announcement: an
    // airing show lists episodes nobody has yet, and offering one cost a full
    // source sweep that could only fail. It cuts both ways too — MAL reports 0
    // for open-ended shows and Simkl builds no list at all.
    kind = ZKind.anime;
    final d = await repo.detail('zm://anime/mal:100');
    expect(d.sourceId, ZmodeIds.sourceId);
    expect(d.id, 'mal:100');
    // Both lists are kept: 12 rows, but only the 2 the source actually has
    // can be played. Hiding the other 10 would pretend they don't exist;
    // offering them cost a 36-source sweep that could only ever fail.
    expect(d.episodes.length, 12);
    expect(d.episodes.take(2).every((e) => e.available), isTrue);
    expect(d.episodes.skip(2).every((e) => !e.available), isTrue);
    // And it says WHY, naming the one source that was actually asked rather
    // than claiming nothing anywhere has it — only one source is ever checked.
    // (This title is FINISHED, so it isn't a release-date case.)
    expect(d.episodes.last.unavailable, 'Not on allanime');
    // Numbering stays canonical (trackers, filler and skip lookups read it),
    // and the urls stay zm://…/ep/n so playback still sweeps every source.
    expect(d.episodes.first.number, 1);
    expect(d.episodes.first.url, 'zm://anime/mal:100/ep/1');
    expect(src.log, isNotEmpty);
  });

  test(
    'unmatched anime detail keeps the synthesised catalogue episode list',
    () async {
      final dead = _NoHits();
      final r = _metaRepo(
        sources: dead,
        store: await MatchStore.open(),
        prefs: await ZSourcePrefs.open(),
        browseKind: () => ZKind.anime,
        matcher: SourceMatcher(
          sources: dead,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'x', name: 'X')],
        ),
        anilist: AniListCatalogue(
          (q, v) async => q.contains('Media(')
              ? {'Media': _al()}
              : {
                  'Page': {
                    'media': [_al()],
                  },
                },
        ),
      );
      final d = await r.detail('zm://anime/mal:100');
      expect(d.episodes.length, 12);
      expect(d.episodes.first.url, 'zm://anime/mal:100/ep/1');
      expect(d.sourceId, ZmodeIds.sourceId);
    },
  );

  test(
    'with NO source installed at all, the catalogue list still shows',
    () async {
      // The whole point of taking episodes from the source is that the source
      // knows what can be played — but someone with nothing installed yet has no
      // source to ask, and an empty Detail screen would tell them nothing. The
      // catalogue's list stays; Play is what says there is no source.
      final dead = _NoHits();
      final r = _metaRepo(
        sources: dead,
        store: await MatchStore.open(),
        prefs: await ZSourcePrefs.open(),
        browseKind: () => ZKind.anime,
        matcher: SourceMatcher(
          sources: dead,
          store: store,
          prefs: prefs,
          candidates: (_) => const [], // nothing installed
        ),
        anilist: AniListCatalogue(
          (q, v) async => q.contains('Media(')
              ? {'Media': _al()}
              : {
                  'Page': {
                    'media': [_al()],
                  },
                },
        ),
      );
      final d = await r.detail('zm://anime/mal:100');
      expect(d.episodes.length, 12);
      expect(d.episodes.first.url, 'zm://anime/mal:100/ep/1');
      // Nothing is marked unavailable: with no source to ask we don't KNOW that
      // any of these can't play, and Play sweeps at tap time regardless.
      expect(d.episodes.every((e) => e.available), isTrue);
    },
  );

  test(
    'a catalogue with NO episodes still gets the full list from the source',
    () async {
      // MAL reports 0 episodes for open-ended shows (One Piece) and Simkl used
      // to build no list at all — the exact case that showed "no episodes
      // available" on a title that plays perfectly well. The source fills it.
      final es = _EpSrc(const [
        Episode(id: 'a', title: 'Ep 1', number: 1, url: 'https://src/fma/1'),
        Episode(id: 'b', title: 'Ep 2', number: 2, url: 'https://src/fma/2'),
        Episode(id: 'c', title: 'Ep 3', number: 3, url: 'https://src/fma/3'),
      ]);
      final r = _metaRepo(
        sources: es,
        store: await MatchStore.open(),
        prefs: await ZSourcePrefs.open(),
        browseKind: () => ZKind.anime,
        matcher: SourceMatcher(
          sources: es,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
        ),
        // episodes: null — the catalogue knows of none.
        anilist: AniListCatalogue(
          (q, v) async => q.contains('Media(')
              ? {'Media': _al(episodes: null)}
              : {
                  'Page': {
                    'media': [_al(episodes: null)],
                  },
                },
        ),
      );
      final d = await r.detail('zm://anime/mal:100');
      expect(d.episodes.length, 3);
      expect(d.episodes.every((e) => e.available), isTrue);
      expect(d.episodes.last.url, 'zm://anime/mal:100/ep/3');
    },
  );

  test('sources() plays the episode url that detail() displays', () async {
    kind = ZKind.anime;
    final d = await repo.detail('zm://anime/mal:100');
    await repo.sources(d.episodes[1].url, fast: true);
    expect(src.log.last, 'sources:https://src/fma/2:allanime');
  });

  test('unmatched manga detail drops the synthesised chapter list', () async {
    final dead = _NoHits();
    final r = _metaRepo(
      sources: dead,
      store: await MatchStore.open(),
      prefs: await ZSourcePrefs.open(),
      browseKind: () => ZKind.manga,
      matcher: SourceMatcher(
        sources: dead,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'x', name: 'X')],
      ),
      anilist: AniListCatalogue(
        (q, v) async => q.contains('Media(')
            ? {'Media': _al(chapters: 5)}
            : {
                'Page': {
                  'media': [_al()],
                },
              },
      ),
    );
    final d = await r.detail('zm://manga/mal:100');
    expect(d.episodes, isEmpty);
    expect(d.sourceId, ZmodeIds.sourceId);
  });

  test('episode missing on all sources throws EpisodeNotAvailable', () async {
    final es = _EpSrc(const [
      Episode(id: 'a', title: 'Ep 1', number: 1, url: 'https://src/fma/1'),
      Episode(id: 'b', title: 'Ep 2', number: 2, url: 'https://src/fma/2'),
    ]);
    final r = _metaRepo(
      sources: es,
      store: await MatchStore.open(),
      prefs: await ZSourcePrefs.open(),
      browseKind: () => ZKind.anime,
      matcher: SourceMatcher(
        sources: es,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
      ),
      anilist: AniListCatalogue(
        (q, v) async => q.contains('Media(')
            ? {'Media': _al()}
            : {
                'Page': {
                  'media': [_al()],
                },
              },
      ),
    );
    expect(
      () => r.sources('zm://anime/mal:100/ep/5'),
      throwsA(isA<EpisodeNotAvailable>()),
    );
  });

  test('unnumbered source episodes resolve by position at play time', () async {
    final es = _EpSrc(const [
      Episode(id: 'a', title: 'Ch 1', url: 'https://src/fma/1'),
      Episode(id: 'b', title: 'Ch 2', url: 'https://src/fma/2'),
    ]);
    final r = _metaRepo(
      sources: es,
      store: await MatchStore.open(),
      prefs: await ZSourcePrefs.open(),
      browseKind: () => ZKind.anime,
      matcher: SourceMatcher(
        sources: es,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
      ),
    );
    await r.sources('zm://anime/mal:100/ep/2');
    expect(es.log, ['sources:https://src/fma/2:allanime']);
  });

  test(
    'detail shows catalogue numbering; play uses source list position',
    () async {
      final es = _EpSrc(const [
        Episode(id: 'a', title: 'Ep 0', number: 0, url: 'https://src/fma/0'),
        Episode(id: 'b', title: 'Ep 1', number: 1, url: 'https://src/fma/1'),
      ]);
      final r = _metaRepo(
        sources: es,
        store: await MatchStore.open(),
        prefs: await ZSourcePrefs.open(),
        browseKind: () => ZKind.anime,
        matcher: SourceMatcher(
          sources: es,
          store: store,
          prefs: prefs,
          candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
        ),
      );
      final d = await r.detail('zm://anime/mal:100');
      // Display keeps a real source title ("Ep 0"); id/url/number are rewritten
      // to the canonical position so a source that starts at 0, or restarts per
      // season, still scrobbles right. Generic "Episode N" source stubs do NOT
      // overwrite catalogue/AniZip names (see carryEpisodeDisplayMeta).
      expect(d.episodes[0].title, 'Ep 0');
      expect(d.episodes[0].number, 1);
      expect(d.episodes[0].url, 'zm://anime/mal:100/ep/1');
      await r.sources(d.episodes[0].url, fast: true);
      // The detail call is the source's episode list being fetched — same one
      // request as before, now asked for as `detail` so the sub/dub counts come
      // with it. What matters here is the stream call: the CANONICAL url the
      // screen shows resolves to the SOURCE's own url for that position.
      expect(es.log, [
        'detail:https://src/fma:sub',
        'sources:https://src/fma/0:allanime',
      ]);
    },
  );

  test('a saved match skips search when title is already cached', () async {
    const canonical = ZCanonical(ZKind.anime, 'mal:100');
    await store.save(
      canonical,
      const SourceMatch(
        sourceId: 'allanime',
        showUrl: 'https://src/fma',
        showId: 'fma',
        showTitle: 'FMA',
        pinned: false,
      ),
    );
    prefs.set(canonical.kind, 'allanime');
    var gqlCalls = 0;
    final r = _metaRepo(
      sources: src,
      store: store,
      prefs: prefs,
      browseKind: () => ZKind.anime,
      matcher: SourceMatcher(
        sources: src,
        store: store,
        prefs: prefs,
        candidates: (_) => [(id: 'allanime', name: 'AllAnime')],
      ),
      anilist: AniListCatalogue((q, v) async {
        gqlCalls++;
        return {'Media': _al()};
      }),
    );
    await r.detail('zm://anime/mal:100');
    gqlCalls = 0;
    src.log.clear();
    await r.sources('zm://anime/mal:100/ep/2');
    expect(gqlCalls, 0);
    expect(src.log, [
      'episodes:https://src/fma:sub',
      'sources:https://src/fma/2:allanime',
    ]);
  });
}

class _NoHits implements SourceRepository {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  // Named in the row when an episode is past the end of this source's list.
  @override
  String displayName(String sourceId) => sourceId;

  @override
  List<({String id, String name})> get loadedSources => [(id: 'x', name: 'X')];
  @override
  List<({String id, String name})> get pickableSources => loadedSources;
  @override
  bool hasSource(String sourceId) => true;
  @override
  Future<List<MediaItem>> search(
    String q, {
    String category = 'sub',
    String? sourceId,
  }) async => const [];
}

/// Never answers a search, so `SourceMatcher.resolve` never returns — the
/// stall the home banner used to sit through, in one class.
class _StuckSrc implements SourceRepository {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;
  @override
  String displayName(String sourceId) => sourceId;
  @override
  List<({String id, String name})> get loadedSources => [
    (id: 'allanime', name: 'AllAnime'),
  ];
  @override
  List<({String id, String name})> get pickableSources => loadedSources;
  @override
  bool hasSource(String sourceId) => true;
  @override
  Future<List<MediaItem>> search(
    String q, {
    String category = 'sub',
    String? sourceId,
  }) => Completer<List<MediaItem>>().future;
}
