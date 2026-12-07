import 'dart:async';

import 'package:dio/dio.dart';

import '../models/episode.dart';
import '../models/home_section.dart';
import '../models/media_detail.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import '../models/video_source.dart';
import '../provider/base_provider.dart';
import 'nuvio_manager.dart';
import 'nuvio_models.dart';
import 'nuvio_runtime.dart';
import 'nuvio_stream_parser.dart';

const String nuvioSourceId = 'nuvio';
const String nuvioScraperPrefix = 'nuvio:';
const String nuvioRepoPrefix = 'nuvio_repo:';

/// Structured result emitted by [NuvioProvider.testScraper] for the In-App
/// Plugin Tester UI.
class NuvioTestResult {
  const NuvioTestResult({
    required this.targetLabel,
    required this.tmdbId,
    required this.mediaType,
    this.season,
    this.episode,
    required this.streams,
    required this.rawStreamCount,
    required this.elapsed,
    this.logs = const [],
    this.error,
    this.timedOut = false,
    this.cancelled = false,
  });

  final String targetLabel;
  final String tmdbId;
  final String mediaType;
  final int? season;
  final int? episode;
  final List<NuvioParsedStream> streams;
  final int rawStreamCount;
  final Duration elapsed;
  final List<NuvioLogEntry> logs;
  final String? error;
  final bool timedOut;
  final bool cancelled;

  bool get ok => error == null && !timedOut && !cancelled;
}

/// Canonical TMDB coordinate passed to Nuvio plugins.
class NuvioTmdbQuery {
  const NuvioTmdbQuery({
    required this.tmdbId,
    required this.mediaType,
    this.season,
    this.episode,
  });

  final String tmdbId;
  final String mediaType; // 'movie' or 'tv'
  final int? season;
  final int? episode;
}

/// Integrates Nuvio JS scrapers as a parallel stream-fetching provider and
/// exposes single-scraper execution for the In-App Plugin Tester.
class NuvioProvider implements BaseProvider {
  NuvioProvider({required this.manager, required this.runtime});

  final NuvioManager manager;
  final NuvioRuntime runtime;

  @override
  String get sourceId => nuvioSourceId;

  @override
  String get displayName => 'Nuvio Plugins';

  @override
  Future<ProviderInfo> getInfo() async => const ProviderInfo(
    name: 'Nuvio Plugins',
    lang: 'multi',
    baseUrl: 'nuvio://plugins',
    type: ProviderType.movie,
    version: '1.0.0',
  );

  bool get hasEnabledScrapers => manager.enabledScrapers.isNotEmpty;

  /// Executes all enabled Nuvio scrapers matching [query.mediaType] in
  /// parallel. Empty/failing scrapers are never cached and never block others.
  Future<List<VideoSource>> fetchStreamsForTmdb(
    NuvioTmdbQuery query, {
    CancelToken? cancelToken,
    Duration? perScraperTimeout,
    void Function(List<VideoSource> batch)? onPartialStreams,
    String? specificScraperUid,
    String? specificRepoId,
  }) async {
    final normalizedType = normalizeNuvioMediaType(query.mediaType);
    final List<NuvioScraper> targets;
    if (specificScraperUid != null && specificScraperUid.isNotEmpty) {
      final one = manager.scraperByUid(specificScraperUid);
      if (one == null || !manager.globalEnabled || !one.enabled) {
        return const [];
      }
      targets = [one];
    } else if (specificRepoId != null && specificRepoId.isNotEmpty) {
      targets = manager
          .enabledScrapersForRepo(specificRepoId)
          .where((s) => s.supportsMediaType(normalizedType))
          .toList(growable: false);
    } else {
      targets = manager.enabledScrapersFor(normalizedType);
    }

    if (targets.isEmpty || (cancelToken?.isCancelled ?? false)) {
      return const [];
    }

    final collected = <VideoSource>[];
    final seen = <String>{};

    await Future.wait(
      targets.map((scraper) async {
        if (cancelToken?.isCancelled ?? false) return;
        final scriptCode = await manager.loadScript(
          scraper,
          cancelToken: cancelToken,
        );
        if (scriptCode == null ||
            scriptCode.isEmpty ||
            (cancelToken?.isCancelled ?? false)) {
          return;
        }

        final exec = await runtime.execute(
          scriptCode: scriptCode,
          tmdbId: query.tmdbId,
          mediaType: normalizedType,
          season: normalizedType == 'tv' ? (query.season ?? 1) : null,
          episode: normalizedType == 'tv' ? (query.episode ?? 1) : null,
          timeout: perScraperTimeout,
          cancelToken: cancelToken,
        );

        if (!exec.ok || exec.rawStreams.isEmpty) {
          return;
        }

        final parsed = NuvioStreamParser.toVideoSources(
          exec.rawStreams,
          scraperName: scraper.name,
          scraperUid: scraper.uid,
        );
        if (parsed.isEmpty) return;

        final added = <VideoSource>[];
        for (final src in parsed) {
          final key = '${src.url}|${src.headers ?? const {}}';
          if (seen.add(key)) {
            collected.add(src);
            added.add(src);
          }
        }
        if (added.isNotEmpty) {
          onPartialStreams?.call(added);
        }
      }),
    );

    return collected;
  }

