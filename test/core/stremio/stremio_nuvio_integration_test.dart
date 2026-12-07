import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/metadata/episode_metadata_service.dart';
import 'package:watch_app/core/metadata/metadata_enrichment.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/stremio/stremio_link_session.dart';
import 'package:watch_app/core/stremio/stremio_manager.dart';
import 'package:watch_app/core/stremio/stremio_provider.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';
import 'package:watch_app/features/detail/stremio_episode_links_sheet.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

const _addonManifest = {
  'id': 'org.test.stremio',
  'version': '1.0.0',
  'name': 'Torrentio Test',
  'resources': ['stream'],
  'types': ['movie', 'series'],
  'idPrefixes': ['tt', 'kitsu', 'tmdb'],
};

class _FakeSecrets implements StremioSecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _FakeNuvioManager extends NuvioManager {
  _FakeNuvioManager({
    required this.scrapersList,
    this.reposMap = const {},
    bool globalEnabled = true,
    bool enableInStremioMode = false,
    bool groupByRepo = true,
  }) : _global = globalEnabled,
       _enableInStremio = enableInStremioMode,
       _groupByRepo = groupByRepo;

  final List<NuvioScraper> scrapersList;
  final Map<String, NuvioRepo> reposMap;
  bool _global;
  bool _enableInStremio;
  bool _groupByRepo;
  int _rev = 1;

  @override
  bool get globalEnabled => _global;

  @override
  bool get enableInStremioMode => _enableInStremio;

  @override
  bool get groupByRepo => _groupByRepo;

  @override
  int get revision => _rev;

  @override
  NuvioRepo? repoById(String repoId) => reposMap[repoId];

  @override
  Future<void> setGlobalEnabled(bool enabled) async {
    _global = enabled;
    _rev++;
    notifyListeners();
  }

  @override
  Future<void> setEnableInStremioMode(bool enabled) async {
    _enableInStremio = enabled;
    _rev++;
    notifyListeners();
  }

  @override
  Future<void> setGroupByRepo(bool enabled) async {
    _groupByRepo = enabled;
    _rev++;
    notifyListeners();
  }

  @override
  List<NuvioScraper> get scrapers => scrapersList;

  @override
  List<NuvioScraper> get enabledScrapers =>
      _global ? scrapersList.where((s) => s.enabled).toList() : const [];

  @override
  List<NuvioScraper> enabledScrapersFor(String mediaType) =>
      enabledScrapers.where((s) => s.supportsMediaType(mediaType)).toList();

  @override
  List<NuvioScraper> enabledScrapersForRepo(String repoId) =>
      enabledScrapers.where((s) => s.repoId == repoId).toList();

  @override
  NuvioScraper? scraperByUid(String uid) =>
      scrapersList.where((s) => s.uid == uid).firstOrNull;
}

class _StubNuvioProvider extends NuvioProvider {
  _StubNuvioProvider(
    this.onFetch, {
    required super.manager,
  }) : super(runtime: NuvioRuntime(useBackgroundIsolate: false));

