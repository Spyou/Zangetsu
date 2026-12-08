import '../stremio/stremio_ref.dart';
import '../error/exceptions.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'dart:async' show unawaited;
import '../logging/app_logger.dart';
import '../metadata/episode_metadata_service.dart';
import '../metadata/metadata_enrichment.dart';
import '../nuvio/nuvio_provider.dart';
import '../provider/cf_solve_needed.dart';
import '../models/episode.dart';
import '../models/episode_title.dart';
import '../models/home_section.dart';
import '../models/media_detail.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import '../playback/source_health_store.dart';
import '../models/video_source.dart';
import '../mode/content_mode.dart';
import '../repository/catalogue_repository.dart';
import '../repository/source_repository.dart';
import 'anilist_catalogue.dart';
import 'anime_catalogue.dart';
import 'mal_catalogue.dart';
import '../di/injector.dart';
import '../playback/playback_prefs.dart';
import '../profiles/viewer_profile.dart';
import 'metadata_filters.dart';
import 'metadata_provider_prefs.dart';
import 'simkl_catalogue.dart';
import 'video_catalogue.dart';
import 'match_store.dart';
import 'playback_resolver.dart';
import 'source_matcher.dart';
import 'source_score_store.dart';
import 'tmdb_catalogue.dart';
import 'zmode_ids.dart';
import 'zmode_source_prefs.dart';

/// The Zangetsu Mode catalogue: browsing and episode lists come from
/// AniList/TMDB; playback sweeps installed sources at play time via
/// [PlaybackResolver].
class MetadataRepository implements CatalogueRepository {
  MetadataRepository({
    required AniListCatalogue anilist,
    required TmdbCatalogue tmdb,
    required SourceRepository sources,
    required SourceMatcher matcher,
    required MatchStore matchStore,
    required ZSourcePrefs sourcePrefs,
    required ZKind Function() browseKind,
    List<({String id, String name})> Function(ZKind)? searchCandidates,
    MalCatalogue? mal,
    SimklCatalogue? simkl,
    MetadataProviderPrefs? providerPrefs,
    void Function(String message)? onProviderFallback,
    SourceHealthStore? health,
    List<({String id, String name})> Function(ZKind)? candidates,
    NuvioProvider? nuvioProvider,
  }) : _al = anilist,
       _tmdb = tmdb,
       _mal = mal,
       _simkl = simkl,
       _providerPrefs = providerPrefs,
       _onFallback = onProviderFallback,
       _searchCandidates =
           searchCandidates ?? candidates ?? _defaultCandidates(sources),
       _src = sources,
       _matcher = matcher,
       _browseKind = browseKind,
       _playback = PlaybackResolver(
         matcher: matcher,
         sources: sources,
         store: matchStore,
         prefs: sourcePrefs,
         health:
             health ??
             (sl.isRegistered<SourceHealthStore>()
                 ? sl<SourceHealthStore>()
                 : SourceHealthStore()),
         candidates: candidates ?? _defaultCandidates(sources),
         scores: sl.isRegistered<SourceScoreStore>()
             ? sl<SourceScoreStore>()
             : null,
         nuvioProvider: nuvioProvider,
       ) {
    _bindPlayback();
  }

  static List<({String id, String name})> Function(ZKind) _defaultCandidates(
    SourceRepository sources,
  ) => (kind) {
    final all = sources.pickableSources;
    final mode = switch (kind) {
      ZKind.manga => ContentMode.manga,
      ZKind.novel => ContentMode.novel,
      _ => ContentMode.anime,
    };
    return [
      for (final s in all)
        if (sourceIdMatchesContentMode(s.id, mode)) s,
    ];
  };

  void _bindPlayback() {
    _playback.bindTitleLookup(titleFor);
    _playback.bindTmdbLookup(nuvioQueryFor);
  }

  final Map<String, int> _tmdbByKey = {};
  final Map<String, String> _imdbByKey = {};
  final Map<String, DateTime> _startDates = {};
  final Map<String, List<({int season, int episode})>> _episodeCoords = {};
  final Map<String, ({int tmdbId, int season, int episodeOffset})>
  _animeSeasonCache = {};

  void _recordEpisodeCoords(ZCanonical c, List<Episode> eps) {
    if (eps.isEmpty || c.kind != ZKind.tv) return;
    _episodeCoords[c.key] = [
      for (var i = 0; i < eps.length; i++)
        () {
          final rawSeason = eps[i].season;
          final rawEpisode = seasonEpisodeOf(eps, eps[i]);
          return (
            season: (rawSeason != null && rawSeason > 0) ? rawSeason : 1,
            episode: (rawEpisode != null && rawEpisode > 0)
                ? rawEpisode
                : (i + 1),
          );
        }(),
    ];
  }

  /// Populates regular 1..N episodes in Anime Mode when Nuvio is active and
  /// the anime metadata catalogue has no episode list (e.g. ongoing shows or
  /// MAL `num_episodes == 0`), excluding TMDB Season 0 (Specials).
  Future<MediaDetail> _populateNuvioAnimeEpisodes(
    ZCanonical c,
    MediaDetail d,
  ) async {
    if (c.kind != ZKind.anime || d.episodes.isNotEmpty) return d;
    var count = (d.nextEpisode != null && d.nextEpisode! > 1)
        ? d.nextEpisode! - 1
        : 0;
    if (sl.isRegistered<EpisodeMetadataService>()) {
      final anilistId = c.id.startsWith('al:')
          ? int.tryParse(c.id.substring(3))
          : null;
      try {
        final resolvedCount = await sl<EpisodeMetadataService>()
            .resolveAnimeRegularEpisodeCount(
              malId: d.malId,
              anilistId: anilistId,
              tmdbId: d.tmdbId,
              tmdbIsTv: d.tmdbIsTv,
            );
        if (resolvedCount != null && resolvedCount > count) {
          count = resolvedCount;
        }
      } catch (_) {}
    }
    if (count <= 0) return d;
    final eps = <Episode>[
      for (var i = 1; i <= count; i++)
        Episode(
          id: '$i',
          title: 'Episode $i',
          number: i.toDouble(),
          url: ZmodeIds.episodeUrl(c, i),
        ),
    ];
    return d.copyWith(episodes: eps);
  }

