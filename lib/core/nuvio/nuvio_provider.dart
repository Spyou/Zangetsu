import 'dart:async';

import 'package:dio/dio.dart';

import '../logging/app_logger.dart';
import '../models/episode.dart';
import '../models/home_section.dart';
import '../models/media_detail.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import '../models/video_source.dart';
import '../provider/base_provider.dart';
import '../provider/js_call_scheduler.dart';
import 'nuvio_manager.dart';
import 'nuvio_models.dart';
import 'nuvio_runtime.dart';
import 'nuvio_stream_parser.dart';

const String nuvioSourceId = 'nuvio';
const String nuvioScraperPrefix = 'nuvio:';
const String nuvioRepoPrefix = 'nuvio_repo:';

bool isNuvioSourceId(String id) =>
    id == nuvioSourceId ||
    id.startsWith(nuvioScraperPrefix) ||
    id.startsWith(nuvioRepoPrefix);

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
  NuvioProvider({
    required this.manager,
    NuvioRuntime? runtime,
    NuvioRuntime Function()? runtimeFactory,
  }) : assert(runtime != null || runtimeFactory != null),
       _runtime = runtime,
       _runtimeFactory = runtimeFactory;

  final NuvioManager manager;
  NuvioRuntime? _runtime;
  final NuvioRuntime Function()? _runtimeFactory;
  NuvioRuntime get runtime => _runtime ??= _runtimeFactory!();

  // Insertion order is recency. Keep only a small device-local history.
  final _recentSuccess = <String, ({Duration elapsed, DateTime at})>{};

  List<NuvioScraper> orderedRepoScrapers(String repoId, String mediaType) {
    final targets = manager.enabledScrapersForRepo(repoId)
        .where((scraper) => scraper.supportsMediaType(mediaType)).toList();
    final initialOrder = {for (var i = 0; i < targets.length; i++) targets[i].uid: i};
    final cutoff = DateTime.now().subtract(const Duration(minutes: 10));
    _recentSuccess.removeWhere((_, success) => success.at.isBefore(cutoff));
    targets.sort((a, b) {
      final left = _recentSuccess[a.uid];
      final right = _recentSuccess[b.uid];
      if (left != null && right == null) return -1;
      if (left == null && right != null) return 1;
      if (left != null && right != null) {
        final speed = left.elapsed.compareTo(right.elapsed);
        if (speed != 0) return speed;
        final recency = right.at.compareTo(left.at);
        if (recency != 0) return recency;
      }
      return initialOrder[a.uid]!.compareTo(initialOrder[b.uid]!);
    });
    return targets;
  }

  void _recordSuccess(String uid, Duration elapsed) {
    _recentSuccess.remove(uid);
    _recentSuccess[uid] = (elapsed: elapsed, at: DateTime.now());
    if (_recentSuccess.length > 128) {
      _recentSuccess.remove(_recentSuccess.keys.first);
    }
  }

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
    bool stopAfterFirstStreams = false,
    List<String>? scraperOrder,
    int offset = 0,
    int? limit,
  }) async {
    final stale = staleProviderCaller();
    if (currentProviderLane() == CallLane.background ||
        (stale?.call() ?? false) ||
        (cancelToken?.isCancelled ?? false)) {
      return const [];
    }
    final normalizedType = normalizeNuvioMediaType(query.mediaType);
    List<NuvioScraper> targets;
    if (specificScraperUid != null && specificScraperUid.isNotEmpty) {
      final one = manager.scraperByUid(specificScraperUid);
      if (one == null || !manager.globalEnabled || !one.enabled ||
          !one.supportsMediaType(normalizedType)) {
        return const [];
      }
      targets = [one];
    } else if (specificRepoId != null && specificRepoId.isNotEmpty) {
      targets = orderedRepoScrapers(specificRepoId, normalizedType);
      if (scraperOrder != null) {
        final eligible = {for (final scraper in targets) scraper.uid: scraper};
        targets = [
          for (final uid in scraperOrder.skip(offset < 0 ? 0 : offset)
              .take((limit ?? scraperOrder.length).clamp(0, scraperOrder.length)))
            ?eligible[uid],
        ];
      } else {
        targets = targets.skip(offset < 0 ? 0 : offset)
            .take((limit ?? targets.length).clamp(0, targets.length)).toList();
      }
    } else {
      targets = manager.enabledScrapersFor(normalizedType);
    }
    if (targets.isEmpty) return const [];

    final runToken = CancelToken();
    final collected = <VideoSource>[];
    final seen = <String>{};

    final pending = <VideoSource>[];
    Timer? flushTimer;
    (Object, StackTrace)? partialFailure;
    void flush() {
      flushTimer?.cancel();
      flushTimer = null;
      if ((stale?.call() ?? false) ||
          pending.isEmpty ||
          partialFailure != null ||
          runToken.isCancelled ||
          (cancelToken?.isCancelled ?? false)) {
        return;
      }
      final batch = List<VideoSource>.of(pending);
      pending.clear();
      try {
        onPartialStreams?.call(batch);
      } catch (error, stack) {
        partialFailure = (error, stack);
      }
    }

    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((_) {
        if (!runToken.isCancelled) runToken.cancel('sweep_closed');
      }));
    }
    bool isStillInstalled(NuvioScraper scraper) {
      final current = manager.scraperByUid(scraper.uid);
      return current != null &&
          current.enabled &&
          current.updatedAtMs == scraper.updatedAtMs;
    }

    void sourcesChanged() {
      if (!runToken.isCancelled &&
          (!manager.globalEnabled ||
              targets.any((scraper) => !isStillInstalled(scraper)))) {
        runToken.cancel('sources_changed');
      }
    }

    bool abandoned() => runToken.isCancelled || (stale?.call() ?? false);
    Future<void> scrape(NuvioScraper scraper) async {
      if (abandoned()) return;
      final config = manager.scraperConfig(scraper);
      final exec = await runtime.execute(
        userConfig: config,
        loadScript: (token) => manager.loadScript(scraper, cancelToken: token),
        tmdbId: query.tmdbId,
        mediaType: normalizedType,
        season: normalizedType == 'tv' ? (query.season ?? 1) : null,
        episode: normalizedType == 'tv' ? (query.episode ?? 1) : null,
        timeout: perScraperTimeout,
        captureLogs: false,
        cancelToken: runToken,
      );

      if (abandoned() || exec.cancelled) return;
      if (!exec.ok || exec.rawStreams.isEmpty) {
        var message = exec.error ?? 'No streams returned';
        final sensitiveKeys = scraper.settings.isEmpty
            ? config.keys
            : scraper.settings
                  .where((field) => field.type == NuvioSettingType.password)
                  .map((field) => field.key);
        for (final key in sensitiveKeys) {
          final value = config[key];
          if (value is String && value.isNotEmpty) {
            message = message.replaceAll(value, '[redacted]');
          }
        }
        final summary = message.split(RegExp(r'[\r\n]')).first;
        AppLogger.instance.log(
          '[nuvio] ${scraper.uid}: ${summary.length > 160 ? summary.substring(0, 160) : summary}',
          level: exec.ok ? 'I' : 'W',
        );
        return;
      }

      final parsed = NuvioStreamParser.toVideoSources(
        exec.rawStreams,
        scraperName: scraper.name,
        scraperUid: scraper.uid,
      );
      if (parsed.isEmpty) {
        AppLogger.instance.log('[nuvio] ${scraper.uid}: No usable streams');
        return;
      }
      _recordSuccess(scraper.uid, exec.elapsed);

      for (final src in parsed) {
        final key = '${src.url}|${src.headers ?? const {}}';
        if (seen.add(key)) {
          collected.add(src);
          if (onPartialStreams != null) pending.add(src);
        }
      }
      if (pending.isNotEmpty) {
        flushTimer ??= Timer(const Duration(milliseconds: 100), flush);
      }
    }

    manager.addListener(sourcesChanged);
    try {
      final workers = manager.maxConcurrentPlugins.clamp(1, targets.length);
      for (var start = 0; start < targets.length && !abandoned(); start += workers) {
        await Future.wait(targets.skip(start).take(workers).map(scrape));
        if (stopAfterFirstStreams && collected.isNotEmpty) break;
      }
      flush();
      if (partialFailure case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    } finally {
      flushTimer?.cancel();
      manager.removeListener(sourcesChanged);
    }

    return abandoned() || (cancelToken?.isCancelled ?? false)
        ? const []
        : collected;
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
      userConfig: scraper == null ? const {} : manager.scraperConfig(scraper),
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
