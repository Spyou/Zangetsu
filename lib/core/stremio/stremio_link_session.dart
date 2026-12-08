import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

import '../di/injector.dart';
import '../metadata/episode_metadata_service.dart';
import '../metadata/metadata_enrichment.dart';
import '../models/video_source.dart';
import '../nuvio/nuvio_models.dart';
import '../nuvio/nuvio_provider.dart';
import '../trailer/trailer_service.dart';
import 'stremio_manager.dart';
import 'stremio_ref.dart';

/// Optional metadata hints passed by callers (Detail / Player) when opening
/// Stremio links so Nuvio can resolve even addon-local Stremio items.
class StremioNuvioHints {
  const StremioNuvioHints({
    this.tmdbId,
    this.imdbId,
    this.malId,
    this.isTv,
    this.season,
    this.episode,
    this.title,
  });

  final int? tmdbId;
  final String? imdbId;
  final int? malId;
  final bool? isTv;
  final int? season;
  final int? episode;
  final String? title;
}

/// Extracts optional `(season, episode)` coordinates from [ref.videoId].
({int? season, int? episode}) parseStremioVideoCoords(StremioRef ref) {
  final videoId = ref.videoId?.trim();
  if (videoId == null || videoId.isEmpty || videoId == ref.itemId) {
    return (season: null, episode: null);
  }
  final prefix = '${ref.itemId}:';
  final tail = videoId.startsWith(prefix)
      ? videoId.substring(prefix.length)
      : videoId;
  final parts = tail.split(':').where((s) => s.isNotEmpty).toList();
  if (parts.length >= 2) {
    final s = int.tryParse(parts[parts.length - 2]);
    final e = int.tryParse(parts[parts.length - 1]);
    if (s != null && e != null) return (season: s, episode: e);
  }
  if (parts.length == 1) {
    final e = int.tryParse(parts.single);
    if (e != null) return (season: null, episode: e);
  }
  return (season: null, episode: null);
}