  /// Resolves `(tmdbId, mediaType, season, episode)` for [c] and 1-based flat
  /// [flatEpisode]. Supports TMDB IDs, IMDb (`tt...`), AniList (`al:...`),
  /// MAL (`mal:...`), and title fallback for TMDB-backed movies/TV.
  Future<NuvioTmdbQuery?> nuvioQueryFor(ZCanonical c, int flatEpisode) async {
    if (c.kind == ZKind.anime) {
      int? malId = c.id.startsWith('mal:')
          ? int.tryParse(c.id.substring(4).trim())
          : _titles[c.key]?.malId;
      final alId = c.id.startsWith('al:')
          ? int.tryParse(c.id.substring(3).trim())
          : null;
      if (malId == null && alId != null) {
        try {
          malId = (await titleFor(c)).malId;
        } catch (_) {}
      }
      if ((malId == null || malId <= 0) && (alId == null || alId <= 0)) {
        return null;
      }
      final safeEp = flatEpisode > 0 ? flatEpisode : 1;
      final cachedSeason = _animeSeasonCache[c.key];
      if (cachedSeason != null) {
        final q = NuvioTmdbQuery(
          tmdbId: cachedSeason.tmdbId.toString(),
          mediaType: 'tv',
          season: cachedSeason.season,
          episode: cachedSeason.episodeOffset + safeEp,
        );
        AppLogger.instance.log(
          '[nuvio] query tmdb=${q.tmdbId} type=${q.mediaType} s=${q.season} e=${q.episode}',
        );
        return q;
      }

      if (sl.isRegistered<EpisodeMetadataService>()) {
        try {
          final mapped = await sl<EpisodeMetadataService>()
              .resolveAnimeTmdbMapping(
                malId: malId,
                anilistId: alId,
                flatEpisode: flatEpisode,
              );
          if (mapped != null) {
            if (mapped.mediaType == 'movie') {
              AppLogger.instance.log(
                '[nuvio] query tmdb=${mapped.tmdbId} type=movie',
              );
              return NuvioTmdbQuery(
                tmdbId: mapped.tmdbId.toString(),
                mediaType: 'movie',
              );
            }
            final mappedSeason = (mapped.season != null && mapped.season! > 0)
                ? mapped.season!
                : 1;
            final mappedEp = (mapped.episode != null && mapped.episode! > 0)
                ? mapped.episode!
                : safeEp;
            AppLogger.instance.log(
              '[nuvio] query tmdb=${mapped.tmdbId} type=${mapped.mediaType} s=$mappedSeason e=$mappedEp',
            );
            return NuvioTmdbQuery(
              tmdbId: mapped.tmdbId.toString(),
              mediaType: mapped.mediaType,
              season: mappedSeason,
              episode: mappedEp,
            );
          }
        } catch (_) {}
      }

      // Fallback when AniZip has no TMDB mapping: resolve TMDB TV ID and
      // match exact non-special TMDB season + cour/part episode offset.
      var resolvedTmdb = _tmdbByKey[c.key];
      ({String title, String? alt, int? malId})? titleInfo;
      if (resolvedTmdb == null && sl.isRegistered<MetadataEnrichment>()) {
        try {
          titleInfo = await titleFor(c);
          resolvedTmdb = await sl<MetadataEnrichment>().resolveTmdbId(
            titleInfo.title,
            titleInfo.alt,
            true,
          );
          if (resolvedTmdb != null && resolvedTmdb > 0) {
            _tmdbByKey[c.key] = resolvedTmdb;
          }
        } catch (_) {}
      }
      if (resolvedTmdb != null && resolvedTmdb > 0) {
        var season = 1;
        var offset = 0;
        if (sl.isRegistered<EpisodeMetadataService>()) {
          titleInfo ??= _titles[c.key];
          if (titleInfo == null || _startDates[c.key] == null) {
            try {
              titleInfo = await titleFor(c, requireStartDate: true);
            } catch (_) {}
          }
          final seasonInfo = await sl<EpisodeMetadataService>()
              .resolveSeasonAndOffsetForAnime(
                tmdbId: resolvedTmdb,
                title: titleInfo?.title,
                altTitle: titleInfo?.alt,
                startDate: _startDates[c.key],
              );
          season = seasonInfo.season;
          offset = seasonInfo.episodeOffset;
        }
        _animeSeasonCache[c.key] = (
          tmdbId: resolvedTmdb,
          season: season,
          episodeOffset: offset,
        );
        final q = NuvioTmdbQuery(
          tmdbId: resolvedTmdb.toString(),
          mediaType: 'tv',
          season: season,
          episode: offset + safeEp,
        );
        AppLogger.instance.log(
          '[nuvio] query tmdb=${q.tmdbId} type=${q.mediaType} s=${q.season} e=${q.episode}',
        );
        return q;
      }
      return null;
    }

    if (c.kind != ZKind.movie && c.kind != ZKind.tv) return null;
    String? tmdbId;
    var isTv = c.kind == ZKind.tv;
    if (c.id.startsWith('tmdb:')) {
      final raw = c.id.substring(5).trim();
      if (raw.isNotEmpty) tmdbId = raw;
    }
    tmdbId ??= _tmdbByKey[c.key]?.toString();

    String? imdbId;
    if (c.id.startsWith('tt')) {
      imdbId = c.id.trim();
    } else if (c.id.startsWith('imdb:')) {
      imdbId = c.id.substring(5).trim();
    } else {
      imdbId = _imdbByKey[c.key];
    }

    if (tmdbId == null &&
        imdbId != null &&
        imdbId.startsWith('tt') &&
        sl.isRegistered<MetadataEnrichment>()) {
      try {
        final found = await sl<MetadataEnrichment>().resolveTmdbFromImdb(
          imdbId,
          isTvHint: isTv,
        );
        if (found != null && found.id > 0) {
          _tmdbByKey[c.key] = found.id;
          tmdbId = found.id.toString();
          isTv = found.isTv;
        }
      } catch (_) {}
    }

    if (tmdbId == null && _isTmdb(c.kind)) {
      try {
        final d = await _viaVideo((x) => x.detail(c));
        if (d.tmdbId != null && d.tmdbId! > 0) {
          _tmdbByKey[c.key] = d.tmdbId!;
          tmdbId = d.tmdbId.toString();
        }
        if (d.imdbId != null && d.imdbId!.startsWith('tt')) {
          _imdbByKey[c.key] = d.imdbId!;
          if (tmdbId == null && sl.isRegistered<MetadataEnrichment>()) {
            final found = await sl<MetadataEnrichment>().resolveTmdbFromImdb(
              d.imdbId!,
              isTvHint: isTv,
            );
            if (found != null && found.id > 0) {
              _tmdbByKey[c.key] = found.id;
              tmdbId = found.id.toString();
              isTv = found.isTv;
            }
          }
        }
        _recordEpisodeCoords(c, d.episodes);
      } catch (_) {}
    }

    if (tmdbId == null && sl.isRegistered<MetadataEnrichment>()) {
      try {
        final t = await titleFor(c);
        final resolved = await sl<MetadataEnrichment>().resolveTmdbId(
          t.title,
          null,
          isTv,
        );
        if (resolved != null && resolved > 0) {
          _tmdbByKey[c.key] = resolved;
          tmdbId = resolved.toString();
        }
      } catch (_) {}
    }

    if (tmdbId == null || tmdbId.isEmpty) return null;
    if (!isTv) {
      return NuvioTmdbQuery(tmdbId: tmdbId, mediaType: 'movie');
    }

    var coords = _episodeCoords[c.key];
    if (coords == null && _isTmdb(c.kind)) {
      try {
        final d = await _viaVideo((x) => x.detail(c));
        _recordEpisodeCoords(c, d.episodes);
        coords = _episodeCoords[c.key];
      } catch (_) {}
    }
    final idx = flatEpisode - 1;
    final coord = coords != null && idx >= 0 && idx < coords.length
        ? coords[idx]
        : (season: 1, episode: flatEpisode);
    return NuvioTmdbQuery(
      tmdbId: tmdbId,
      mediaType: 'tv',
      season: coord.season > 0 ? coord.season : 1,
      episode: coord.episode > 0
          ? coord.episode
          : (flatEpisode > 0 ? flatEpisode : 1),
    );
  }

  final AniListCatalogue _al;
  final MalCatalogue? _mal;
  final SimklCatalogue? _simkl;
  final MetadataProviderPrefs? _providerPrefs;

