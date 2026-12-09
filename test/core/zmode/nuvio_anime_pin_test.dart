import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/playback/source_health_store.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/zmode/match_store.dart';
import 'package:watch_app/core/zmode/playback_resolver.dart';
import 'package:watch_app/core/zmode/source_matcher.dart';
import 'package:watch_app/core/zmode/source_order_prefs.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:watch_app/core/zmode/zmode_module.dart';
import 'package:watch_app/core/zmode/zmode_source_prefs.dart';

const show = ZCanonical(ZKind.anime, 'mal:42');
const title = 'Example Series';
const normal = (id: 'existing', name: 'Existing source');
final nuvio = (id: nuvioScraperSourceId('one'), name: 'Scraper One');

class _Sources implements SourceRepository {
  bool enabled = false;
  bool mappable = true;
  late final provider = NuvioProvider(
    manager: NuvioManager(dio: Dio()),
    runtime: NuvioRuntime(
      fetch: (_) async => throw StateError('Unexpected fetch'),
    ),
    tvEpisodes: (_) async => [],
    animeLookup: (_, _) async => mappable
        ? {
            'mappings': {'themoviedb_id': 99},
            'episodes': {
              '1': {'seasonNumber': 1, 'episodeNumber': 1},
              '4': {'seasonNumber': 2, 'episodeNumber': 1},
            },
          }
        : null,
  );
  bool yieldsStreams = true;
  final calls = <(String operation, String? id, String input)>[];

  @override
  List<({String id, String name})> get pickableSources => [
    if (enabled) nuvio,
    normal,
  ];

  @override
  List<({String id, String name})> get loadedSources => [normal];

  @override
  bool hasSource(String id) => id == normal.id || (id == nuvio.id && enabled);

  @override
  String displayName(String id) => id == nuvio.id ? nuvio.name : normal.name;

  @override
  Future<bool> ensureSourceLoaded(String id) async => hasSource(id);

  @override
  Future<List<MediaItem>> search(
    String q, {
    String category = 'sub',
    String? sourceId,
  }) async {
    calls.add(('search', sourceId, q));
    return [
      if (sourceId == normal.id)
        const MediaItem(
          id: 'show',
          title: title,
          url: 'https://existing.test/show',
          type: ProviderType.movie,
          sourceId: 'existing',
        ),
    ];
  }

  @override
  Future<List<Episode>> episodes(
    String url, {
    String category = 'sub',
    String? sourceId,
  }) async {
    calls.add(('episodes', sourceId, url));
    if (sourceId == nuvio.id) return provider.getEpisodes(url);

    return [
      for (var episode = 1; episode <= 5; episode++)
        Episode(
          id: '$episode',
          title: 'Episode $episode',
          number: episode.toDouble(),
          season: episode <= 3 ? 1 : 2,
          url: sourceId == nuvio.id
              ? NuvioProvider.episodeRef(
                  '42',
                  episode <= 3 ? 1 : 2,
                  episode <= 3 ? episode : episode - 3,
                )
              : 'https://existing.test/episode/$episode',
        ),
    ];
  }

  @override
  Future<List<VideoSource>> sources(
    String episodeUrl, {
    String? sourceId,
    bool fast = false,
  }) async {
    calls.add(('sources', sourceId, episodeUrl));
    if (!hasSource(sourceId!)) throw StateError('Source unavailable');
    if (sourceId == nuvio.id && !yieldsStreams) return [];
    return [VideoSource(url: 'https://video.test/$sourceId')];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late _Sources sources;
  late MatchStore store;
  late ZSourcePrefs prefs;
  late SourceMatcher matcher;
  late PlaybackResolver resolver;
  final episode = ZmodeIds.episodeUrl(show, 4);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nuvio_seams_');
    Hive.init(dir.path);
    await SourceHealthStore.init();
    store = await MatchStore.open();
    prefs = await ZSourcePrefs.open();
    sources = _Sources();
    sl.registerSingleton<SourceRepository>(sources);
    sl.registerSingleton<SourceOrderPrefs>(await SourceOrderPrefs.open());
    matcher = SourceMatcher(
      sources: sources,
      store: store,
      prefs: prefs,
      candidates: orderedCandidates,
    );
    resolver = PlaybackResolver(
      matcher: matcher,
      sources: sources,
      store: store,
      prefs: prefs,
      health: SourceHealthStore(),
      candidates: orderedCandidates,
    )..bindTitleLookup((_) async => (title: title, alt: null, malId: null));
  });

  tearDown(() async {
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'anime pin resolves flat episode four to a mapped series episode',
    () async {
      final before = orderedCandidates(ZKind.anime);
      sources.enabled = true;
      expect(orderedCandidates(ZKind.anime), before);
      await matcher.pinTitleToSource(show, nuvio.id, title: title);
      final result = await resolver.resolveForPlayback(episode);
      expect(result.match.sourceId, nuvio.id);
      expect(
        sources.calls,
        contains(('sources', nuvio.id, 'nuvio://tv/99/2/1')),
      );
      expect(sources.calls.map((call) => call.$2).toSet(), {nuvio.id});
    },
  );

  test(
    'an unmappable anime pin fails without querying other sources',
    () async {
      sources.enabled = true;
      sources.mappable = false;
      await matcher.pinTitleToSource(show, nuvio.id, title: title);
      await expectLater(
        resolver.resolveForPlayback(episode),
        throwsA(isA<NoSourceMatch>()),
      );
      expect(sources.calls.map((call) => call.$2).toSet(), {nuvio.id});
    },
  );
}
