// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/episode.dart';
import '../models/home_section.dart';
import '../models/media_detail.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import '../models/video_source.dart';
import '../provider/base_provider.dart';
import 'nuvio_anime_mapping.dart';
import 'nuvio_manager.dart';
import 'nuvio_models.dart';
import 'nuvio_runtime.dart';

class NuvioProvider implements BaseProvider {
  NuvioProvider({
    required NuvioManager manager,
    required NuvioRuntime runtime,
    required Future<List<Episode>> Function(String tmdbId) tvEpisodes,
    String? Function()? tmdbApiKey,
    NuvioAnimeLookup? animeLookup,
    this.sourceId = nuvioSourceId,
  }) : _manager = manager,
       _runtime = runtime,
       _tvEpisodes = tvEpisodes,
       _tmdbApiKey = tmdbApiKey,
       _animeLookup = animeLookup;

  final NuvioManager _manager;
  final NuvioRuntime _runtime;
  final _recentSuccess = <String, ({Duration elapsed, DateTime at})>{};
  final DateTime Function() _now = DateTime.now;
  final Future<List<Episode>> Function(String tmdbId) _tvEpisodes;
  final String? Function()? _tmdbApiKey;

  final NuvioAnimeLookup? _animeLookup;

  @override
  final String sourceId;

  NuvioProvider forSource(String id) => id == sourceId
      ? this
      : NuvioProvider(
          manager: _manager,
          runtime: _runtime,
          tvEpisodes: _tvEpisodes,
          tmdbApiKey: _tmdbApiKey,
          animeLookup: _animeLookup,
          sourceId: id,
        );

  @override
  String get displayName => 'Nuvio Plugins';

  static const _animePrefix = 'nuvio://anime/';
  static String animeRef(String id) => '$_animePrefix$id';
  static String movieRef(String tmdbId) => 'nuvio://movie/$tmdbId';
  static String showRef(String tmdbId) => 'nuvio://tv/$tmdbId';
  static String episodeRef(String tmdbId, int season, int episode) =>
      '${showRef(tmdbId)}/$season/$episode';

  static final _ref = RegExp(
    r'^nuvio://(movie|tv)/([1-9][0-9]*)(?:/([0-9]+)/([1-9][0-9]*))?$',
  );

  static NuvioQuery? parseRef(String url) {
    final match = _ref.firstMatch(url);
    if (match == null || match.end != url.length) return null;
    final type = match[1]!;
    final tmdbId = match[2]!;
    final rawSeason = match[3];
    if (rawSeason == null) return NuvioQuery(tmdbId: tmdbId, mediaType: type);
    final season = int.tryParse(rawSeason);
    final episode = int.tryParse(match[4]!);
    if (type != 'tv' || season == null || episode == null) return null;
    return NuvioQuery(
      tmdbId: tmdbId,
      mediaType: type,
      season: season,
      episode: episode,
    );
  }

  @override
  Future<ProviderInfo> getInfo() async => ProviderInfo(
    name: displayName,
    lang: '',
    baseUrl: '',
    type: ProviderType.movie,
  );

  @override
  Future<List<HomeSection>?> getHome({String category = 'sub'}) async => null;

  @override
  Future<List<MediaItem>> popular({
    String category = 'sub',
    int dateRange = 7,
    int page = 1,
  }) async => [];

  @override
  Future<List<MediaItem>> search(
    String query,
    int page, {
    String category = '',
  }) async => [];

  @override
  Future<MediaDetail> getDetail(String url, {String category = 'sub'}) async {
    if (url.startsWith(_animePrefix)) {
      final id = url.substring(_animePrefix.length);
      if (isNuvioAnimeId(id)) {
        return MediaDetail(
          id: id,
          title: '',
          url: url,
          type: ProviderType.anime,
          sourceId: sourceId,
          episodes: await getEpisodes(url, category: category),
        );
      }
    }
    // A pinned movie or show: the catalogue owns the title and artwork, so
    // hand back just the episode list and let Detail merge it in.
    final query = parseRef(url);
    if (query != null && query.episode == null) {
      return MediaDetail(
        id: query.tmdbId,
        title: '',
        url: url,
        type: ProviderType.movie,
        sourceId: sourceId,
        episodes: await getEpisodes(url, category: category),
      );
    }
    throw UnsupportedError('Nuvio uses catalogue metadata.');
  }