  /// Told when a request had to be served by the other provider, so the UI can
  /// say so. Optional — tests and the TV shell pass nothing.
  final void Function(String message)? _onFallback;
  final TmdbCatalogue _tmdb;
  final SourceRepository _src;
  final SourceMatcher _matcher;
  final PlaybackResolver _playback;
  final ZKind Function() _browseKind;
  final List<({String id, String name})> Function(ZKind) _searchCandidates;

  /// Exposed so [PlaybackResolver] can be registered in DI and accessed
  /// directly for cache invalidation on playback errors.
  PlaybackResolver get playbackResolver => _playback;

  /// Cached metadata home rows per catalogue kind. Anime ↔ Movie/TV toggles can
  /// swap without waiting on AniList/TMDB again; the counterpart kind is
  /// prefetched after each successful home fetch.
  final Map<ZKind, List<HomeSection>> _homeCache = {};
  int _homeCacheGeneration = 0;

  /// Home loads that are running RIGHT NOW, one per kind.
  ///
  /// [_homeCache] is only filled when a load finishes, so anything asking
  /// during those seconds saw an empty cache and started its own copy — a
  /// quarter of home loads in the field were duplicates of one already in
  /// flight, and every slowest load had one. Twenty-one call sites reach this
  /// (boot steps, refresh, retry buttons); only two of them check whether a
  /// load is already running, so the guard belongs here, where they all meet.
  final Map<ZKind, Future<List<HomeSection>>> _homeInFlight = {};

  /// Optional hook when anime/movie home rows land in [_homeCache] — wired in
  /// [initDependencies] so [HomeCubit] can mirror them for instant toggles.
  void Function(ZKind kind, List<HomeSection> rows)? onStreamHomeCached;

  void clearHomeCache() {
    _homeCacheGeneration++;
    _homeCache.clear();
    _homeInFlight.clear();
  }

  /// Synchronous read of cached home rows — used by [HomeCubit] on Anime ↔
  /// Movie/TV toggles so a prefetched counterpart swaps instantly.
  List<HomeSection>? peekHomeCache(ZKind kind) => _homeCache[kind];

  /// Fetches and caches [kind] when missing. TV warms both streaming kinds
  /// up front so toggling never waits on AniList/TMDB.
  Future<List<HomeSection>> ensureHomeCached(ZKind kind) async {
    final hit = _homeCache[kind];
    if (hit != null) return hit;
    final generation = _homeCacheGeneration;
    final sw = Stopwatch()..start();
    debugPrint('[metadata] warm · kind=$kind · fetch');
    final rows = await _homeForKind(kind);
    if (generation == _homeCacheGeneration) {
      if (!_homeFailed(rows)) _homeCache[kind] = rows; // same rule as home()
      _syncHomeCubitStreamCache(kind, rows);
    }
    debugPrint(
      '[metadata] warm · kind=$kind · ${rows.length} rows · ${sw.elapsedMilliseconds}ms',
    );
    return rows;
  }

  void _syncHomeCubitStreamCache(ZKind kind, List<HomeSection> rows) {
    if (rows.isEmpty) return;
    if (kind != ZKind.anime && kind != ZKind.movie) return;
    onStreamHomeCached?.call(kind, rows);
  }

  /// Titles seen on this run, so `sources()` can search by name without a
  /// second metadata round-trip.
  final _titles = <String, ({String title, String? alt, int? malId})>{};

  /// The sub/dub cut each show was last opened as, by canonical key.
  ///
  /// Playback is reached with a `zm://…/ep/n` url, which deliberately carries
  /// no category — it is the identity progress is keyed on and must stay
  /// byte-identical whatever plays it. But the resolver has to fetch the right
  /// episode list, and [CatalogueRepository.sources] has no category argument
  /// to pass one through: widening it would mean every implementation and
  /// every test fake, for one caller. So the cut is remembered here when
  /// Detail fetches it, which is the same screen Play is pressed from.
  final _cuts = <String, String>{};

  /// The cut to resolve [zmEpisodeUrl] with — what Detail last showed, else
  /// sub, which is what every source defaults to anyway.
  String _cutFor(String zmEpisodeUrl) {
    final p = ZmodeIds.parseEpisode(zmEpisodeUrl);
    if (p == null) return 'sub';
    return _cuts[p.show.key] ?? 'sub';
  }

  static bool _isTmdb(ZKind k) => k == ZKind.movie || k == ZKind.tv;

  /// The catalogue kind a search on [prefer] runs on: Home's browse kind,
  /// unless [prefer] belongs to the other side (AniList or MyAnimeList while
  /// Home shows Movies & TV, TMDB or Simkl while it shows Anime), so the TV
  /// search can switch catalogue without going back Home.
  ZKind _kindFor(PreferredProvider? prefer) {
    final k = _browseKind();
    if (prefer == null) return k;
    final animeProvider =
        prefer == PreferredProvider.anilist || prefer == PreferredProvider.mal;
    if (animeProvider && _isTmdb(k)) return ZKind.anime;
    if (!animeProvider && !_isTmdb(k)) return ZKind.movie;
    return k;
  }

  /// The chosen anime/manga provider, and the one that stands in for it.
  ///
  /// Falling back is worth doing because the two are genuinely
  /// interchangeable for most titles: AniList stamps `mal:` ids wherever a
  /// title has one, so the id a screen is already holding usually resolves on
  /// either. An `al:` id is the exception — MAL has nothing to look up — and
  /// [MalCatalogue.detail] throws rather than guessing, which lands us back on
  /// the original error below.
  (AnimeCatalogue, AnimeCatalogue?) get _animeChain {
    final mal = _mal;
    if (mal == null) return (_al, null);
    return _providerPrefs?.anime == AnimeProvider.mal ? (mal, _al) : (_al, mal);
  }

  /// Runs [op] on the chosen provider, and on the other one if that fails.
  ///
  /// Deliberately per-request rather than sticky: a provider that 500s once is
  /// usually back a moment later, and a session-long switch would leave the
  /// user on the fallback long after the outage ended, with no sign of it.
  ///
  /// Some providers swallow HTTP errors and return an empty value instead of
  /// throwing (AniList's GraphQL client returns `null` → no home rows). Pass
  /// [treatAsFailure] so that case still reaches the stand-in.
  Future<T> _viaAnime<T>(
    Future<T> Function(AnimeCatalogue c) op, {
    bool Function(T)? treatAsFailure,
    PreferredProvider? prefer,
    Duration? requestTimeout,
  }) async {
    var (primary, backup) = _animeChain;
    // A caller that knows which catalogue this title came from wins over the
    // saved choice — the fallback still applies if that one fails. Carried
    // over from main: the branch this resolver came from had dropped it,
    // which would have silently removed the metadata-provider switch.
    final forced = switch (prefer) {
      PreferredProvider.anilist => _al,
      PreferredProvider.mal => _mal,
      _ => null,
    };
    if (forced != null && forced != primary) {
      backup = primary;
      primary = forced;
    }
    // Copied into finals: `primary`/`backup` are reassignable now (the
    // `prefer` swap above), and Dart will not promote a mutable local inside
    // a closure.
    final chosen = primary;
    final standIn = backup;
    // Search must leave time for the backup before the screen gives up.
    Future<T> call(AnimeCatalogue provider) {
      final future = op(provider);
      return requestTimeout == null ? future : future.timeout(requestTimeout);
    }

    return _withProviderFallback(
      primary: () => call(chosen),
      backup: standIn == null ? null : () => op(standIn),
      fallbackLabel: standIn == null ? '' : _fallbackName(standIn),
      treatAsFailure: treatAsFailure,
    );
  }