/// Resolves a [StremioRef] (TMDB, IMDb `tt...`, MAL, AniList, Kitsu, or
/// [hints]) into a canonical [NuvioTmdbQuery], or returns `null` when no valid
/// TMDB mapping exists.
Future<NuvioTmdbQuery?> resolveStremioNuvioQuery(
  StremioRef ref, {
  StremioNuvioHints? hints,
  MetadataEnrichment? enrichment,
  EpisodeMetadataService? episodeMeta,
}) async {
  if (isStremioChannelType(ref.type)) return null;
  final coords = parseStremioVideoCoords(ref);
  final rawSeason = hints?.season ?? coords.season;
  final effectiveSeason = (rawSeason != null && rawSeason > 0)
      ? rawSeason
      : null;
  final rawEpisode = hints?.episode ?? coords.episode;
  final effectiveEpisode = (rawEpisode != null && rawEpisode > 0)
      ? rawEpisode
      : null;

  int? tmdbId = (hints?.tmdbId != null && hints!.tmdbId! > 0)
      ? hints.tmdbId
      : null;
  if (tmdbId == null && ref.itemId.startsWith('tmdb:')) {
    tmdbId = int.tryParse(ref.itemId.substring(5).trim());
  }
  if (tmdbId != null && tmdbId > 0) {
    final isTv = hints?.isTv ?? !isStremioMovieType(ref.type);
    return NuvioTmdbQuery(
      tmdbId: tmdbId.toString(),
      mediaType: isTv ? 'tv' : 'movie',
      season: isTv ? (effectiveSeason ?? 1) : null,
      episode: isTv ? (effectiveEpisode ?? 1) : null,
    );
  }

  final metaEnrich =
      enrichment ??
      (sl.isRegistered<MetadataEnrichment>() ? sl<MetadataEnrichment>() : null);
  final rawImdb = RegExp(r'^tt\d+$').hasMatch(ref.itemId)
      ? ref.itemId
      : (hints?.imdbId?.trim());
  if (rawImdb != null && rawImdb.startsWith('tt') && metaEnrich != null) {
    final isTvHint =
        hints?.isTv ??
        (isStremioMovieType(ref.type)
            ? false
            : (ref.type.toLowerCase() == 'series' ? true : null));
    final found = await metaEnrich.resolveTmdbFromImdb(
      rawImdb,
      isTvHint: isTvHint,
    );
    if (found != null && found.id > 0) {
      return NuvioTmdbQuery(
        tmdbId: found.id.toString(),
        mediaType: found.isTv ? 'tv' : 'movie',
        season: found.isTv ? (effectiveSeason ?? 1) : null,
        episode: found.isTv ? (effectiveEpisode ?? 1) : null,
      );
    }
  }

  int? malId = (hints?.malId != null && hints!.malId! > 0)
      ? hints.malId
      : null;
  int? anilistId;
  int? kitsuId;
  if (ref.itemId.startsWith('mal:')) {
    malId ??= int.tryParse(ref.itemId.substring(4).trim());
  } else if (ref.itemId.startsWith('al:')) {
    anilistId = int.tryParse(ref.itemId.substring(3).trim());
  } else if (ref.itemId.startsWith('anilist:')) {
    anilistId = int.tryParse(ref.itemId.substring(8).trim());
  } else if (ref.itemId.startsWith('kitsu:')) {
    kitsuId = int.tryParse(ref.itemId.substring(6).trim());
  }

  if ((malId != null && malId > 0) ||
      (anilistId != null && anilistId > 0) ||
      (kitsuId != null && kitsuId > 0)) {
    final epMeta =
        episodeMeta ??
        (sl.isRegistered<EpisodeMetadataService>()
            ? sl<EpisodeMetadataService>()
            : null);
    if (epMeta == null) return null;
    final mapped = await epMeta.resolveAnimeTmdbMapping(
      malId: malId,
      anilistId: anilistId,
      kitsuId: kitsuId,
      flatEpisode: effectiveEpisode ?? 1,
    );
    if (mapped == null) return null;
    if (mapped.mediaType == 'movie') {
      return NuvioTmdbQuery(
        tmdbId: mapped.tmdbId.toString(),
        mediaType: 'movie',
      );
    }
    final mappedSeason = (mapped.season != null && mapped.season! > 0)
        ? mapped.season!
        : 1;
    final mappedEpisode = (mapped.episode != null && mapped.episode! > 0)
        ? mapped.episode!
        : 1;
    return NuvioTmdbQuery(
      tmdbId: mapped.tmdbId.toString(),
      mediaType: 'tv',
      season: effectiveSeason ?? mappedSeason,
      episode: (effectiveSeason != null && effectiveEpisode != null)
          ? effectiveEpisode
          : (effectiveEpisode ?? mappedEpisode),
    );
  }

  if (hints?.title != null &&
      hints!.title!.trim().isNotEmpty &&
      ref.type.toLowerCase() != 'anime' &&
      metaEnrich != null) {
    final isTv = hints.isTv ?? !isStremioMovieType(ref.type);
    final resolved = await metaEnrich.resolveTmdbId(hints.title!, null, isTv);
    if (resolved != null && resolved > 0) {
      return NuvioTmdbQuery(
        tmdbId: resolved.toString(),
        mediaType: isTv ? 'tv' : 'movie',
        season: isTv ? (effectiveSeason ?? 1) : null,
        episode: isTv ? (effectiveEpisode ?? 1) : null,
      );
    }
  }

  return null;
}

/// One playable row inside an addon group, carrying the complete stream so the
/// selected response is not resolved again.
class StremioLinkChoice {
  const StremioLinkChoice({
    required this.installationId,
    required this.ref,
    required this.stream,
    required this.label,
    this.inline = false,
  });

  final String installationId;
  final StremioRef ref;
  final StremioStream stream;
  final String label;
  final bool inline;
}

enum StremioLinkGroupState { pending, ready, empty, error, stale }

class StremioLinkGroup {
  const StremioLinkGroup({
    required this.installation,
    this.choices = const [],
    this.state = StremioLinkGroupState.pending,
    this.error,
    this.hasMore = false,
  });

  final StremioInstallation installation;
  final List<StremioLinkChoice> choices;
  final StremioLinkGroupState state;
  final String? error;
  final bool hasMore;

  bool get hasPlayable => choices.isNotEmpty;
}

