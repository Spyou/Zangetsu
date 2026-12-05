import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/playback_prefetch_service.dart';
import 'package:watch_app/core/playback/title_prefs.dart';
import 'package:watch_app/core/stremio/stremio_manager.dart';
import 'package:watch_app/core/stremio/stremio_provider.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';
import 'package:watch_app/core/zmode/match_store.dart';
import 'package:watch_app/core/zmode/playback_resolver.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

class _MemSecrets implements StremioSecretStore {
  final Map<String, String> _values = {};

  @override
  Future<void> delete(String key) async => _values.remove(key);

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

class _FakeBackend implements StreamPrecacheBackend {
  final List<({PrecacheSlot slot, VideoSource source, int seconds, int maxBytes})>
  calls = [];
  final List<PrecacheSlot> cancelled = [];
  int cancelAllCount = 0;

  @override
  Future<void> precache({
    required PrecacheSlot slot,
    required VideoSource source,
    required int targetSeconds,
    required int maxBytes,
  }) async {
    calls.add((
      slot: slot,
      source: source,
      seconds: targetSeconds,
      maxBytes: maxBytes,
    ));
  }

  @override
  Future<void> cancel(PrecacheSlot slot) async {
    cancelled.add(slot);
  }

  @override
  Future<void> cancelAll() async {
    cancelAllCount++;
  }
}

class _FakePlaybackResolver implements PlaybackResolver {
  final Map<String, String> winners = {};
  final List<(String epUrl, String sourceId, bool fast)> sourcesFromCalls = [];
  final List<(String epUrl, bool fast)> sweepCalls = [];
  bool ep2SameServerEmpty = false;

  @override
  String? resolvedSourceId(String zmEpisodeUrl, {String category = 'sub'}) =>
      winners[zmEpisodeUrl];

  @override
  Future<List<VideoSource>> sourcesFrom(
    String zmEpisodeUrl,
    String sourceId, {
    bool fast = false,
    String category = 'sub',
  }) async {
    sourcesFromCalls.add((zmEpisodeUrl, sourceId, fast));
    if (ep2SameServerEmpty && zmEpisodeUrl.endsWith('/ep/2')) {
      return const [];
    }
    return [
      VideoSource(
        url: 'https://same.cdn/$sourceId${Uri.parse(zmEpisodeUrl).path}.mp4',
        label: 'Vidstream-1',
      ),
    ];
  }

  @override
  Future<ResolvedPlayback> resolveForPlayback(
    String zmEpisodeUrl, {
    bool fast = false,
    String category = 'sub',
    bool Function(List<VideoSource> streams)? accept,
  }) async {
    sweepCalls.add((zmEpisodeUrl, fast));
    return ResolvedPlayback(
      match: const SourceMatch(
        sourceId: 'fallback_src',
        showUrl: 'https://fallback/show',
        showId: 'show',
        showTitle: 'Bleach',
        pinned: false,
      ),
      episodeUrl: zmEpisodeUrl,
      streams: const [
        VideoSource(url: 'https://fallback.cdn/ep.mp4', label: 'FallbackServer'),
      ],
      show: const ZCanonical(ZKind.anime, 'mal:269'),
      episode: 2,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('prefetch_svc_test');
    Hive.init(tempDir.path);
    await Hive.openBox<dynamic>(PlaybackPrefs.boxName);
    await TitlePrefsStore.init();
  });