  Future<T> _withProviderFallback<T>({
    required Future<T> Function() primary,
    required Future<T> Function()? backup,
    required String fallbackLabel,
    bool Function(T)? treatAsFailure,
  }) async {
    try {
      final result = await primary();
      if (backup != null && treatAsFailure != null && treatAsFailure(result)) {
        try {
          final out = await backup();
          if (!treatAsFailure(out)) {
            _onFallback?.call(fallbackLabel);
            return out;
          }
        } catch (_) {}
      }
      return result;
    } catch (primaryError, primaryStack) {
      if (backup == null) rethrow;
      try {
        final out = await backup();
        _onFallback?.call(fallbackLabel);
        return out;
      } catch (_) {
        // The stand-in failed too. Report the ORIGINAL failure with its own
        // stack: that is the provider the user chose, and "MAL is down" is a
        // confusing thing to be told when you are using AniList. A plain
        // `rethrow` here would surface the stand-in's error instead.
        Error.throwWithStackTrace(primaryError, primaryStack);
      }
    }
  }

  static String _fallbackName(AnimeCatalogue c) =>
      c is MalCatalogue ? 'MyAnimeList' : 'AniList';

  /// The movie/TV twin of [_animeChain].
  (VideoCatalogue, VideoCatalogue?) get _videoChain {
    final simkl = _simkl;
    if (simkl == null) return (_tmdb, null);
    return _providerPrefs?.video == VideoProvider.simkl
        ? (simkl, _tmdb)
        : (_tmdb, simkl);
  }

  /// The movie/TV twin of [_viaAnime]. Interchangeable for the same reason:
  /// Simkl carries a TMDB id on nearly everything, so both speak `tmdb:`.
  Future<T> _viaVideo<T>(
    Future<T> Function(VideoCatalogue c) op, {
    bool Function(T)? treatAsFailure,
    PreferredProvider? prefer,
  }) async {
    var (primary, backup) = _videoChain;
    final forced = switch (prefer) {
      PreferredProvider.tmdb => _tmdb,
      PreferredProvider.simkl => _simkl,
      _ => null,
    };
    if (forced != null && forced != primary) {
      backup = primary;
      primary = forced;
    }
    final chosen = primary;
    final standIn = backup;
    return _withProviderFallback(
      primary: () => op(chosen),
      backup: standIn == null ? null : () => op(standIn),
      fallbackLabel: standIn is SimklCatalogue ? 'Simkl' : 'TMDB',
      treatAsFailure: treatAsFailure,
    );
  }

  // ── identity ─────────────────────────────────────────────────────────────

  @override
  String get sourceId => ZmodeIds.sourceId;
  @override
  List<({String id, String name})> get loadedSources => [
    (id: ZmodeIds.sourceId, name: displayName(ZmodeIds.sourceId)),
  ];
  @override
  bool hasSource(String sourceId) => sourceId == ZmodeIds.sourceId;

  /// The provider actually answering right now, so an error can name what
  /// failed. Hardcoding TMDB/AniList here stopped being true the moment MAL
  /// and Simkl could stand in for them.
  @override
  String displayName(String sourceId) {
    if (_isTmdb(_browseKind())) {
      return _providerPrefs?.video == VideoProvider.simkl ? 'Simkl' : 'TMDB';
    }
    return _providerPrefs?.anime == AnimeProvider.mal
        ? 'MyAnimeList'
        : 'AniList';
  }

  String nameForKind(ZKind kind) {
    if (_isTmdb(kind)) {
      return _providerPrefs?.video == VideoProvider.simkl ? 'Simkl' : 'TMDB';
    }
    return _providerPrefs?.anime == AnimeProvider.mal
        ? 'MyAnimeList'
        : 'AniList';
  }

  Future<MediaItem?> canonicalFor(MediaItem sourceItem) async {
    if (ZmodeIds.isZ(sourceItem.url)) return sourceItem; // already canonical
    final title = sourceItem.title.trim();
    if (title.isEmpty) return null;
    final k = switch (sourceItem.type) {
      ProviderType.anime => ZKind.anime,
      ProviderType.movie => ZKind.movie,
      ProviderType.manga => ZKind.manga,
      ProviderType.novel => ZKind.novel,
    };
    try {
      final results = _isTmdb(k)
          ? await _viaVideo((c) => c.search(title))
          : await _viaAnime((c) => c.search(title, k));
      // A MAL id anywhere in the results wins over a title match on an
      // earlier one, the same order [bestTitleMatch] uses — but the title rule
      // is [titleIdentityMatches], not the looser one, and there is no
      // fall-back-to-first-result here at all.
      MediaItem? hit;
      if (sourceItem.malId != null) {
        for (final m in results) {
          if (m.malId != null && m.malId == sourceItem.malId) {
            hit = m;
            break;
          }
        }
      }
      for (final m in results) {
        if (hit != null) break;
        if (titleIdentityMatches(m, title)) hit = m;
      }
      if (hit == null) return null;
      _remember(hit);
      return hit;
    } catch (_) {
      return null;
    }
  }

  @override
  void syncSearchCache() {}
  @override
  Future<void> clearHttpCache() async {}

  // ── browsing ─────────────────────────────────────────────────────────────

  @override
  // Stays `async` on purpose. Dropping it would let a synchronous throw from
  // [_browseKind] escape to the caller instead of arriving as a failed future,
  // which is a different contract than every caller was written against.
  Future<List<HomeSection>> home({
    String category = 'sub',
    String? sourceId,
  }) async {
    final k = _browseKind();
    final cached = _homeCache[k];
    if (cached != null) {
      debugPrint('[metadata] home · kind=$k · cache (${cached.length} rows)');
      return cached;
    }
    final running = _homeInFlight[k];
    if (running != null) {
      debugPrint('[metadata] home · kind=$k · joined the load already running');
      return running;
    }
    final generation = _homeCacheGeneration;
    final started = _loadHome(k, generation);
    _homeInFlight[k] = started;
    return started;
  }

  Future<List<HomeSection>> _loadHome(ZKind k, int generation) async {
    final sw = Stopwatch()..start();
    debugPrint('[metadata] home · kind=$k · fetch');
    try {
      final rows = await _homeForKind(k);
      // No rows is a FAILURE, not an answer — [_homeFailed] already says so,
      // it just wasn't consulted here. Caching it stuck the user on an empty
      // Home for the rest of the session: going back to Home re-read the
      // cached emptiness instead of retrying, and a quarter of the cache hits
      // in the field were serving zero rows. HomeCubit already refuses to
      // remember empty rows for the same reason.
      if (generation == _homeCacheGeneration) {
        if (!_homeFailed(rows)) _homeCache[k] = rows;
        _syncHomeCubitStreamCache(k, rows);
        _prefetchStreamingCounterpart(k, generation);
      }
      debugPrint(
        '[metadata] home · kind=$k · ${rows.length} rows · ${sw.elapsedMilliseconds}ms',
      );
      return rows;
    } finally {
      // Always, including on a throw: the slot must not outlive the load, or
      // every later caller joins a future that already failed.
      if (generation == _homeCacheGeneration) _homeInFlight.remove(k);
    }
  }

  static bool _homeFailed(List<HomeSection> rows) => rows.isEmpty;