  @override
  Future<List<Episode>> getEpisodes(
    String url, {
    String category = 'sub',
  }) async {
    if (url.startsWith(_animePrefix)) {
      return _animeEpisodes(url.substring(_animePrefix.length));
    }
    final query = parseRef(url);
    if (query == null || query.episode != null) return [];
    final id = query.tmdbId;
    if (query.mediaType == 'movie') {
      return [Episode(id: id, title: '', number: 1, url: movieRef(id))];
    }
    final episodes = await _tvEpisodes(id);
    return [
      for (final ep in episodes)
        if (seasonEpisodeOf(episodes, ep) case final int withinSeason)
          Episode(
            id: ep.id,
            title: ep.title,
            number: ep.number,
            url: episodeRef(id, ep.season!, withinSeason),
            date: ep.date,
            thumbnail: ep.thumbnail,
            filler: ep.filler,
            season: ep.season,
            description: ep.description,
            metaTitle: ep.metaTitle,
            scanlator: ep.scanlator,
            rating: ep.rating,
            runtimeMinutes: ep.runtimeMinutes,
            unavailable: ep.unavailable,
          ),
    ];
  }

  Future<List<Episode>> _animeEpisodes(String id) async {
    final lookup = _animeLookup;
    if (lookup == null) return [];
    final data = await loadNuvioAnimeMapping(id, lookup);
    final movie = parseNuvioAnimeMapping(data, flatEpisode: null);
    if (movie != null) return getEpisodes(movieRef(movie.tmdbId));
    if (data is! Map || data['episodes'] is! Map) return [];
    var last = 0;
    for (final key in (data['episodes'] as Map).keys) {
      final number = int.tryParse('$key');
      if (number != null &&
          number > last &&
          number <= 10000 &&
          parseNuvioAnimeMapping(data, flatEpisode: number) != null) {
        last = number;
      }
    }
    return List.generate(last, (index) {
      final number = index + 1;
      final query = parseNuvioAnimeMapping(data, flatEpisode: number);
      return Episode(
        id: '$number',
        title: 'Episode $number',
        number: number.toDouble(),
        url: query == null
            ? ''
            : episodeRef(query.tmdbId, query.season!, query.episode!),
        unavailable: query == null ? 'No Nuvio episode mapping' : null,
      );
    });
  }

  @override
  Future<List<VideoSource>> getVideoSources(
    String episodeUrl, {
    bool fast = false,
  }) async {
    final query = parseRef(episodeUrl);
    if (query == null || (query.mediaType == 'tv' && query.episode == null)) {
      return [];
    }
    final scrapers = orderScrapers(
      _manager.targetScrapersFor(query.mediaType, sourceId),
    );
    if (scrapers.isEmpty) return [];

    final cancel = fast ? CancelToken() : null;
    final winner = Completer<List<VideoSource>>();
    final results = Future.wait([
      for (final scraper in scrapers)
        _scrape(scraper, query, cancel).then((links) {
          if (fast && links.isNotEmpty && !winner.isCompleted) {
            winner.complete(links);
            cancel?.cancel();
          }
          return links;
        }),
    ]);
    if (fast) {
      return _dedupe(
        await Future.any([
          winner.future,
          results.then((groups) => groups.expand((links) => links)),
        ]),
      );
    }
    return _dedupe((await results).expand((links) => links));
  }

  Future<List<VideoSource>> getLinkSheetSources(
    NuvioQuery query,
    CancelToken cancel, {
    String? target,
  }) async {
    final groups = await Future.wait([
      for (final scraper in orderScrapers(
        _manager.targetScrapersFor(query.mediaType, target ?? sourceId),
      ))
        _scrape(
          scraper,
          query,
          cancel,
          reportFailure: true,
        ).then<List<VideoSource>?>(
          (links) => links,
          onError: (Object _) => null,
        ),
    ]);
    if (cancel.isCancelled) return [];
    final links = _dedupe(
      groups.whereType<List<VideoSource>>().expand((group) => group),
    );
    if (links.isEmpty && groups.contains(null)) {
      throw StateError('Plugin scrape failed');
    }
    return links;
  }