/// One sheet's link collection. Owns the four-active-request cap and makes a
/// disposed session unable to emit or start queued work.
class StremioLinkSession {
  StremioLinkSession._(
    this._manager,
    this._ref, {
    required List<StremioStream> inlineStreams,
    required this.activeLimit,
    NuvioProvider? nuvioProvider,
    Future<NuvioTmdbQuery?> Function(StremioRef ref)? nuvioQueryResolver,
    StremioNuvioHints? nuvioHints,
  }) : _nuvio = nuvioProvider,
       _nuvioQueryResolver = nuvioQueryResolver,
       _nuvioHints = nuvioHints {
    final origin = _manager.byId(_ref.installationId);
    final eligible = _manager.enabled.where(
      (i) => i.supports('stream') && i.accepts(_ref.type, _ref.itemId),
    );
    final list = [...eligible];
    if (origin != null &&
        origin.enabled &&
        inlineStreams.isNotEmpty &&
        !list.any((i) => i.id == origin.id)) {
      list.insert(0, origin);
    }
    for (final installation in list) {
      _revisions[installation.id] = installation.revision;
      _groups[installation.id] = StremioLinkGroup(installation: installation);
      final isOrigin = installation.id == _ref.installationId;
      if (isOrigin && inlineStreams.isNotEmpty) {
        final choices = _choices(installation, inlineStreams, inline: true);
        _inline[installation.id] = choices;
        _groups[installation.id] = StremioLinkGroup(
          installation: installation,
          choices: choices,
          state: choices.isEmpty
              ? StremioLinkGroupState.empty
              : StremioLinkGroupState.ready,
        );
      }
      if (installation.supports('stream')) {
        _queue.add(installation);
      }
    }

    final nuvio = _nuvio;
    final nuvioScrapers = _eligibleNuvioScrapers(nuvio);
    if (nuvio != null && nuvioScrapers.isNotEmpty) {
      final revision = nuvio.manager.revision;
      if (nuvio.manager.groupByRepo) {
        final byRepo = <String, List<NuvioScraper>>{};
        for (final scraper in nuvioScrapers) {
          byRepo.putIfAbsent(scraper.repoId, () => <NuvioScraper>[]).add(
            scraper,
          );
        }
        final sortedRepoIds = byRepo.keys.toList()
          ..sort((a, b) {
            final nameA = nuvio.manager.repoById(a)?.name ?? a;
            final nameB = nuvio.manager.repoById(b)?.name ?? b;
            return nameA.toLowerCase().compareTo(nameB.toLowerCase());
          });
        for (final repoId in sortedRepoIds) {
          final scrapers = byRepo[repoId]!;
          final installation = _nuvioRepoInstallation(
            repoId,
            repo: nuvio.manager.repoById(repoId),
            scrapers: scrapers,
            revision: revision,
          );
          _revisions[installation.id] = revision;
          _groups[installation.id] = StremioLinkGroup(
            installation: installation,
          );
          _nuvioTasks[installation.id] = (
            repoId: repoId,
            scrapers: scrapers,
            installation: installation,
          );
        }
      } else {
        for (final scraper in nuvioScrapers) {
          final installation = _nuvioInstallation(
            scraper,
            revision: revision,
          );
          _revisions[installation.id] = revision;
          _groups[installation.id] = StremioLinkGroup(
            installation: installation,
          );
          _nuvioTasks[installation.id] = (
            repoId: null,
            scrapers: [scraper],
            installation: installation,
          );
        }
      }
    }

    _initialNuvioPending = _nuvioTasks.isNotEmpty;
    scheduleMicrotask(() {
      if (_disposed) return;
      for (final group in _groups.values) {
        if (group.hasPlayable) _controller.add(group);
      }
      _pump();
      if (_initialNuvioPending) unawaited(_loadInitialNuvioGroups());
      _finishIfIdle();
    });
  }