  Future<List<HomeSection>> _homeForKind(ZKind k) async {
    final rows = _isTmdb(k)
        ? await _viaVideo((c) => c.home(), treatAsFailure: _homeFailed)
        : await _viaAnime((c) => c.home(k), treatAsFailure: _homeFailed);
    for (final r in rows) {
      r.items.forEach(_remember);
    }
    return rows;
  }

  void _prefetchStreamingCounterpart(ZKind loaded, int generation) {
    if (generation != _homeCacheGeneration) return;
    final other = switch (loaded) {
      ZKind.anime => ZKind.movie,
      ZKind.movie => ZKind.anime,
      _ => null,
    };
    if (other == null || _homeCache.containsKey(other)) return;
    unawaited(() async {
      final sw = Stopwatch()..start();
      try {
        final rows = await _homeForKind(other);
        if (generation != _homeCacheGeneration) return;
        if (!_homeFailed(rows)) _homeCache[other] = rows; // same rule as home()
        _syncHomeCubitStreamCache(other, rows);
        debugPrint(
          '[metadata] prefetch · kind=$other · ${rows.length} rows · ${sw.elapsedMilliseconds}ms',
        );
      } catch (e) {
        debugPrint('[metadata] prefetch · kind=$other · failed · $e');
      }
    }());
  }

  /// The Privacy switch. Read through GetIt rather than injected because this
  /// is a guard, and a build that forgets to wire it must fail closed.
  bool _adultAllowed() =>
      sl.isRegistered<PlaybackPrefs>() &&
      sl<PlaybackPrefs>().adultMetadata &&
      (!sl.isRegistered<ViewerProfileStore>() ||
          sl<ViewerProfileStore>().adultMetadataAllowed);

  /// Whether the CHOSEN provider filters server-side.
  ///
  /// Deliberately the chosen one, not the chain: the fallback only runs when a
  /// request fails, so a filter button must not appear because the backup
  /// could have honoured it. AniList and TMDB can; MAL and Simkl accept filter
  /// parameters and return unfiltered results, which is worse than refusing.
  bool get supportsFilters => supportsFiltersFor(null);

  /// [supportsFilters] for a search run on [prefer] instead of the saved
  /// provider; a [prefer] that does not fit the browse kind is ignored.
  bool supportsFiltersFor(PreferredProvider? prefer) {
    if (_isTmdb(_browseKind())) {
      final forced = switch (prefer) {
        PreferredProvider.tmdb => _tmdb,
        PreferredProvider.simkl => _simkl,
        _ => null,
      };
      return (forced ?? _videoChain.$1).supportsFilters;
    }
    final forced = switch (prefer) {
      PreferredProvider.anilist => _al,
      PreferredProvider.mal => _mal,
      _ => null,
    };
    return (forced ?? _animeChain.$1).supportsFilters;
  }

  /// Every catalogue the TV search can run on, whatever Home shows: Home's
  /// own kind first ([searchProviders]), then the other kind's providers.
  List<PreferredProvider> allSearchProviders() {
    final first = searchProviders();
    // Manga and novels have no movie side.
    final k = _browseKind();
    if (k == ZKind.manga || k == ZKind.novel) return first;
    final simkl = _simkl != null;
    final mal = _mal != null;
    final all = [
      PreferredProvider.anilist,
      if (mal) PreferredProvider.mal,
      PreferredProvider.tmdb,
      if (simkl) PreferredProvider.simkl,
    ];
    return [...first, ...all.where((p) => !first.contains(p))];
  }

  /// Providers one search can be run on for the current browse kind, saved
  /// one first: AniList / MyAnimeList for anime, manga and novels, TMDB /
  /// Simkl for movies and TV. Only providers this build has are listed.
  List<PreferredProvider> searchProviders() {
    if (_isTmdb(_browseKind())) {
      final simkl = _simkl != null;
      final savedSimkl = simkl && _providerPrefs?.video == VideoProvider.simkl;
      return [
        if (savedSimkl) PreferredProvider.simkl,
        PreferredProvider.tmdb,
        if (simkl && !savedSimkl) PreferredProvider.simkl,
      ];
    }
    final mal = _mal != null;
    final savedMal = mal && _providerPrefs?.anime == AnimeProvider.mal;
    return [
      if (savedMal) PreferredProvider.mal,
      PreferredProvider.anilist,
      if (mal && !savedMal) PreferredProvider.mal,
    ];
  }

  /// Uses enabled, language-compatible source catalogues only when metadata
  /// fails. Source URLs and IDs stay intact so opening a result uses its source.
  Future<List<MediaItem>> _searchWithContingency(
    String query,
    ZKind kind,
    Future<List<MediaItem>> Function() metadata,
  ) async {
    try {
      return await metadata().timeout(const Duration(seconds: 6));
    } catch (error, stack) {
      if (query.trim().isEmpty) Error.throwWithStackTrace(error, stack);
      final candidates = _searchCandidates(kind).take(3).toList();
      final results = await Future.wait(
        candidates.map((source) async {
          try {
            final result = await _src
                .searchStatus(query, sourceId: source.id, cache: true)
                .timeout(const Duration(seconds: 8));
            return (source: source, result: result);
          } catch (_) {
            return (
              source: source,
              result: (items: <MediaItem>[], outcome: SourceOutcome.error),
            );
          }
        }),
      );
      final available = results
          .where(
            (r) =>
                r.result.outcome == SourceOutcome.ok ||
                r.result.outcome == SourceOutcome.empty,
          )
          .toList();
      if (available.isEmpty) Error.throwWithStackTrace(error, stack);
      _onFallback?.call(
        'source catalogue: ${available.map((r) => r.source.name).join(', ')}',
      );
      final seen = <String>{};
      return [
        for (final r in available)
          for (final item in r.result.items)
            if (seen.add('${item.sourceId}:${item.id}')) item,
      ];
    }
  }

  /// Search and/or browse with filters. An empty [query] plus filters is a
  /// browse; both are the same request to the providers that support it.
  /// [prefer] runs it on that provider instead of the saved one (one search
  /// only; the saved choice is untouched).
  Future<List<MediaItem>> searchFiltered(
    String query, {
    MetaFilters? filters,
    int page = 1,
    PreferredProvider? prefer,
  }) async {
    final k = _kindFor(prefer);
    // Enforced here, not just in the sheet: filters are persisted, so a saved
    // "adult" selection would otherwise survive the Privacy switch being
    // turned back off.
    if (filters != null && filters.adult && !_adultAllowed()) {
      filters = filters.copyWith(adult: false);
    }
    // A provider picked for this search that ignores filters (MyAnimeList,
    // Simkl) would return unfiltered rows under the user's filter chips, so
    // a filtered search runs on the one that filters (AniList, TMDB).
    if (prefer != null &&
        (filters?.narrowsCatalogue ?? false) &&
        !supportsFiltersFor(prefer)) {
      prefer = _isTmdb(k) ? PreferredProvider.tmdb : PreferredProvider.anilist;
    }
    final items = _isTmdb(k)
        ? await _viaVideo(
            (c) => c.searchFiltered(query, filters: filters, page: page),
            prefer: prefer,
          )
        : await _viaAnime(
            (c) => c.searchFiltered(query, k, filters: filters, page: page),
            prefer: prefer,
          );
    items.forEach(_remember);
    return items;
  }

