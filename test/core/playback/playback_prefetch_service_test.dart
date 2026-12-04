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

    await prefs.setAutoPrefetchOnTitleOpen(false);
    await prefs.setPrecachePrefetchedLink(false);
    await prefs.setPrefetchNextEpisode(false);
    await prefs.setCacheNextEpisodeEarly(true);

    final restored = PlaybackPrefs();
    expect(restored.autoPrefetchOnTitleOpen, isFalse);
    expect(restored.precachePrefetchedLink, isFalse);
    expect(restored.prefetchNextEpisode, isFalse);
    expect(restored.cacheNextEpisodeEarly, isTrue);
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

      // 2-5s pre-cache ran on title slot with <= 4MB cap.
      expect(backend.calls, hasLength(1));
      expect(backend.calls.single.slot, PrecacheSlot.title);
      expect(backend.calls.single.seconds, inInclusiveRange(2, 5));
      expect(backend.calls.single.maxBytes, lessThanOrEqualTo(4 * 1024 * 1024));

      // Disabling pre-cache toggle cancels immediately.
      await service.onPrecachePrefetchedLinkChanged(false);
      expect(backend.cancelled, contains(PrecacheSlot.title));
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
}