  static StremioLinkSession start(
    StremioManager manager,
    StremioRef ref, {
    List<StremioStream> inlineStreams = const [],
    int activeLimit = 4,
    NuvioProvider? nuvioProvider,
    Future<NuvioTmdbQuery?> Function(StremioRef ref)? nuvioQueryResolver,
    StremioNuvioHints? nuvioHints,
  }) {
    return StremioLinkSession._(
      manager,
      ref,
      inlineStreams: inlineStreams,
      activeLimit: activeLimit,
      nuvioProvider: nuvioProvider,
      nuvioQueryResolver: nuvioQueryResolver,
      nuvioHints: nuvioHints,
    );
  }

  final StremioManager _manager;
  final StremioRef _ref;
  final int activeLimit;
  final NuvioProvider? _nuvio;
  final Future<NuvioTmdbQuery?> Function(StremioRef ref)? _nuvioQueryResolver;
  final StremioNuvioHints? _nuvioHints;
  final CancelToken _nuvioCancelToken = CancelToken();
  final _nuvioTasks = <String, ({
    String? repoId,
    List<NuvioScraper> scrapers,
    StremioInstallation installation,
  })>{};
  final _nuvioOrders = <String, List<String>>{};
  final _nuvioOffsets = <String, int>{};
  Future<NuvioTmdbQuery?>? _nuvioQuery;
  final LinkedHashMap<String, StremioLinkGroup> _groups = LinkedHashMap();
  final Map<String, int> _revisions = {};
  final Map<String, List<StremioLinkChoice>> _inline = {};
  final List<StremioInstallation> _queue = [];
  final StreamController<StremioLinkGroup> _controller =
      StreamController<StremioLinkGroup>();
  final Completer<void> _done = Completer<void>();
  var _active = 0;
  var _initialNuvioPending = false;
  var _disposed = false;

  Stream<StremioLinkGroup> get groups => _controller.stream;

  List<StremioLinkGroup> get currentGroups =>
      List<StremioLinkGroup>.unmodifiable(_groups.values);

  Future<void> get done => _done.future;

  bool isCurrent(StremioLinkChoice choice) {
    if (_disposed) return false;
    if (choice.installationId.startsWith(nuvioRepoPrefix)) {
      final nuvio = _nuvio;
      if (nuvio == null ||
          !nuvio.manager.globalEnabled ||
          !nuvio.manager.enableInStremioMode) {
        return false;
      }
      final repoId = choice.installationId.substring(nuvioRepoPrefix.length);
      return nuvio.manager.enabledScrapersForRepo(repoId).isNotEmpty &&
          nuvio.manager.revision == _revisions[choice.installationId];
    }
    if (choice.installationId.startsWith(nuvioScraperPrefix)) {
      final nuvio = _nuvio;
      if (nuvio == null ||
          !nuvio.manager.globalEnabled ||
          !nuvio.manager.enableInStremioMode) {
        return false;
      }
      final uid = choice.installationId.substring(nuvioScraperPrefix.length);
      final scraper = nuvio.manager.scraperByUid(uid);
      return scraper != null &&
          scraper.enabled &&
          nuvio.manager.revision == _revisions[choice.installationId];
    }
    final current = _manager.byId(choice.installationId);
    return current != null &&
        current.enabled &&
        current.revision == _revisions[choice.installationId];
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _queue.clear();
    if (!_nuvioCancelToken.isCancelled) {
      _nuvioCancelToken.cancel('session_disposed');
    }
    if (!_done.isCompleted) _done.complete();
    _controller.close();
  }

  List<NuvioScraper> _eligibleNuvioScrapers(NuvioProvider? nuvio) {
    if (nuvio == null ||
        !nuvio.manager.globalEnabled ||
        !nuvio.manager.enableInStremioMode ||
        !nuvio.hasEnabledScrapers ||
        isStremioChannelType(_ref.type)) {
      return const [];
    }
    final lowerType = _ref.type.trim().toLowerCase();
    if (lowerType == 'anime') {
      return nuvio.manager.enabledScrapers;
    }
    final mediaType = isStremioMovieType(_ref.type) ? 'movie' : 'tv';
    return nuvio.manager.enabledScrapersFor(mediaType);
  }