  /// TV's optional source recovery; ordinary catalogue search keeps its
  /// existing provider and filter behavior on phones. [prefer] runs the
  /// metadata part on that provider for this search only.
  Future<List<MediaItem>> tvSearchWithSourceRecovery(
    String query, {
    MetaFilters? filters,
    PreferredProvider? prefer,
  }) async {
    if (query.trim().isEmpty ||
        (filters?.isNotEmpty ?? false) ||
        _searchCandidates(_kindFor(prefer)).isEmpty) {
      return searchFiltered(query, filters: filters, prefer: prefer);
    }
    final kind = _kindFor(prefer);
    final items = await _searchWithContingency(query, kind, () async {
      final metadata = _isTmdb(kind)
          ? await _viaVideo((c) => c.searchFiltered(query), prefer: prefer)
          : await _viaAnime(
              (c) => c.searchFiltered(query, kind),
              treatAsFailure: (items) => items.isEmpty,
              prefer: prefer,
              requestTimeout: const Duration(seconds: 4),
            );
      if (metadata.isEmpty) throw StateError('No metadata results');
      return metadata;
    });
    items.forEach(_remember);
    return items;
  }

  /// Next page of one home row, for the "See all" grid.
  ///
  /// Not part of [CatalogueRepository] — pagination never was, and the source
  /// side reaches its own repository the same way. Routes on the `kind` the
  /// catalogue stamped onto [HomeSection.more], so an AniList row keeps going
  /// to AniList even if the browse mode changed underneath.
  Future<List<MediaItem>> browseMore(BrowseMore more, int page) async {
    final rowId = more.categoryId;
    if (rowId == null || rowId.isEmpty) return const [];
    final items = switch (more.kind) {
      'zm_video' => await _viaVideo((c) => c.browseRow(rowId, page)),
      'zm_anime' => await _viaAnime(
        (c) => c.browseRow(ZKind.anime, rowId, page),
      ),
      'zm_manga' => await _viaAnime(
        (c) => c.browseRow(ZKind.manga, rowId, page),
      ),
      'zm_novel' => await _viaAnime(
        (c) => c.browseRow(ZKind.novel, rowId, page),
      ),
      _ => const <MediaItem>[],
    };
    items.forEach(_remember);
    return items;
  }

  /// Search or filter one TMDB streaming-service catalogue. It stays on the
  /// TMDB catalogue that owns the provider id, even if the global preference
  /// changes while this page is open.
  Future<MediaItemPage> streamingServicePage(
    int providerId, {
    String query = '',
    MetaFilters filters = const MetaFilters(),
    int page = 1,
  }) async {
    var safeFilters = filters;
    if (safeFilters.adult && !_adultAllowed()) {
      safeFilters = safeFilters.copyWith(adult: false);
    }
    final pageResult = query.trim().isEmpty
        ? await _tmdb.browseProvider(providerId, page, filters: safeFilters)
        : await _tmdb.searchProvider(
            providerId,
            query,
            filters: safeFilters,
            page: page,
          );
    pageResult.items.forEach(_remember);
    return pageResult;
  }

  /// [prefer] runs this one search on that provider instead of the saved one.
  @override
  Future<List<MediaItem>> search(
    String query, {
    String category = 'sub',
    String? sourceId,
    PreferredProvider? prefer,
  }) async {
    final k = _kindFor(prefer);
    final items = _isTmdb(k)
        ? await _viaVideo((c) => c.search(query), prefer: prefer)
        : await _viaAnime((c) => c.search(query, k), prefer: prefer);
    items.forEach(_remember);
    return items;
  }

  @override
  Future<({List<MediaItem> items, SourceOutcome outcome})> searchStatus(
    String query, {
    String category = 'sub',
    String? sourceId,
    String? filtersJson,
    bool cache = false,
    int page = 1,
    PreferredProvider? prefer,
  }) async {
    final filters = MetaFilters.fromJson(filtersJson);
    // Filters ride the same opaque per-source string the extension sheets use,
    // so the search bloc needs no special case for Z Mode. Without filters the
    // old behaviour stands: one page, because a plain metadata search has no
    // paging UI behind it.
    if (filters == null && page > 1) {
      return (items: const <MediaItem>[], outcome: SourceOutcome.ok);
    }
    try {
      final items = filters == null
          ? await search(query, prefer: prefer)
          : await searchFiltered(
              query,
              filters: filters,
              page: page,
              prefer: prefer,
            );
      return (items: items, outcome: SourceOutcome.ok);
    } catch (_) {
      return (items: const <MediaItem>[], outcome: SourceOutcome.error);
    }
  }

  // ── a title ──────────────────────────────────────────────────────────────