  tearDown(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  test('PlaybackPrefs prefetch defaults and persistence', () async {
    final prefs = PlaybackPrefs();
    expect(prefs.autoPrefetchOnTitleOpen, isTrue);
    expect(prefs.precachePrefetchedLink, isTrue);
    expect(prefs.prefetchNextEpisode, isTrue);
    expect(prefs.cacheNextEpisodeEarly, isFalse);
    expect(prefs.autoSelectFirstPrefetchedLink, isFalse);
    expect(prefs.precacheStremioStreams, isFalse);

    await prefs.setAutoPrefetchOnTitleOpen(false);
    await prefs.setPrecachePrefetchedLink(false);
    await prefs.setPrefetchNextEpisode(false);
    await prefs.setCacheNextEpisodeEarly(true);
    await prefs.setAutoSelectFirstPrefetchedLink(true);
    await prefs.setPrecacheStremioStreams(true);

    final restored = PlaybackPrefs();
    expect(restored.autoPrefetchOnTitleOpen, isFalse);
    expect(restored.precachePrefetchedLink, isFalse);
    expect(restored.prefetchNextEpisode, isFalse);
    expect(restored.cacheNextEpisodeEarly, isTrue);
    expect(restored.autoSelectFirstPrefetchedLink, isTrue);
    expect(restored.precacheStremioStreams, isTrue);
  });

  test(
    'Stremio title-open prefetch, 2-5s pre-cache, in-flight join, and cancellation',
    () async {
      final requests = <Uri>[];
      final ep1Gate = Completer<void>();
      final manager = StremioManager(
        client: StremioClient(
          httpClient: MockClient((req) async {
            requests.add(req.url);
            if (req.url.path.endsWith('/manifest.json')) {
              return http.Response(
                jsonEncode({
                  'id': 'org.test.stremio',
                  'version': '1.0.0',
                  'name': 'TestAddon',
                  'resources': ['stream'],
                  'types': ['series'],
                  'idPrefixes': ['tt'],
                  'catalogs': <Object>[],
                }),
                200,
              );
            }
            if (req.url.path.contains('tt123%3A1%3A1')) {
              await ep1Gate.future;
              return http.Response(
                jsonEncode({
                  'streams': [
                    {
                      'name': 'TestAddon 1080p',
                      'url': 'https://cdn.example/ep1.mp4',
                      'behaviorHints': {
                        'bingeGroup': 'grp-alpha',
                        'proxyHeaders': {
                          'request': {'Referer': 'https://ref.example/'},
                        },
                      },
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response('{"streams": []}', 200);
          }),
        ),
        secrets: _MemSecrets(),
        streamsTtl: Duration.zero,
      );
      final addon = await manager.install('https://a.example/addon');
      final stremioProvider = StremioProvider(manager);
      final prefs = PlaybackPrefs();
      final backend = _FakeBackend();
      final service = PlaybackPrefetchService(
        prefs: prefs,
        stremioProvider: stremioProvider,
        titlePrefs: TitlePrefsStore(),
        runInBackground: <T>(fn) => fn(),
      )..registerBackend(backend);

      final ref1 = StremioRef(
        installationId: addon.id,
        type: 'series',
        itemId: 'tt123',
        videoId: 'tt123:1:1',
      );
      final ep1Url = ref1.encode();

      // Start title-open prefetch in background (fetch-only).
      final prefetchFuture = service.prefetchTitleEpisode(
        sourceId: stremioSourceId,
        episodeUrl: ep1Url,
        showUrl: ref1.withVideo(null).encode(),
      );

      // Wait a microtask so prefetch registers in-flight, then tap Play.
      await Future<void>.delayed(Duration.zero);
      var freshFallbackCalls = 0;
      final playFuture = service.resolveOrJoin(
        sourceId: stremioSourceId,
        episodeUrl: ep1Url,
        freshResolve: () async {
          freshFallbackCalls++;
          return const [];
        },
      );

      ep1Gate.complete();
      final resolved = await playFuture;
      await prefetchFuture;

      // Joined the in-flight prefetch without duplicate request or fallback.
      expect(freshFallbackCalls, 0);
      expect(
        requests.where((u) => u.path.contains('tt123%3A1%3A1')),
        hasLength(1),
      );
      expect(resolved, hasLength(1));
      expect(resolved.single.url, 'https://cdn.example/ep1.mp4');
      expect(resolved.single.headers, {'Referer': 'https://ref.example/'});
      expect(resolved.single.bingeGroup, 'grp-alpha');

      // Default: precacheStremioStreams is OFF -> link list prefetched,
      // but title-open 2-5s video byte pre-caching is skipped.
      expect(backend.calls, isEmpty);

      // Enable precacheStremioStreams -> pre-caches 1st playable HTTP stream.
      await prefs.setPrecacheStremioStreams(true);
      await service.prefetchTitleEpisode(
        sourceId: stremioSourceId,
        episodeUrl: ep1Url,
        showUrl: ref1.withVideo(null).encode(),
      );
      expect(backend.calls, hasLength(1));
      expect(backend.calls.single.slot, PrecacheSlot.title);
      expect(backend.calls.single.seconds, inInclusiveRange(2, 5));
      expect(backend.calls.single.maxBytes, lessThanOrEqualTo(4 * 1024 * 1024));

      // Disabling Stremio stream pre-cache cancels immediately.
      await service.onPrecacheStremioStreamsChanged(false);
      expect(backend.cancelled, contains(PrecacheSlot.title));

      // Re-enable and test master pre-cache toggle cancel.
      await prefs.setPrecacheStremioStreams(true);
      await service.onPrecachePrefetchedLinkChanged(false);
      expect(backend.cancelled.length, greaterThanOrEqualTo(2));
    },
  );

  test(
    'Same-server bingeGroup priority skips other Stremio addons, falls back only when missing',
    () async {
      final addonARequests = <Uri>[];
      final addonBRequests = <Uri>[];
      var addonAHasEp2 = true;
      final manager = StremioManager(
        client: StremioClient(
          httpClient: MockClient((req) async {
            final isB = req.url.host == 'b.example';
            if (isB) {
              addonBRequests.add(req.url);
            } else {
              addonARequests.add(req.url);
            }
            if (req.url.path.endsWith('/manifest.json')) {
              return http.Response(
                jsonEncode({
                  'id': isB ? 'org.test.b' : 'org.test.a',
                  'version': '1.0.0',
                  'name': isB ? 'AddonB' : 'AddonA',
                  'resources': ['stream'],
                  'types': ['series'],
                  'idPrefixes': ['tt'],
                  'catalogs': <Object>[],
                }),
                200,
              );
            }
            if (!isB && req.url.path.contains('tt999%3A1%3A1')) {
              return http.Response(
                jsonEncode({
                  'streams': [
                    {
                      'name': 'AddonA 1080p',
                      'url': 'https://cdn.a/ep1.mp4',
                      'behaviorHints': {'bingeGroup': 'grp-fast'},
                    },
                  ],
                }),
                200,
              );
            }
            if (!isB && req.url.path.contains('tt999%3A1%3A2')) {
              return http.Response(
                jsonEncode({
                  'streams': addonAHasEp2
                      ? [
                          {
                            'name': 'AddonA 1080p',
                            'url': 'https://cdn.a/ep2.mp4',
                            'behaviorHints': {'bingeGroup': 'grp-fast'},
                          },
                        ]
                      : <Object>[],
                }),
                200,
              );
            }
            if (isB && req.url.path.contains('tt999%3A1%3A2')) {
              return http.Response(
                jsonEncode({
                  'streams': [
                    {
                      'name': 'AddonB 1080p',
                      'url': 'https://cdn.b/ep2.mp4',
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response('{"streams": []}', 200);
          }),
        ),
        secrets: _MemSecrets(),
        streamsTtl: Duration.zero,
      );
      final addonA = await manager.install('https://a.example/addon');
      await manager.install('https://b.example/addon');
      final stremioProvider = StremioProvider(manager);
      final prefs = PlaybackPrefs();
      await prefs.setCacheNextEpisodeEarly(true);
      final backend = _FakeBackend();
      final service = PlaybackPrefetchService(
        prefs: prefs,
        stremioProvider: stremioProvider,
        titlePrefs: TitlePrefsStore(),
        runInBackground: <T>(fn) => fn(),
      )..registerBackend(backend);

      final ref1 = StremioRef(
        installationId: addonA.id,
        type: 'series',
        itemId: 'tt999',
        videoId: 'tt999:1:1',
      );
      final ref2 = ref1.withVideo('tt999:1:2');

      final ep1Sources = await stremioProvider.getVideoSources(
        ref1.encode(),
        fast: true,
      );
      addonBRequests.clear();

      // 1. Same-server / bingeGroup hit: AddonB MUST NOT be queried.
      final ep2Same = await service.prefetchNextEpisode(
        sourceId: stremioSourceId,
        nextEpisodeUrl: ref2.encode(),
        currentEpisodeUrl: ref1.encode(),
        showUrl: ref1.withVideo(null).encode(),
        activeSource: ep1Sources.first,
      );
      expect(ep2Same, hasLength(1));
      expect(ep2Same.single.url, 'https://cdn.a/ep2.mp4');
      expect(addonBRequests, isEmpty);
      expect(backend.calls.last.slot, PrecacheSlot.next);
      expect(backend.calls.last.seconds, inInclusiveRange(4, 10));

      // 2. Fallback when AddonA lacks ep2: AddonB IS queried.
      service.invalidate(
        sourceId: stremioSourceId,
        episodeUrl: ref2.encode(),
      );
      addonAHasEp2 = false;
      final ep2Fallback = await service.prefetchNextEpisode(
        sourceId: stremioSourceId,
        nextEpisodeUrl: ref2.encode(),
        currentEpisodeUrl: ref1.encode(),
        showUrl: ref1.withVideo(null).encode(),
        activeSource: ep1Sources.first,
      );
      expect(ep2Fallback, hasLength(1));
      expect(ep2Fallback.single.url, 'https://cdn.b/ep2.mp4');
      expect(addonBRequests, isNotEmpty);
    },
  );

  test(
    'Z-Mode same-server chaining uses sourcesFrom(fast: true) without sweep and supports early trigger',
    () async {
      final prefs = PlaybackPrefs();
      final resolver = _FakePlaybackResolver();
      resolver.winners['zm://anime/mal:269/ep/1'] = 'cs:AniKoto';
      final backend = _FakeBackend();
      final service = PlaybackPrefetchService(
        prefs: prefs,
        playbackResolver: resolver,
        runInBackground: <T>(fn) => fn(),
      )..registerBackend(backend);

      // Initial startup (<20s) or low buffer (<15s) or active buffering must NOT trigger early preheat.
      await prefs.setCacheNextEpisodeEarly(true);
      expect(
        service.shouldPreheatNextEpisode(
          positionMs: 12000,
          durationMs: 1440000,
          bufferedAheadMs: 18000,
        ),
        isFalse,
      );
      expect(
        service.shouldPreheatNextEpisode(
          positionMs: 22000,
          durationMs: 1440000,
          bufferedAheadMs: 5000,
        ),
        isFalse,
      );
      expect(
        service.shouldPreheatNextEpisode(
          positionMs: 25000,
          durationMs: 1440000,
          bufferedAheadMs: 18000,
          isBuffering: true,
        ),
        isFalse,
      );
      expect(
        service.shouldPreheatNextEpisode(
          positionMs: 22000,
          durationMs: 1440000,
          bufferedAheadMs: 16000,
        ),
        isTrue,
      );

      // Ep 1 -> Ep 2: must call sourcesFrom('cs:AniKoto', fast: true) and ZERO sweep.
      final ep2 = await service.prefetchNextEpisode(
        sourceId: ZmodeIds.sourceId,
        nextEpisodeUrl: 'zm://anime/mal:269/ep/2',
        currentEpisodeUrl: 'zm://anime/mal:269/ep/1',
        showUrl: 'zm://anime/mal:269',
      );
      expect(ep2.single.url, contains('/ep/2.mp4'));
      expect(resolver.sourcesFromCalls.last, (
        'zm://anime/mal:269/ep/2',
        'cs:AniKoto',
        true,
      ));
      expect(resolver.sweepCalls, isEmpty);

      // Ep 2 -> Ep 3: PlaybackResolver.resolvedSourceId(ep2) is still null
      // (read-only sourcesFrom), yet service remembers 'cs:AniKoto' for chaining!
      expect(resolver.resolvedSourceId('zm://anime/mal:269/ep/2'), isNull);
      final ep3 = await service.prefetchNextEpisode(
        sourceId: ZmodeIds.sourceId,
        nextEpisodeUrl: 'zm://anime/mal:269/ep/3',
        currentEpisodeUrl: 'zm://anime/mal:269/ep/2',
        showUrl: 'zm://anime/mal:269',
      );
      expect(ep3.single.url, contains('/ep/3.mp4'));
      expect(resolver.sourcesFromCalls.last, (
        'zm://anime/mal:269/ep/3',
        'cs:AniKoto',
        true,
      ));
      expect(resolver.sweepCalls, isEmpty);

      // Fallback ONLY when active server returns empty for Ep 2.
      service.invalidate(
        sourceId: ZmodeIds.sourceId,
        episodeUrl: 'zm://anime/mal:269/ep/2',
      );
      resolver.ep2SameServerEmpty = true;
      final fallback = await service.prefetchNextEpisode(
        sourceId: ZmodeIds.sourceId,
        nextEpisodeUrl: 'zm://anime/mal:269/ep/2',
        currentEpisodeUrl: 'zm://anime/mal:269/ep/1',
        showUrl: 'zm://anime/mal:269',
      );
      expect(fallback.single.url, 'https://fallback.cdn/ep.mp4');
      expect(resolver.sweepCalls, [('zm://anime/mal:269/ep/2', true)]);
    },
  );

  test(
    'Title-open prefetch pins matchedSourceId without sweeping and falls back only when empty',
    () async {
      final prefs = PlaybackPrefs();
      final resolver = _FakePlaybackResolver();
      final backend = _FakeBackend();
      final service = PlaybackPrefetchService(
        prefs: prefs,
        playbackResolver: resolver,
        runInBackground: <T>(fn) => fn(),
      )..registerBackend(backend);

      await service.prefetchTitleEpisode(
        sourceId: ZmodeIds.sourceId,
        episodeUrl: 'zm://anime/mal:269/ep/1',
        showUrl: 'zm://anime/mal:269',
        matchedSourceId: 'cs:AniKoto',
      );
      expect(resolver.sourcesFromCalls, [
        ('zm://anime/mal:269/ep/1', 'cs:AniKoto', true),
      ]);
      expect(resolver.sweepCalls, isEmpty);

      // Empty pinned source -> falls back to resolveForPlayback.
      resolver.ep2SameServerEmpty = true;
      await service.prefetchTitleEpisode(
        sourceId: ZmodeIds.sourceId,
        episodeUrl: 'zm://anime/mal:269/ep/2',
        showUrl: 'zm://anime/mal:269',
        matchedSourceId: 'cs:AniKoto',
      );
      expect(resolver.sweepCalls, [('zm://anime/mal:269/ep/2', true)]);
    },
  );

  test(
    'Normalized serverName locking, Stremio HTTP-only pre-cache, and auto-select first playable link',
    () async {
      final prefs = PlaybackPrefs();
      final service = PlaybackPrefetchService(
        prefs: prefs,
        runInBackground: <T>(fn) => fn(),
      );
      const sources = [
        VideoSource(
          url: 'https://cdn.example/mega-1080.mp4',
          label: 'MegaCloud · 1080p [Sub]',
          quality: '1080p',
          kind: AudioKind.sub,
        ),
        VideoSource(
          url: 'https://cdn.example/vid-720.mp4',
          label: 'Vidstream-1 · 720p [Sub]',
          quality: '720p',
          kind: AudioKind.sub,
        ),
      ];

      // Active server "Vidstream-1 [Sub]" matches normalized "Vidstream-1 · 720p [Sub]" even when MegaCloud is higher resolution.
      final sticky = service.pickPredictedSource(
        sources: sources,
        sourceId: 'cs:AniKoto',
        episodeUrl: 'zm://anime/mal:38000/ep/2',
        serverName: 'Vidstream-1 [Sub]',
      );
      expect(sticky?.url, 'https://cdn.example/vid-720.mp4');

      // When active server is missing, falls back to next best on the same extension.
      final nextBest = service.pickPredictedSource(
        sources: sources,
        sourceId: 'cs:AniKoto',
        episodeUrl: 'zm://anime/mal:38000/ep/2',
        serverName: 'MissingServer [Sub]',
      );
      expect(nextBest?.url, 'https://cdn.example/mega-1080.mp4');

      // Stremio HTTP-only & auto-select first playable skips magnets/torrents when allowTorrent is false.
      const stremioMixed = [
        VideoSource(
          url: 'magnet:?xt=urn:btih:deadbeef',
          label: 'Torrentio 4K',
          container: SourceContainer.torrent,
        ),
        VideoSource(
          url: 'https://debrid.cdn/stream.mp4',
          label: 'Torrentio Cached 1080p',
          container: SourceContainer.mp4,
        ),
      ];
      final firstHttp = PlaybackPrefetchService.pickFirstPlayableSource(
        stremioMixed,
        allowTorrent: false,
        preferHttpOnly: true,
      );
      expect(firstHttp?.url, 'https://debrid.cdn/stream.mp4');

      await prefs.setAutoSelectFirstPrefetchedLink(true);
      final autoPicked = service.pickPredictedSource(
        sources: sources,
        sourceId: 'cs:AniKoto',
        episodeUrl: 'zm://anime/mal:38000/ep/1',
      );
      expect(autoPicked?.url, 'https://cdn.example/mega-1080.mp4');

      await prefs.setPrefetchNextEpisode(true);
      await prefs.setCacheNextEpisodeEarly(true);
      expect(
        service.shouldPreheatNextEpisode(
          positionMs: 25000,
          durationMs: 1400000,
          bufferedAheadMs: 16000,
          isPlaying: true,
          isBuffering: false,
        ),
        isTrue,
      );
      expect(
        service.shouldPreheatNextEpisode(
          positionMs: 25000,
          durationMs: 1400000,
          bufferedAheadMs: 5000,
          isPlaying: true,
          isBuffering: false,
        ),
        isFalse,
      );
      await prefs.setCacheNextEpisodeEarly(false);
      expect(
        service.shouldPreheatNextEpisode(
          positionMs: 1100000,
          durationMs: 1400000,
          bufferedAheadMs: 10000,
          isPlaying: true,
          isBuffering: false,
          inOutro: true,
        ),
        isTrue,
      );
    },
  );

  test('a failed in-flight lookup does not fail Play; it resolves fresh', () async {
    final service = PlaybackPrefetchService(
      prefs: PlaybackPrefs(),
      titlePrefs: TitlePrefsStore(),
      runInBackground: <T>(fn) => fn(),
    );
    final gate = Completer<void>();
    // First caller's lookup fails once the gate opens.
    Object? firstOutcome;
    final first = () async {
      try {
        await service.resolveOrJoin(
          sourceId: 'src',
          episodeUrl: 'ep1',
          freshResolve: () async {
            await gate.future;
            throw StateError('source down');
          },
        );
      } catch (e) {
        firstOutcome = e;
      }
    }();
    await Future<void>.delayed(Duration.zero);
    // Play joins that running lookup, then must fall back to its own.
    var fresh = 0;
    final play = service.resolveOrJoin(
      sourceId: 'src',
      episodeUrl: 'ep1',
      freshResolve: () async {
        fresh++;
        return [const VideoSource(url: 'https://cdn.example/a.mp4', label: 'a')];
      },
    );
    gate.complete();
    final resolved = await play;
    await first;
    expect(firstOutcome, isA<StateError>()); // the original caller still sees it
    expect(fresh, 1);
    expect(resolved.single.url, 'https://cdn.example/a.mp4');
  });
}