  static StremioInstallation _nuvioRepoInstallation(
    String repoId, {
    NuvioRepo? repo,
    required List<NuvioScraper> scrapers,
    required int revision,
  }) {
    final repoName = (repo?.name.trim().isNotEmpty ?? false)
        ? repo!.name.trim()
        : repoId;
    final logo = scrapers
        .map((s) => s.logo)
        .firstWhere((l) => l != null && l.isNotEmpty, orElse: () => null);
    return StremioInstallation(
      id: '$nuvioRepoPrefix$repoId',
      name: 'Nuvio · $repoName',
      version: repo?.version ?? '1.0.0',
      manifestId: repo?.manifestUrl ?? repoId,
      types: const [],
      idPrefixes: const [],
      resources: const [],
      catalogs: const [],
      enabled: true,
      revision: revision,
      createdAt: 0,
      urlDigest: repoId,
      logo: logo,
    );
  }

  static StremioInstallation _nuvioInstallation(
    NuvioScraper scraper, {
    required int revision,
  }) => StremioInstallation(
    id: '$nuvioScraperPrefix${scraper.uid}',
    name: 'Nuvio · ${scraper.name}',
    version: scraper.version,
    manifestId: scraper.manifestId,
    types: const [],
    idPrefixes: const [],
    resources: const [],
    catalogs: const [],
    enabled: true,
    revision: revision,
    createdAt: 0,
    urlDigest: scraper.uid,
    logo: scraper.logo,
  );

  Future<void> _loadInitialNuvioGroups() async {
    // Queue one page per group, sharing the runtime's global worker cap.
    final ids = _nuvioTasks.keys.iterator;
    Future<void> load() async {
      while (!_disposed && ids.moveNext()) {
        await _loadNuvioGroup(ids.current, initial: true);
      }
    }

    try {
      await Future.wait(List.generate(
        _nuvio!.manager.maxConcurrentPlugins.clamp(1, _nuvioTasks.length),
        (_) => load(),
      ));
    } finally {
      _initialNuvioPending = false;
      _finishIfIdle();
    }
  }

  Future<void> _loadNuvioGroup(String installationId, {bool initial = false}) async {
    final group = _groups[installationId];
    final task = _nuvioTasks[installationId];
    final nuvio = _nuvio;
    if (_disposed || group == null || task == null || nuvio == null ||
        (!initial &&
            (group.state == StremioLinkGroupState.pending ||
                (group.state != StremioLinkGroupState.error && !group.hasMore)))) {
      return;
    }
    bool isCurrent() => !_disposed &&
        !_nuvioCancelToken.isCancelled &&
        nuvio.manager.globalEnabled &&
        nuvio.manager.enableInStremioMode &&
        nuvio.manager.revision == _revisions[installationId];
    if (!isCurrent()) {
      _emit(StremioLinkGroup(
        installation: group.installation,
        state: StremioLinkGroupState.stale,
      ));
      return;
    }

    _emit(StremioLinkGroup(
      installation: group.installation,
      choices: group.choices,
    ));
    try {
      final query = await (_nuvioQuery ??= _resolveNuvioQuerySafe());
      if (!isCurrent()) return;
      final repoId = task.repoId;
      var hasMore = false;
      var choices = group.choices;
      if (query != null) {
        final order = repoId == null ? null : _nuvioOrders.putIfAbsent(
          installationId,
          () => [
            for (final scraper in nuvio.orderedRepoScrapers(repoId, query.mediaType))
              scraper.uid,
          ],
        );
        final offset = _nuvioOffsets[installationId] ?? 0;
        final limit = nuvio.manager.maxConcurrentPlugins;
        if (order == null || offset < order.length) {
          final seen = {for (final choice in choices) _dedupeKey(choice.stream)};
          final collected = [...choices];
          void merge(List<VideoSource> sources) {
            final batch = _choices(group.installation, [
              for (final source in sources)
                _toStremioStream(
                  source,
                  scraperName: repoId == null ? task.scrapers.single.name : null,
                ),
            ]);
            collected.addAll(
              batch.where((choice) => seen.add(_dedupeKey(choice.stream))),
            );
          }

          final sources = await nuvio.fetchStreamsForTmdb(
            query,
            cancelToken: _nuvioCancelToken,
            specificRepoId: repoId,
            specificScraperUid: repoId == null ? task.scrapers.single.uid : null,
            scraperOrder: order,
            offset: offset,
            limit: limit,
            onPartialStreams: (batch) {
              if (!isCurrent()) return;
              merge(batch);
              if (collected.isNotEmpty) {
                _emit(StremioLinkGroup(
                  installation: group.installation,
                  choices: List.unmodifiable(collected),
                ));
              }
            },
          );
          if (!isCurrent()) return;
          final next = offset + limit;
          _nuvioOffsets[installationId] = next;
          hasMore = order != null && next < order.length;
          merge(sources);
          choices = collected;
        }
      }
      _emit(StremioLinkGroup(
        installation: group.installation,
        choices: choices,
        state: choices.isEmpty ? StremioLinkGroupState.empty : StremioLinkGroupState.ready,
        hasMore: hasMore,
      ));
    } catch (_) {
      if (isCurrent()) {
        _emit(StremioLinkGroup(
          installation: group.installation,
          choices: group.choices,
          state: StremioLinkGroupState.error,
        ));
      }
    } finally {
      if (!_disposed && !isCurrent()) {
        _emit(StremioLinkGroup(
          installation: group.installation,
          state: StremioLinkGroupState.stale,
        ));
      }
    }
  }