  @override
  Future<MediaDetail> detail(
    String url, {
    String category = 'sub',
    String? sourceId,
    void Function(MediaDetail partial)? onPartial,

    /// Read this title from a specific catalogue — the tracker you opened it
    /// from — rather than the app-wide choice. Kept from main: the branch this
    /// resolver came from had dropped it, which would have quietly removed the
    /// metadata-provider switch.
    PreferredProvider? prefer,
    bool Function()? abandoned,
  }) async {
    final c = ZmodeIds.parseShow(url);
    if (c == null) throw ArgumentError('not a metadata url: $url');
    final sw = Stopwatch()..start();
    final via = _isTmdb(c.kind) ? 'video' : 'anime';
    AppLogger.instance.log(
      '[metadata] detail start kind=${c.kind} via=$via key=${c.key}',
    );
    final d = _isTmdb(c.kind)
        ? await _viaVideo((x) => x.detail(c), prefer: prefer)
        : await _viaAnime((x) => x.detail(c), prefer: prefer);
    final metadataAliases = [
      if (d.nativeTitle != null) d.nativeTitle!,
      ...d.synonyms,
    ];
    _titles[c.key] = (title: d.title, alt: d.englishTitle, malId: d.malId);
    _rememberStartDate(c, d.startDate);
    if (d.tmdbId != null && d.tmdbId! > 0) _tmdbByKey[c.key] = d.tmdbId!;
    if (d.imdbId != null && d.imdbId!.startsWith('tt')) {
      _imdbByKey[c.key] = d.imdbId!;
    }
    _recordEpisodeCoords(c, d.episodes);
    AppLogger.instance.log(
      '[metadata] detail catalogue title="${d.title}" eps=${d.episodes.length} '
      '${sw.elapsedMilliseconds}ms',
    );

    // Video: paint catalogue episodes immediately. Reading: chapters still
    // wait on source match below, so strip them from the partial.
    final partial = c.kind == ZKind.manga || c.kind == ZKind.novel
        ? d.copyWith(episodes: const <Episode>[])
        : d;
    if (onPartial != null) {
      onPartial(partial);
      AppLogger.instance.log(
        '[metadata] detail onPartial eps=${partial.episodes.length} '
        '${sw.elapsedMilliseconds}ms',
      );
    }

    if (c.kind == ZKind.manga || c.kind == ZKind.novel) {
      AppLogger.instance.log('[metadata] detail matching source…');
      // Reading: the reader screens fetch pages/text from SourceRepository
      // with the detail's sourceId + id, so hand them the matched source's
      // chapters, real urls and all — progress there is keyed off that.
      final m = await _matcher.resolve(
        c,
        title: d.title,
        altTitle: d.englishTitle,
        metadataAliases: metadataAliases,
        malId: d.malId,
        // `detail` accepted `abandoned` but never consulted it, so a source
        // sweep outlived the screen that asked for it. Fast back-and-tap
        // through detail screens then stacked one live search per screen, and
        // each new tap waited behind every abandoned one.
        abandoned: abandoned,
      );
      if (m == null) {
        // A Cloudflare challenge on the source reading actually uses — surface
        // it instead of the flat "no source has this yet", so the solve is
        // one tap away rather than a mystery.
        //
        // Scoped to THAT source, not to any flagged source of this kind, which
        // is what it used to be. Reading tries one source now, so a flag on
        // some other installed extension says nothing about this title — and
        // throwing on it put a Cloudflare wall over the whole page naming a
        // source the reader has never opened. Video never did this: it keeps
        // the page and raises Cloudflare at playback, where the user acted.
        final reading = _matcher.sourceForTitle(c);
        final blocked = reading == null ? null : CfSolveNeeded.urlFor(reading);
        if (blocked != null) throw CloudflareRequiredException(blocked);
        AppLogger.instance.log(
          '[metadata] detail no source match ${sw.elapsedMilliseconds}ms',
          level: 'W',
        );
        // No match: AniList may still have synthesised a full zm://…/ep/n
        // chapter list (it knows the chapter count for plenty of completed
        // manga), but those urls have no source behind them — drop them
        // rather than hand the reader a real-looking list that throws when
        // it tries to read one.
        return d.copyWith(episodes: const <Episode>[]);
      }
      final chapters = await _src.episodes(m.showUrl, sourceId: m.sourceId);
      AppLogger.instance.log(
        '[metadata] detail matched ${m.sourceId} chapters=${chapters.length} '
        '${sw.elapsedMilliseconds}ms',
      );
      // copyWith, not a fresh MediaDetail: listing the fields by hand meant
      // every one added later was silently dropped on the way through here,
      // and the page showed a thinner record than the catalogue returned.
      // Restored from main — the hand-written version had come back with the
      // resolver and was quietly losing 24 fields on every manga and novel:
      // score, tags, cast, relations, synonyms, dates, and coverHeaders, which
      // header-locked cover hosts need to render at all.
      return d.copyWith(id: m.showId, episodes: chapters, sourceId: m.sourceId);
    }

    // Video: the catalogue's list has already been painted (onPartial above),
    // so the screen is up. Now let the matched source correct it.
    //
    // The catalogue's episode count is an ANNOUNCEMENT, not an inventory. An
    // airing show's last listed episode is routinely one no source has yet —
    // and tapping it cost a full 36-source sweep that could only ever fail:
    // 23 seconds of frozen UI, measured on device. It also cuts the other way:
    // MAL reports 0 episodes for open-ended shows (One Piece) and Simkl builds
    // no episode list at all, so titles that play perfectly well showed
    // "no episodes available". The source knows what can actually be played.
    //
    // Urls are rewritten back to canonical zm://…/ep/n, so PlaybackResolver
    // still sweeps every source at tap time — the source that supplied the
    // list is not locked in, and resume progress keeps following the title
    // rather than whichever source served it.
    final m = await _matcher.resolve(
      c,
      title: d.title,
      altTitle: d.englishTitle,
      metadataAliases: metadataAliases,
      malId: d.malId,
      // `detail` accepted `abandoned` but never consulted it, so a source
      // sweep outlived the screen that asked for it. Fast back-and-tap
      // through detail screens then stacked one live search per screen, and
      // each new tap waited behind every abandoned one.
      abandoned: abandoned,
    );
    if (m == null) {
      // Keep the catalogue's list rather than blanking it. Playback sweeps
      // independently now (and with its own ordering, health and per-episode
      // matching), so a Detail-time miss no longer means unplayable — and an
      // empty screen tells the viewer less than a list plus an honest failure
      // on the tap.
      AppLogger.instance.log(
        '[metadata] detail video no source match, keeping catalogue eps '
        '${sw.elapsedMilliseconds}ms',
      );
      if (c.kind == ZKind.anime &&
          d.episodes.isEmpty &&
          sl.isRegistered<NuvioProvider>() &&
          sl<NuvioProvider>().manager.globalEnabled &&
          sl<NuvioProvider>().hasEnabledScrapers) {
        return _populateNuvioAnimeEpisodes(c, d);
      }
      return d;
    }
    // The source's DETAIL, not just its episode list — same request either
    // way (a provider's getEpisodes is getDetail with the rest discarded), and
    // it carries the sub/dub counts the Sub/Dub toggle is built from. The
    // catalogue cannot supply those: sub vs dub is a source's business and
    // AniList has never heard of it, so both were null, the toggle had no
    // options to offer and Settings › Default audio was checked against a list
    // that only ever contained 'sub' and therefore always lost.
    //
    // [category] matters for the same reason. Zangetsu JS and CloudStream
    // sources both key the episode list on it and quietly answer with the sub
    // list when it is missing — which is exactly why Dub never played, since
    // this argument was never sent. Aniyomi ignores it; it has no such split.
    _cuts[c.key] = category;
    if (m.sourceId == nuvioSourceId ||
        m.sourceId.startsWith(nuvioScraperPrefix) ||
        m.sourceId.startsWith(nuvioRepoPrefix)) {
      if (c.kind == ZKind.anime && d.episodes.isEmpty) {
        return _populateNuvioAnimeEpisodes(c, d);
      }
      return d;
    }
    final srcDetail = await _src.detail(
      m.showUrl,
      sourceId: m.sourceId,
      category: category,
      // The slow half: the catalogue list is already on screen by now, and
      // this is the call that sits in the provider queue.
      abandoned: abandoned,
    );
    var srcEpisodes = srcDetail.episodes;
    if (c.kind == ZKind.anime &&
        m.sourceId == stremioSourceId &&
        srcEpisodes.any((episode) => episode.season != null)) {
      final query = await nuvioQueryFor(c, 1);
      if (query?.mediaType != 'movie') {
        final byNumber = {
          for (final episode in srcEpisodes)
            if (episode.season != null &&
                episode.season! > 0 &&
                episode.season == query?.season &&
                episode.number != null)
              episode.number!: episode,
        };
        final first = query?.episode ?? 1;
        final limit = d.episodes.isEmpty ? byNumber.length : d.episodes.length;
        srcEpisodes = [
          for (var i = 0; i < limit && byNumber.containsKey(first + i); i++)
            byNumber[first + i]!,
        ];
      }
    }
    AppLogger.instance.log(
      '[metadata] detail video ${m.sourceId} eps=${srcEpisodes.length} '
      '(catalogue said ${d.episodes.length}) ${sw.elapsedMilliseconds}ms',
    );
    // A source that matched the title but lists nothing (yet) must not wipe
    // the catalogue's list out from under the screen.
    if (srcEpisodes.isEmpty) {
      return d;
    }
    // Union, longest wins: the SOURCE decides what plays, the CATALOGUE
    // decides what exists AND how episodes are labelled. Display (title,
    // synopsis, still, rating) comes from the user's chosen metadata provider
    // (AniList/MAL or TMDB/Simkl) — same stack as Home — not from the stream
    // source's "Episode N" stubs. Past the end of the source's list the
    // catalogue's row stays, marked unavailable. Past the end of the
    // CATALOGUE's list the source simply wins outright — which is how MAL's
    // 0-episode long-runners and Simkl get a full list at all.
    final count = d.episodes.length > srcEpisodes.length
        ? d.episodes.length
        : srcEpisodes.length;
    // Resolved once, not per row: a long airing show can leave dozens of
    // rows past the end of the source's list.
    final checked = count > srcEpisodes.length
        ? _src.displayName(m.sourceId)
        : null;
    // The tracker usually knows an episode simply isn't out yet — blaming the
    // source for that would be both wrong and unhelpful. `nextEpisode` is the
    // first one NOT yet aired (AniList reports it directly; MalCatalogue
    // derives it from the broadcast day), so anything at or past it is a
    // release-date matter, not a source gap.
    final firstUnaired = d.nextEpisode;
    final airsAt = d.airingAt;
    return d.copyWith(
      // From the SOURCE — see above. Null-safe: a source that reports neither
      // leaves the toggle hidden, exactly as before.
      subCount: srcDetail.subCount,
      dubCount: srcDetail.dubCount,
      episodes: [
        for (var i = 0; i < count; i++)
          if (i < srcEpisodes.length)
            _canonicalize(
              srcEpisodes[i],
              c,
              i + 1,
              catalogue: i < d.episodes.length ? d.episodes[i] : null,
            )
          else
            d.episodes[i].copyWith(
              unavailable: _whyMissing(
                i + 1,
                firstUnaired: firstUnaired,
                airsAt: airsAt,
                checkedSource: checked,
              ),
            ),
      ],
    );
  }

