import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/playback/source_health_store.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/zmode/match_store.dart';
import 'package:watch_app/core/zmode/playback_resolver.dart';
import 'package:watch_app/core/zmode/source_matcher.dart';
import 'package:watch_app/core/zmode/source_order_prefs.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:watch_app/core/zmode/zmode_module.dart';
import 'package:watch_app/core/zmode/zmode_source_prefs.dart';

const show = ZCanonical(ZKind.tv, 'tmdb:42');
const title = 'Example Series';
const normal = (id: 'existing', name: 'Existing source');
const nuvio = (id: 'nuvio', name: 'Nuvio Plugins');

class _Sources implements SourceRepository {
  bool enabled = false;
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

  Future<void> seedPin([ZCanonical canonical = show]) => store.pin(
    canonical,
    SourceMatch(
      sourceId: nuvio.id,
      showId: canonical.id,
      showTitle: title,
      showUrl: NuvioProvider.showRef('42'),
      pinned: true,
    ),
  );

  test(
    'without a Nuvio repo, auto resolve uses the existing provider',
    () async {
      expect(orderedCandidates(ZKind.tv), [normal]);
      expect(matcher.pinnedSource(show), isNull);
      expect(
        (await resolver.resolveForPlayback(episode)).match.sourceId,
        normal.id,
      );
      expect(sources.calls.map((call) => call.$2).toSet(), {normal.id});
    },
  );

  test(
    'offers Nuvio for movies and TV while Auto Resolve never calls it',
    () async {
      sources.enabled = true;
      for (final kind in [ZKind.movie, ZKind.tv]) {
        expect(candidatesForKind(sources, kind), contains(nuvio));
        expect(orderedCandidates(kind), [normal]);
      }
      expect(candidatesForKind(sources, ZKind.anime), isNot(contains(nuvio)));
      expect(
        (await resolver.resolveForPlayback(episode)).match.sourceId,
        normal.id,
      );
      expect(sources.calls.map((call) => call.$2).toSet(), {normal.id});
    },
  );

  test(
    'matches the canonical directly and asks for season 2 episode 1',
    () async {
      sources.enabled = true;
      final pin = await matcher.pinTitleToSource(show, nuvio.id, title: title);
      expect(pin?.showUrl, 'nuvio://tv/42');
      expect(sources.calls, isEmpty);
      final result = await resolver.resolveForPlayback(episode);
      expect(result.episodeUrl, 'nuvio://tv/42/2/1');
      expect(
        sources.calls,
        contains(('sources', nuvio.id, 'nuvio://tv/42/2/1')),
      );
    },
  );

  test('matches an anime pin only as unavailable', () async {
    const anime = ZCanonical(ZKind.anime, 'tmdb:42');
    sources.enabled = true;
    await seedPin(anime);
    expect(await matcher.matchOn(anime, nuvio.id, title: title), isNull);
    expect(sources.calls, isEmpty);
  });

  test(
    'a pinned synthetic title with no streams throws NoSourceMatch and never substitutes',
    () async {
      sources.enabled = true;
      sources.yieldsStreams = false;
      await seedPin();
      await expectLater(
        resolver.resolveForPlayback(episode),
        throwsA(isA<NoSourceMatch>()),
      );
      expect(sources.calls.map((call) => call.$2).toSet(), {nuvio.id});
    },
  );

  test(
    'disabling Nuvio falls back to Auto Resolve even with a cached winner',
    () async {
      sources.enabled = true;
      await seedPin();
      expect(
        (await resolver.resolveForPlayback(episode)).match.sourceId,
        nuvio.id,
      );
      sources.enabled = false;
      sources.calls.clear();
      expect(matcher.pinnedSource(show), isNull);
      expect(
        (await resolver.sources(episode)).single.url,
        'https://video.test/existing',
      );
      expect(sources.calls.map((call) => call.$2).toSet(), {normal.id});
    },
  );

  test(
    'the filtered download sweep skips Nuvio even for a pinned title',
    () async {
      sources.enabled = true;
      await seedPin();
      final result = await resolver.resolveForPlayback(
        episode,
        accept: (_) => true,
      );
      expect(result.match.sourceId, normal.id);
      expect(sources.calls.map((call) => call.$2).toSet(), {normal.id});
    },
  );
}