  /// Runs a single installed scraper or remote `.js` script URL for the
  /// In-App Plugin Tester, preserving console logs, elapsed duration, and exact
  /// error details.
  Future<NuvioTestResult> testScraper({
    NuvioScraper? scraper,
    String? directScriptUrl,
    required String tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    CancelToken? cancelToken,
    Duration? timeout,
  }) async {
    final sw = Stopwatch()..start();
    final cleanId = tmdbId.trim();
    final normalizedType = normalizeNuvioMediaType(mediaType);
    final normSeason = normalizedType == 'tv' ? (season ?? 1) : null;
    final normEpisode = normalizedType == 'tv' ? (episode ?? 1) : null;
    final targetLabel = scraper?.name ?? (directScriptUrl?.trim() ?? 'Plugin');

    if (cleanId.isEmpty) {
      return NuvioTestResult(
        targetLabel: targetLabel,
        tmdbId: cleanId,
        mediaType: normalizedType,
        season: normSeason,
        episode: normEpisode,
        streams: const [],
        rawStreamCount: 0,
        elapsed: sw.elapsed,
        error: 'TMDB ID is required',
      );
    }

    String? scriptCode;
    try {
      if (scraper != null) {
        scriptCode = await manager.loadScript(
          scraper,
          cancelToken: cancelToken,
        );
      } else if (directScriptUrl != null && directScriptUrl.trim().isNotEmpty) {
        scriptCode = await manager.downloadScriptFromUrl(
          directScriptUrl.trim(),
          cancelToken: cancelToken,
        );
      }
    } catch (e) {
      return NuvioTestResult(
        targetLabel: targetLabel,
        tmdbId: cleanId,
        mediaType: normalizedType,
        season: normSeason,
        episode: normEpisode,
        streams: const [],
        rawStreamCount: 0,
        elapsed: sw.elapsed,
        error: e.toString(),
      );
    }

    if (scriptCode == null || scriptCode.trim().isEmpty) {
      return NuvioTestResult(
        targetLabel: targetLabel,
        tmdbId: cleanId,
        mediaType: normalizedType,
        season: normSeason,
        episode: normEpisode,
        streams: const [],
        rawStreamCount: 0,
        elapsed: sw.elapsed,
        error: 'Failed to load plugin JavaScript',
      );
    }

    final exec = await runtime.execute(
      scriptCode: scriptCode,
      tmdbId: cleanId,
      mediaType: normalizedType,
      season: normSeason,
      episode: normEpisode,
      timeout: timeout,
      cancelToken: cancelToken,
    );

    final parsedStreams = exec.ok
        ? NuvioStreamParser.parse(
            exec.rawStreams,
            scraperName: targetLabel,
            scraperUid: scraper?.uid,
          )
        : const <NuvioParsedStream>[];

    return NuvioTestResult(
      targetLabel: targetLabel,
      tmdbId: cleanId,
      mediaType: normalizedType,
      season: normSeason,
      episode: normEpisode,
      streams: parsedStreams,
      rawStreamCount: exec.rawStreams.length,
      elapsed: exec.elapsed,
      logs: exec.logs,
      error: exec.error,
      timedOut: exec.timedOut,
      cancelled: exec.cancelled,
    );
  }

  /// Direct [BaseProvider.getVideoSources] accepts an encoded `nuvio://` ref
  /// (`nuvio://movie/<tmdbId>` or `nuvio://tv/<tmdbId>/<season>/<episode>`).
  @override
  Future<List<VideoSource>> getVideoSources(
    String episodeUrl, {
    bool fast = false,
  }) async {
    final query = parseNuvioEpisodeRef(episodeUrl);
    if (query == null) return const [];
    return fetchStreamsForTmdb(query);
  }

  /// Parses `nuvio://<movie|tv>/<tmdbId>[/<season>/<episode>]`.
  static NuvioTmdbQuery? parseNuvioEpisodeRef(String ref) {
    final uri = Uri.tryParse(ref.trim());
    if (uri == null || uri.scheme != 'nuvio') return null;
    final mediaType = normalizeNuvioMediaType(uri.host);
    if (mediaType != 'movie' && mediaType != 'tv') return null;
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return null;
    final tmdbId = segs[0];
    if (mediaType == 'movie') {
      return NuvioTmdbQuery(tmdbId: tmdbId, mediaType: 'movie');
    }
    final season = segs.length >= 2 ? int.tryParse(segs[1]) ?? 1 : 1;
    final episode = segs.length >= 3 ? int.tryParse(segs[2]) ?? 1 : 1;
    return NuvioTmdbQuery(
      tmdbId: tmdbId,
      mediaType: 'tv',
      season: season,
      episode: episode,
    );
  }

  static String buildNuvioEpisodeRef({
    required String tmdbId,
    required String mediaType,
    int? season,
    int? episode,
  }) {
    final norm = normalizeNuvioMediaType(mediaType);
    if (norm == 'tv') {
      return 'nuvio://tv/$tmdbId/${season ?? 1}/${episode ?? 1}';
    }
    return 'nuvio://movie/$tmdbId';
  }

  // Nuvio scrapers do not expose catalog browse/search endpoints.
  @override
  Future<List<HomeSection>?> getHome({String category = 'sub'}) async => null;

  @override
  Future<List<MediaItem>> popular({
    String category = 'sub',
    int dateRange = 7,
    int page = 1,
  }) async => const [];

  @override
  Future<List<MediaItem>> search(
    String query,
    int page, {
    String category = '',
  }) async => const [];

  @override
  Future<MediaDetail> getDetail(String url, {String category = 'sub'}) =>
      Future.error(
        UnsupportedError('Nuvio plugins do not expose catalog details'),
      );

  @override
  Future<List<Episode>> getEpisodes(
    String url, {
    String category = 'sub',
  }) async => const [];
}