  /// Why episode [n] can't be played, in the words the row shows.
  ///
  /// Release date first: if the tracker says this one hasn't aired there is
  /// nothing wrong with anyone's source, and naming a source would send the
  /// viewer off to fix something that isn't broken. Only once it HAS aired is
  /// a missing episode actually the source's gap — and even then we name only
  /// the source we asked, because that's all we checked.
  static String _whyMissing(
    int n, {
    required int? firstUnaired,
    required DateTime? airsAt,
    required String? checkedSource,
  }) {
    if (firstUnaired != null && n >= firstUnaired) {
      // An exact date only for the very next one — anything beyond it would be
      // us guessing at a schedule we were never told.
      if (n == firstUnaired && airsAt != null)
        return 'Airs ${_shortDate(airsAt)}';
      return 'Not out yet';
    }
    return checkedSource == null ? 'Not available' : 'Not on $checkedSource';
  }

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static String _shortDate(DateTime d) {
    final t = d.toLocal();
    return '${t.day} ${_months[t.month - 1]}';
  }

  /// [e] with playability rewritten to the canonical zm://…/ep/n form, and
  /// display fields preferred from [catalogue] when the stream source only
  /// supplied a generic "Episode N" (or empty) label. Numbering stays
  /// catalogue-canonical for trackers / filler / skip lookups.
  static Episode _canonicalize(
    Episode e,
    ZCanonical c,
    int n, {
    Episode? catalogue,
  }) {
    final playable = Episode(
      id: '$n',
      title: e.title,
      number: n.toDouble(),
      url: ZmodeIds.episodeUrl(c, n),
      date: e.date,
      thumbnail: e.thumbnail,
      filler: e.filler,
      season: e.season,
      scanlator: e.scanlator,
      description: e.description,
      metaTitle: e.metaTitle,
      rating: e.rating,
      runtimeMinutes: e.runtimeMinutes,
    );
    if (catalogue == null) return playable;
    // One-element carry: catalogue (AniList/MAL/TMDB/Simkl[+AniZip]) owns
    // names and synopses; the source row only proved this slot can play.
    return carryEpisodeDisplayMeta([catalogue], [playable]).first;
  }

  /// The episode list for [url] in [category].
  ///
  /// The category MUST be forwarded. This is the call the player's Sub/Dub
  /// switch makes for sources that keep separate lists per cut, and it used to
  /// drop the argument and re-ask for `detail(url)` — which defaults to sub.
  /// So the switch fetched the sub list again, found the same episode, and
  /// replayed Japanese under a Dub badge.
  @override
  Future<List<Episode>> episodes(
    String url, {
    String category = 'sub',
    String? sourceId,
  }) async => (await detail(url, category: category)).episodes;

  // ── playback ─────────────────────────────────────────────────────────────

  /// Streams for [episodeUrl], from [sourceId] when one is named.
  ///
  /// The name used to be dropped here, so downloading — which stores the
  /// source the user was looking at and asks for it by name — got whichever
  /// source last PLAYED the episode. That is how a HiAnime download came back
  /// with AniKoto's links.
  ///
  /// `zm` itself is not a real source (it is this router's own id), so it
  /// means "no preference" and takes the normal sweep.
  @override
  Future<List<VideoSource>> sources(
    String episodeUrl, {
    String? sourceId,
    bool fast = false,
  }) async {
    final cut = _cutFor(episodeUrl);
    final parsed = ZmodeIds.parseEpisode(episodeUrl);
    final selected = parsed == null ? null : _matcher.sourceForTitle(parsed.show);
    final requested = fast ? selected ?? sourceId : sourceId;
    if (requested != null &&
        requested.isNotEmpty &&
        requested != ZmodeIds.sourceId) {
      final named = await _playback.sourcesFrom(
        episodeUrl,
        requested,
        fast: fast,
        category: cut,
      );
      if (named.isNotEmpty || selected == requested) return named;
    }
    return _playback.sources(episodeUrl, fast: fast, category: cut);
  }

  /// Streams for [episodeUrl] from the first source whose streams satisfy
  /// [accept] — one sweep, every candidate, in the usual order.
  ///
  /// Deliberately not on [CatalogueRepository]: only downloading needs it, and
  /// widening that interface would mean touching every implementation and
  /// every test fake for one caller. A source can play perfectly and still be
  /// undownloadable (all-DASH), which is a thing only the caller can judge.
  Future<({List<VideoSource> streams, String sourceId})> sourcesWhere(
    String episodeUrl,
    bool Function(List<VideoSource> streams) accept,
  ) async {
    final r = await _playback.resolveForPlayback(
      episodeUrl,
      accept: accept,
      category: _cutFor(episodeUrl),
    );
    return (streams: r.streams, sourceId: r.match.sourceId);
  }

  @override
  Future<({List<VideoSource> sources, bool done})> polledSources(
    String episodeUrl, {
    String? sourceId,
  }) async =>
      _playback.polledSources(episodeUrl, category: _cutFor(episodeUrl));

  /// Title metadata for play-time resolution — cached from detail/browse.
  Future<({String title, String? alt, int? malId})> titleFor(
    ZCanonical c, {
    bool requireStartDate = false,
  }) async {
    var t = _titles[c.key];
    if (t != null && (!requireStartDate || _startDates.containsKey(c.key))) {
      return t;
    }
    final d = _isTmdb(c.kind)
        ? await _viaVideo((x) => x.detail(c))
        : await _viaAnime((x) => x.detail(c));
    t = (title: d.title, alt: d.englishTitle, malId: d.malId);
    _titles[c.key] = t;
    _rememberStartDate(c, d.startDate);
    return t;
  }

  void _rememberStartDate(ZCanonical c, DateTime? date) {
    if (date == null || _startDates[c.key] == date) return;
    _startDates[c.key] = date;
    _animeSeasonCache.remove(c.key);
  }

  void _remember(MediaItem i) {
    final c = ZmodeIds.parseShow(i.url);
    if (c != null) {
      _titles[c.key] = (title: i.title, alt: i.englishTitle, malId: i.malId);
      if (i.tmdbId != null && i.tmdbId! > 0) _tmdbByKey[c.key] = i.tmdbId!;
      if (i.imdbId != null && i.imdbId!.startsWith('tt')) {
        _imdbByKey[c.key] = i.imdbId!;
      }
    }
  }
}