  /// Scrapers that delivered recently go first, fastest first; the rest keep
  /// manifest order. Entries expire after ten minutes and the map is bounded.
  List<NuvioScraper> orderScrapers(List<NuvioScraper> scrapers) {
    final cutoff = _now().subtract(const Duration(minutes: 10));
    _recentSuccess.removeWhere((_, hit) => hit.at.isBefore(cutoff));
    final first = {
      for (var i = 0; i < scrapers.length; i++) scrapers[i].uid: i,
    };
    return [...scrapers]..sort((a, b) {
      final x = _recentSuccess[a.uid];
      final y = _recentSuccess[b.uid];
      if (x != null && y == null) return -1;
      if (x == null && y != null) return 1;
      if (x != null && y != null) {
        final speed = x.elapsed.compareTo(y.elapsed);
        if (speed != 0) return speed;
      }
      return first[a.uid]!.compareTo(first[b.uid]!);
    });
  }

  void _recordSuccess(String uid, Duration elapsed) {
    _recentSuccess.remove(uid);
    _recentSuccess[uid] = (elapsed: elapsed, at: _now());
    if (_recentSuccess.length > 128) {
      _recentSuccess.remove(_recentSuccess.keys.first);
    }
  }

  Future<List<VideoSource>> _scrape(
    NuvioScraper scraper,
    NuvioQuery query,
    CancelToken? cancel, {
    bool reportFailure = false,
  }) async {
    try {
      final code = await _manager.scriptOf(scraper.uid);
      if (cancel?.isCancelled ?? false) return [];
      if (code == null) throw StateError('Plugin script unavailable');
      final run = reportFailure ? _runtime.runForLinkSheet : _runtime.run;
      final timer = Stopwatch()..start();
      final streams = await run(
        code: code,
        scraperUid: scraper.uid,
        query: query,
        declaredTypes: scraper.supportedTypes,
        settings: _manager.settingsOf(scraper.uid),
        tmdbApiKey: _tmdbApiKey?.call(),
        cancel: cancel,
      );
      if (streams == null) throw StateError('Plugin scrape failed');
      if (streams.isNotEmpty) _recordSuccess(scraper.uid, timer.elapsed);
      return [
        for (final stream in streams)
          nuvioToVideoSource(stream, scraperName: scraper.name),
      ];
    } catch (_) {
      if (reportFailure) rethrow;
      return [];
    }
  }

  List<VideoSource> _dedupe(Iterable<VideoSource> links) {
    final byUrl = <String, List<VideoSource>>{};
    final result = <VideoSource>[];
    for (final link in links) {
      final matches = byUrl.putIfAbsent(link.url, () => []);
      if (matches.any((other) => mapEquals(other.headers, link.headers))) {
        continue;
      }
      matches.add(link);
      result.add(link);
    }
    return result;
  }
}

VideoSource nuvioToVideoSource(NuvioStream s, {required String scraperName}) {
  final path = Uri.tryParse(s.url)?.path.toLowerCase() ?? '';
  return VideoSource(
    url: s.url,
    quality: s.quality,
    label: [
      scraperName,
      s.quality,
      s.size,
      s.language,
    ].whereType<String>().where((value) => value.isNotEmpty).join(' • '),
    headers: s.headers,
    container: path.endsWith('.m3u8')
        ? SourceContainer.hls
        : path.endsWith('.mp4')
        ? SourceContainer.mp4
        : SourceContainer.unknown,
    subtitles: [
      for (final sub in s.subtitles)
        Subtitle(
          url: sub.url,
          lang: sub.language,
          label: sub.name ?? sub.language,
          providerName: scraperName,
        ),
    ],
  );
}