  Future<void> loadMoreNuvioGroup(String installationId) =>
      _loadNuvioGroup(installationId);

  Future<NuvioTmdbQuery?> _resolveNuvioQuerySafe() async {
    try {
      return await (_nuvioQueryResolver?.call(_ref) ??
          resolveStremioNuvioQuery(_ref, hints: _nuvioHints));
    } catch (_) {
      return null;
    }
  }

  static StremioStream _toStremioStream(
    VideoSource src, {
    String? scraperName,
  }) {
    var effectivePlugin = scraperName?.trim();
    var description = src.label?.trim();
    if ((effectivePlugin == null || effectivePlugin.isEmpty) &&
        description != null &&
        description.isNotEmpty) {
      final idx = description.indexOf(' · ');
      if (idx > 0) {
        effectivePlugin = description.substring(0, idx).trim();
        description = description.substring(idx + 3).trim();
      } else {
        effectivePlugin = description;
        description = null;
      }
    } else if (effectivePlugin != null &&
        effectivePlugin.isNotEmpty &&
        description != null &&
        description.isNotEmpty) {
      final prefix = '$effectivePlugin · ';
      if (description.toLowerCase().startsWith(prefix.toLowerCase())) {
        description = description.substring(prefix.length).trim();
      } else if (description.toLowerCase() == effectivePlugin.toLowerCase()) {
        description = null;
      }
    }

    final quality = src.quality?.trim();
    final hasQuality = quality != null && quality.isNotEmpty;
    final hasPlugin = effectivePlugin != null && effectivePlugin.isNotEmpty;
    final headline = switch ((hasPlugin, hasQuality)) {
      (true, true) => 'Nuvio · $effectivePlugin · $quality',
      (true, false) => 'Nuvio · $effectivePlugin',
      (false, true) => 'Nuvio · $quality',
      (false, false) => 'Nuvio',
    };
    return StremioStream(
      kind: StremioStreamKind.direct,
      url: src.url,
      name: headline,
      description: (description != null && description.isNotEmpty)
          ? description
          : null,
      headers: src.headers ?? const <String, String>{},
      subtitles: [
        for (final sub in src.subtitles)
          StremioSubtitle(url: sub.url, lang: sub.lang, format: sub.format),
      ],
    );
  }

  void _pump() {
    while (!_disposed && _active < activeLimit && _queue.isNotEmpty) {
      final installation = _queue.removeAt(0);
      _active++;
      unawaited(_run(installation));
    }
    _finishIfIdle();
  }