  final Future<List<VideoSource>> Function(
    NuvioTmdbQuery query, {
    CancelToken? cancelToken,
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
    specificScraperUid: specificScraperUid,
    specificRepoId: specificRepoId,
  );
}

class _CrossIdAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions options, _, _) async {
    if (options.uri.host == 'api.themoviedb.org' &&
        options.uri.path.contains('/3/find/tt0944947')) {
      return _json({
        'movie_results': [],
        'tv_results': [
          {'id': 1399},
        ],
      });
    }
    if (options.uri.host == 'api.ani.zip') {
      final kitsu = options.uri.queryParameters['kitsu_id'];
      final al = options.uri.queryParameters['anilist_id'];
      if (kitsu == '7442' || al == '99147') {
        return _json({
          'mappings': {'themoviedb_id': 1429, 'type': 'TV'},
          'episodes': {
            '5': {'seasonNumber': 3, 'episodeNumber': 5},
          },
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
  late Directory tempDir;
  late StremioManager stremioManager;
  late StremioInstallation installation;
  late Completer<void>? addonGate;
  late _FakeNuvioManager nuvioManager;

  setUp(() async {
    await sl.reset();
    tempDir = await Directory.systemTemp.createTemp('stremio_nuvio_test_');
    Hive.init(tempDir.path);
    addonGate = null;

    final dio = Dio()..httpClientAdapter = _CrossIdAdapter();
    sl.registerSingleton<MetadataEnrichment>(MetadataEnrichment(dio));
    sl.registerSingleton<EpisodeMetadataService>(EpisodeMetadataService(dio));

    stremioManager = StremioManager(
      client: StremioClient(
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/manifest.json')) {
            return http.Response(jsonEncode(_addonManifest), 200);
          }
          if (addonGate != null) await addonGate!.future;
          return http.Response(
            jsonEncode({
              'streams': [
                {
                  'name': 'Torrentio 1080p',
                  'url': 'https://stremio.cdn/ep.mp4',
                },
              ],
            }),
            200,
          );
        }),
      ),
      secrets: _FakeSecrets(),
      clock: () => DateTime(2026, 1, 1),
    );
    installation = await stremioManager.install('https://addon.test/stremio');
    sl.registerSingleton<StremioManager>(stremioManager);

    nuvioManager = _FakeNuvioManager(
      reposMap: const {
        'r1': NuvioRepo(
          id: 'r1',
          name: 'Repo Alpha',
          manifestUrl: 'https://r.test/manifest.json',
          addedAtMs: 1,
          updatedAtMs: 1,
        ),
      },
      scrapersList: const [
        NuvioScraper(
          uid: 'r1:vid',
          repoId: 'r1',
          manifestId: 'vid',
          name: 'VidSrc',
          scriptUrl: 'https://r.test/vid.js',
          filename: 'vid.js',
          supportedTypes: ['movie', 'tv'],
          updatedAtMs: 1,
        ),
        NuvioScraper(
          uid: 'r1:off',
          repoId: 'r1',
          manifestId: 'off',
          name: 'DisabledNuvio',
          scriptUrl: 'https://r.test/off.js',
          filename: 'off.js',
          supportedTypes: ['movie', 'tv'],
          enabled: false,
          updatedAtMs: 1,
        ),
      ],
    );
    sl.registerSingleton<NuvioManager>(nuvioManager);
  });

  tearDown(() async {
    await sl.reset();
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('resolveStremioNuvioQuery maps IMDb and Kitsu/AniList to TMDB', () async {
    final imdbRef = StremioRef(
      installationId: installation.id,
      type: 'series',
      itemId: 'tt0944947',
      videoId: 'tt0944947:2:5',
    );
    final imdbQuery = await resolveStremioNuvioQuery(imdbRef);
    expect(imdbQuery?.tmdbId, '1399');
    expect(imdbQuery?.mediaType, 'tv');
    expect(imdbQuery?.season, 2);
    expect(imdbQuery?.episode, 5);

    final kitsuRef = StremioRef(
      installationId: installation.id,
      type: 'anime',
      itemId: 'kitsu:7442',
      videoId: 'kitsu:7442:5',
    );
    final kitsuQuery = await resolveStremioNuvioQuery(kitsuRef);
    expect(kitsuQuery?.tmdbId, '1429');
    expect(kitsuQuery?.mediaType, 'tv');
    expect(kitsuQuery?.season, 3);
    expect(kitsuQuery?.episode, 5);

    // Regular episode with season 0 coordinate never maps to TMDB Season 0 (Specials).
    final seasonZeroRef = StremioRef(
      installationId: installation.id,
      type: 'series',
      itemId: 'tt0944947',
      videoId: 'tt0944947:0:4',
    );
    final nonSpecialQuery = await resolveStremioNuvioQuery(seasonZeroRef);
    expect(nonSpecialQuery?.season, 1);
    expect(nonSpecialQuery?.episode, 4);

    final unmappedRef = StremioRef(
      installationId: installation.id,
      type: 'series',
      itemId: 'custom-addon-id',
    );
    expect(await resolveStremioNuvioQuery(unmappedRef), isNull);
  });

  testWidgets(
    'StremioEpisodeLinksSheet shows Nuvio plugin streams non-blockingly and forwards HTTP headers',
    (tester) async {
      await nuvioManager.setEnableInStremioMode(true);
      await nuvioManager.setGroupByRepo(false);
      addonGate = Completer<void>();
      final nuvio = _StubNuvioProvider((
        query, {
        cancelToken,
        specificScraperUid,
        specificRepoId,
      }) async {
        expect(specificScraperUid, 'r1:vid');
        return const [
          VideoSource(
            url: 'https://nuvio.cdn/stream.m3u8',
            quality: '1080p',
            label: 'VidSrc · Server Alpha',
            headers: {
              'Referer': 'https://embed.test/',
              'User-Agent': 'NuvioUA/1.0',
            },
          ),
        ];
      }, manager: nuvioManager);
      sl.registerSingleton<NuvioProvider>(nuvio);

      final ref = StremioRef(
        installationId: installation.id,
        type: 'series',
        itemId: 'tt0944947',
        videoId: 'tt0944947:2:5',
      );
      VideoSource? picked;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () async {
                  picked = await showStremioEpisodeLinksSheet(
                    context,
                    manager: stremioManager,
                    ref: ref,
                    title: 'Game of Thrones · S2E5',
                  );
                },
                child: const Text('Open Stremio Links'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Stremio Links'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Even while Stremio addon is pending, Nuvio plugin streams are already visible!
      expect(
        find.byKey(const ValueKey('filter-chip:Nuvio · VidSrc')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('stremio_nuvio_beta_badge')), findsOneWidget);
      expect(find.text('NUVIO · VIDSRC'), findsOneWidget);
      expect(find.text('Nuvio · DisabledNuvio'), findsNothing);
      expect(find.textContaining('Nuvio · VidSrc · 1080p'), findsWidgets);

      // Complete the Stremio addon so both merged groups exist cleanly.
      addonGate!.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Torrentio Test'), findsWidgets);

      // Filter by Nuvio · VidSrc chip and select the stream.
      await tester.tap(find.byKey(const ValueKey('filter-chip:Nuvio · VidSrc')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Nuvio · VidSrc · 1080p').first);
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      expect(picked!.url, 'https://nuvio.cdn/stream.m3u8');
      expect(picked!.headers, {
        'Referer': 'https://embed.test/',
        'User-Agent': 'NuvioUA/1.0',
      });
    },
  );

  test(
    'StremioProvider merges Nuvio streams, respects global & Stremio Mode toggles, cancels on dispose, and never negatively caches',
    () async {
      var calls = 0;
      final nuvio = _StubNuvioProvider((
        query, {
        cancelToken,
        specificScraperUid,
        specificRepoId,
      }) async {
        calls++;
        if (calls == 1) return const [];
        return const [
          VideoSource(
            url: 'https://nuvio.cdn/recovered.m3u8',
            quality: '720p',
            label: 'VidSrc · Backup',
            headers: {'Origin': 'https://origin.test'},
          ),
        ];
      }, manager: nuvioManager);
      sl.registerSingleton<NuvioProvider>(nuvio);

      final ref = StremioRef(
        installationId: installation.id,
        type: 'series',
        itemId: 'tt0944947',
        videoId: 'tt0944947:1:1',
      );
      final provider = StremioProvider(stremioManager);

      // Default enableInStremioMode == false: Stremio Mode skips Nuvio completely.
      final disabledStremio = await provider.getVideoSources(ref.encode());
      expect(calls, 0);
      expect(disabledStremio.map((s) => s.url), ['https://stremio.cdn/ep.mp4']);

      // Enable in Stremio Mode: first run returns empty -> NOT negatively cached.
      await nuvioManager.setEnableInStremioMode(true);
      final first = await provider.getVideoSources(ref.encode());
      expect(calls, 1);
      expect(first.map((s) => s.url), ['https://stremio.cdn/ep.mp4']);

      // Second run: Nuvio runs again and merges its stream with headers.
      final second = await provider.getVideoSources(ref.encode());
      expect(calls, 2);
      expect(
        second.map((s) => s.url),
        containsAll([
          'https://stremio.cdn/ep.mp4',
          'https://nuvio.cdn/recovered.m3u8',
        ]),
      );
      final nuvioSrc = second.firstWhere(
        (s) => s.url == 'https://nuvio.cdn/recovered.m3u8',
      );
      expect(nuvioSrc.headers, {'Origin': 'https://origin.test'});

      // Disabling global toggle prevents Nuvio from running.
      await nuvioManager.setGlobalEnabled(false);
      await provider.getVideoSources(ref.encode());
      expect(calls, 2);

      // Re-enable and verify dispose() cancels in-flight CancelToken.
      await nuvioManager.setGlobalEnabled(true);
      final started = Completer<void>();
      CancelToken? capturedToken;
      final slowNuvio = _StubNuvioProvider((
        query, {
        cancelToken,
        specificScraperUid,
        specificRepoId,
      }) async {
        capturedToken = cancelToken;
        if (!started.isCompleted) started.complete();
        await Future<void>.delayed(const Duration(seconds: 5));
        return const [];
      }, manager: nuvioManager);
      final session = stremioManager.openLinks(
        ref,
        nuvioProvider: slowNuvio,
      );
      await started.future;
      session.dispose();
      expect(capturedToken?.isCancelled, isTrue);
    },
  );

  testWidgets(
    'Stremio Mode groups Nuvio plugins by repo when groupByRepo is true (default) and labels plugin names',
    (tester) async {
      final groupedMgr = _FakeNuvioManager(
        enableInStremioMode: true,
        reposMap: const {
          'r1': NuvioRepo(
            id: 'r1',
            name: 'Alpha Repo',
            manifestUrl: 'https://r1.test/manifest.json',
            addedAtMs: 1,
            updatedAtMs: 1,
          ),
        },
        scrapersList: const [
          NuvioScraper(
            uid: 'r1:vid',
            repoId: 'r1',
            manifestId: 'vid',
            name: 'VidSrc',
            scriptUrl: 'https://r1.test/vid.js',
            filename: 'vid.js',
            supportedTypes: ['movie', 'tv'],
            updatedAtMs: 1,
          ),
          NuvioScraper(
            uid: 'r1:hub',
            repoId: 'r1',
            manifestId: 'hub',
            name: 'HubCloud',
            scriptUrl: 'https://r1.test/hub.js',
            filename: 'hub.js',
            supportedTypes: ['movie', 'tv'],
            updatedAtMs: 1,
          ),
        ],
      );
      expect(groupedMgr.groupByRepo, isTrue);
      await sl.unregister<NuvioManager>();
      sl.registerSingleton<NuvioManager>(groupedMgr);

      final nuvio = _StubNuvioProvider((
        query, {
        cancelToken,
        specificScraperUid,
        specificRepoId,
      }) async {
        expect(specificRepoId, 'r1');
        expect(specificScraperUid, isNull);
        return const [
          VideoSource(
            url: 'https://r1.cdn/vid.m3u8',
            quality: '1080p',
            label: 'VidSrc · Server 1',
          ),
          VideoSource(
            url: 'https://r1.cdn/hub.mp4',
            quality: '720p',
            label: 'HubCloud · Direct',
          ),
        ];
      }, manager: groupedMgr);
      sl.registerSingleton<NuvioProvider>(nuvio);

      final ref = StremioRef(
        installationId: installation.id,
        type: 'series',
        itemId: 'tt0944947',
        videoId: 'tt0944947:2:5',
      );
      VideoSource? picked;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () async {
                  picked = await showStremioEpisodeLinksSheet(
                    context,
                    manager: stremioManager,
                    ref: ref,
                    title: 'Game of Thrones · S2E5',
                  );
                },
                child: const Text('Open Grouped Sheet'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Grouped Sheet'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      await tester.pumpAndSettle();

      // Single grouped repo chip and section header with BETA badge.
      expect(
        find.byKey(const ValueKey('filter-chip:Nuvio · Alpha Repo')),
        findsOneWidget,
      );
      expect(find.text('NUVIO · ALPHA REPO'), findsOneWidget);
      expect(find.byKey(const Key('stremio_nuvio_beta_badge')), findsOneWidget);

      // Individual plugin names preserved on streams inside the grouped repo.
      expect(find.textContaining('Nuvio · VidSrc · 1080p'), findsWidgets);
      expect(find.textContaining('Nuvio · HubCloud · 720p'), findsWidgets);

      await tester.tap(find.text('Nuvio · HubCloud · 720p').first);
      await tester.pumpAndSettle();
      expect(picked?.url, 'https://r1.cdn/hub.mp4');
    },
  );
}