  Future<void> _run(StremioInstallation installation) async {
    final revision = _revisions[installation.id]!;
    try {
      final streams = await _resolveYoutube(
        await _manager.streams(
          installation.id,
          type: _ref.type,
          itemId: _ref.requestId,
        ),
      );
      if (_disposed) return;
      final current = _manager.byId(installation.id);
      if (current == null || !current.enabled || current.revision != revision) {
        _emit(
          StremioLinkGroup(
            installation: installation,
            state: StremioLinkGroupState.stale,
            error: 'Addon changed — reopen the links',
          ),
        );
        return;
      }
      final choices = _merge(installation.id, _choices(installation, streams));
      _emit(
        StremioLinkGroup(
          installation: installation,
          choices: choices,
          state: choices.isEmpty
              ? StremioLinkGroupState.empty
              : StremioLinkGroupState.ready,
        ),
      );
    } on StremioFailure catch (error) {
      if (_disposed) return;
      _emit(
        StremioLinkGroup(
          installation: installation,
          state: StremioLinkGroupState.error,
          error: error.message,
        ),
      );
    } catch (_) {
      if (_disposed) return;
      _emit(
        StremioLinkGroup(
          installation: installation,
          state: StremioLinkGroupState.error,
          error: 'Addon failed',
        ),
      );
    } finally {
      _active--;
      if (!_disposed) _pump();
    }
  }

  /// Resolves a YouTube id to a playable URL on this device. Tests replace it.
  static Future<String?> Function(String id) youtubeUrl = (id) =>
      sl<TrailerService>().streamUrl(id);

  /// Addons like YouTube ones answer with a video id, not a URL. Turn each into
  /// a direct stream so the rest of the pipeline treats it like any other link;
  /// one that can't be resolved is dropped. The URL is short-lived, so this runs
  /// fresh for every session and is never stored.
  Future<List<StremioStream>> _resolveYoutube(
    List<StremioStream> streams,
  ) async {
    final resolved = await Future.wait([
      for (final stream in streams)
        if (stream.kind == StremioStreamKind.youtube && stream.ytId != null)
          youtubeUrl(stream.ytId!).then(
            (url) => url == null
                ? null
                : StremioStream(
                    kind: StremioStreamKind.direct,
                    url: url,
                    name: stream.name,
                    description: stream.description,
                    bingeGroup: stream.bingeGroup,
                    subtitles: stream.subtitles,
                  ),
          )
        else
          Future<StremioStream?>.value(stream),
    ]);
    return [for (final stream in resolved) ?stream];
  }

  List<StremioLinkChoice> _merge(
    String installationId,
    List<StremioLinkChoice> fetched,
  ) {
    final inline = _inline[installationId];
    if (inline == null || inline.isEmpty) return fetched;
    final seen = <String>{};
    return List<StremioLinkChoice>.unmodifiable([
      for (final choice in [...inline, ...fetched])
        if (seen.add(_dedupeKey(choice.stream))) choice,
    ]);
  }

  List<StremioLinkChoice> _choices(
    StremioInstallation installation,
    List<StremioStream> streams, {
    bool inline = false,
  }) {
    final seen = <String>{};
    final choices = <StremioLinkChoice>[];
    for (final stream in streams) {
      if (!stream.isPlayable) continue;
      final key = _dedupeKey(stream);
      if (!seen.add(key)) continue;
      choices.add(
        StremioLinkChoice(
          installationId: installation.id,
          ref: _ref,
          stream: stream,
          label: _label(stream),
          inline: inline,
        ),
      );
    }
    return List<StremioLinkChoice>.unmodifiable(choices);
  }

  static String _dedupeKey(StremioStream stream) {
    final headers = stream.headers.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return [
      stream.kind.name,
      stream.url ?? '',
      stream.infoHash ?? '',
      stream.fileIndex ?? '',
      headers.map((e) => '${e.key}=${e.value}').join('&'),
      stream.subtitles.map((s) => s.url).join(','),
    ].join('|');
  }

  static String _label(StremioStream stream) {
    final parts = [
      if (stream.name != null && stream.name!.isNotEmpty) stream.name!,
      if (stream.description != null && stream.description!.isNotEmpty)
        stream.description!,
    ];
    return parts.isEmpty ? 'Stream' : parts.join(' · ');
  }

  void _emit(StremioLinkGroup group) {
    if (_disposed) return;
    _groups[group.installation.id] = group;
    _controller.add(group);
    _finishIfIdle();
  }

  void _finishIfIdle() {
    if (_disposed || _done.isCompleted) return;
    if (_active == 0 && _queue.isEmpty && !_initialNuvioPending) {
      _done.complete();
    }
  }
}
