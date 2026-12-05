import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../models/video_source.dart';
import '../provider/provider_manager.dart';
import '../repository/catalogue_repository.dart';
import '../repository/source_repository.dart';
import '../stremio/stremio_provider.dart';
import '../stremio/stremio_ref.dart';
import '../torrent/torrent_util.dart';
import '../zmode/match_store.dart';
import '../zmode/playback_resolver.dart';
import '../zmode/zmode_ids.dart';
import 'playback_prefs.dart';
import 'source_selection.dart' as source_sel show matchesNormalizedServer, normalizeServerName;
import 'source_selection.dart' show awaitOrEmpty, pickDefault;
import 'title_prefs.dart';

/// Slot for bounded stream pre-caching. Each slot owns at most one active task.
enum PrecacheSlot { title, next }

/// Engine-specific pre-cache backend (ExoPlayer Kotlin or Dart MPV loopback).
abstract class StreamPrecacheBackend {
  Future<void> precache({
    required PrecacheSlot slot,
    required VideoSource source,
    required int targetSeconds,
    required int maxBytes,
  });

  Future<void> cancel(PrecacheSlot slot);

  Future<void> cancelAll();
}

/// Coordinates title-open link prefetching, 2–5s pre-caching, Stremio Mode,
/// and same-server next-episode resolution with optional 4–10s early caching.
///
/// Consumes [PlaybackResolver] read-only (never modifies Auto Resolve logic).
class PlaybackPrefetchService {
  PlaybackPrefetchService({
    required PlaybackPrefs prefs,
    SourceRepository? sourceRepository,
    CatalogueRepository? catalogueRepository,
    StremioProvider? stremioProvider,
    PlaybackResolver? playbackResolver,
    MatchStore? matchStore,
    TitlePrefsStore? titlePrefs,
    Future<T> Function<T>(Future<T> Function())? runInBackground,
  }) : _prefs = prefs,
       _sourceRepository = sourceRepository,
       _catalogueRepository = catalogueRepository,
       _stremioProvider = stremioProvider,
       _playbackResolver = playbackResolver,
       _matchStore = matchStore,
       _titlePrefs = titlePrefs,
       _runInBackground = runInBackground;

  static const Duration cacheTtl = Duration(minutes: 2);
  static const int _maxCacheEntries = 16;

  /// 2–5s title-open pre-cache bounds (mobile-safe).
  static const int titlePrecacheSeconds = 4;
  static const int titlePrecacheMaxBytes = 4 * 1024 * 1024;

  /// 4–10s early next-episode pre-cache bounds.
  static const int nextPrecacheSeconds = 7;
  static const int nextPrecacheMaxBytes = 8 * 1024 * 1024;

  final PlaybackPrefs _prefs;
  final SourceRepository? _sourceRepository;
  final CatalogueRepository? _catalogueRepository;
  final StremioProvider? _stremioProvider;
  final PlaybackResolver? _playbackResolver;
  final MatchStore? _matchStore;
  final TitlePrefsStore? _titlePrefs;
  final Future<T> Function<T>(Future<T> Function())? _runInBackground;

  StreamPrecacheBackend? _backend;

  /// Registers the active pre-cache backend (ExoPlayer on Android phone or
  /// MPV loopback proxy).
  void registerBackend(StreamPrecacheBackend? backend) {
    if (identical(_backend, backend)) return;
    final previous = _backend;
    _backend = backend;
    if (previous != null) {
      unawaited(previous.cancelAll().catchError((_) {}));
    }
  }

  StreamPrecacheBackend? get backend => _backend;

  final Map<String, Future<List<VideoSource>>> _inFlight = {};
  final LinkedHashMap<String, ({DateTime at, List<VideoSource> sources})>
  _cache = LinkedHashMap();
  final Map<String, String> _resolvedWinnerByKey = {};

  int _titleScopeId = 0;
  int _nextScopeId = 0;
  String? _activeTitleKey;

  /// Whether [positionMs] / [durationMs] / [bufferedAheadMs] satisfies
  /// next-episode pre-fetch timing without starving active startup buffering.
  bool shouldPreheatNextEpisode({
    required int positionMs,
    required int durationMs,
    int bufferedAheadMs = -1,
    bool isPlaying = true,
    bool isBuffering = false,
    bool inOutro = false,
  }) {
    if (!_prefs.prefetchNextEpisode || !isPlaying || isBuffering) return false;
    if (inOutro || (durationMs > 0 && positionMs >= durationMs * 0.85)) {
      return true;
    }
    if (!_prefs.cacheNextEpisodeEarly) return false;
    if (positionMs < 20000) return false;
    if (bufferedAheadMs >= 0 && bufferedAheadMs < 15000) return false;
    return true;
  }

  /// Normalizes a server/provider display label (e.g. `"Vidstream-1 · 1080p [Sub]"`
  /// → `"vidstream-1 [sub]"`) so minor resolution/punctuation formatting differences
  /// between episodes still lock onto the exact same server.
  static String normalizeServerName(String? raw) =>
      source_sel.normalizeServerName(raw);

  /// Returns true when [candidate] matches [serverName] via exact/normalized
  /// equality, or same server base name when audio cut matches.
  static bool matchesNormalizedServer(
    String? candidate,
    String? serverName, {
    AudioKind? candidateKind,
    AudioKind? wantedKind,
  }) => source_sel.matchesNormalizedServer(
    candidate,
    serverName,
    candidateKind: candidateKind,
    wantedKind: wantedKind,
  );

  /// Picks the first playable stream in list order, skipping unplayable/torrent
  /// URLs when [allowTorrent] is false or [preferHttpOnly] is true.
  static VideoSource? pickFirstPlayableSource(
    List<VideoSource> sources, {
    bool allowTorrent = true,
    bool preferHttpOnly = false,
  }) {
    for (final s in sources) {
      if (s.url.trim().isEmpty) continue;
      if (!allowTorrent &&
          (s.container == SourceContainer.torrent || isTorrentUrl(s.url))) {
        continue;
      }
      if (preferHttpOnly && !_isPrecacheable(s)) continue;
      return s;
    }
    return null;
  }

  static bool _hasPlayable(
    List<VideoSource> sources, {
    required bool allowTorrent,
  }) => pickFirstPlayableSource(sources, allowTorrent: allowTorrent) != null;

  /// Tracks the resolved underlying provider sourceId (e.g. `cs:AniKoto`) for
  /// [episodeUrl], including `sourcesFrom` next-episode resolutions where
  /// read-only [PlaybackResolver.resolvedSourceId] was not populated.
  String? resolvedSourceIdFor({
    required String sourceId,
    required String episodeUrl,
    String category = 'sub',
    String? showUrl,
    bool allowTorrent = false,
  }) {
    final key = cacheKey(
      sourceId: sourceId,
      episodeUrl: episodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );
    final tracked = _resolvedWinnerByKey[key];
    if (tracked != null && tracked.isNotEmpty) return tracked;
    if (sourceId == ZmodeIds.sourceId || ZmodeIds.isZ(episodeUrl)) {
      final resolved = _playbackResolver?.resolvedSourceId(
        episodeUrl,
        category: category,
      );
      if (resolved != null && resolved.isNotEmpty) return resolved;
      final canonical = ZmodeIds.parseShow(showUrl ?? '');
      if (canonical != null) {
        return _matchStore?.bestFor(canonical)?.sourceId;
      }
    }
    return sourceId.isNotEmpty && sourceId != ZmodeIds.sourceId
        ? sourceId
        : null;
  }

  void recordResolvedSourceId({
    required String sourceId,
    required String episodeUrl,
    required String winnerSourceId,
    String category = 'sub',
    bool allowTorrent = false,
  }) {
    if (winnerSourceId.isEmpty || winnerSourceId == ZmodeIds.sourceId) return;
    final key = cacheKey(
      sourceId: sourceId,
      episodeUrl: episodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );
    _resolvedWinnerByKey[key] = winnerSourceId;
  }

  /// Canonical cache key shared by title-open prefetch, pre-cache, and Play.
  static String cacheKey({
    required String sourceId,
    required String episodeUrl,
    String category = 'sub',
    bool allowTorrent = false,
  }) {
    final isStremio =
        sourceId == stremioSourceId || StremioRef.isRef(episodeUrl);
    if (isStremio) {
      return 'stremio|$episodeUrl|$allowTorrent';
    }
    if (ZmodeIds.isZ(episodeUrl) || sourceId == ZmodeIds.sourceId) {
      return 'zm|$episodeUrl|$category';
    }
    return '$sourceId|$episodeUrl';
  }

  Future<T> _background<T>(Future<T> Function() fn) {
    final runner = _runInBackground;
    if (runner != null) return runner(fn);
    return ProviderManager.inBackground(fn);
  }

  /// Joins any active in-flight prefetch or returns a fresh cached entry.
  /// Returns null when nothing is cached/in-flight (caller resolves normally).
  Future<List<VideoSource>?> joinOrCached({
    required String sourceId,
    required String episodeUrl,
    String category = 'sub',
    bool allowTorrent = false,
  }) async {
    final key = cacheKey(
      sourceId: sourceId,
      episodeUrl: episodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );
    final active = _inFlight[key];
    if (active != null) {
      // A failed in-flight lookup counts as empty so the caller resolves fresh.
      final joined = await awaitOrEmpty(active);
      if (joined.isNotEmpty) return joined;
    }
    final hit = _cache[key];
    if (hit != null) {
      if (DateTime.now().difference(hit.at) < cacheTtl &&
          hit.sources.isNotEmpty) {
        return hit.sources;
      }
      _cache.remove(key);
    }
    return null;
  }

  /// Resolves [episodeUrl] while joining any active in-flight prefetch for the
  /// exact same cache key. Never cancels an active prefetch; falls back
  /// transparently to [freshResolve] if cached/prefetched links are empty or
  /// fail.
  Future<List<VideoSource>> resolveOrJoin({
    required String sourceId,
    required String episodeUrl,
    required Future<List<VideoSource>> Function() freshResolve,
    String category = 'sub',
    bool allowTorrent = false,
  }) async {
    final cached = await joinOrCached(
      sourceId: sourceId,
      episodeUrl: episodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );
    if (cached != null && cached.isNotEmpty) return cached;
    final key = cacheKey(
      sourceId: sourceId,
      episodeUrl: episodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );
    final active = _inFlight[key];
    if (active != null) {
      // A failed in-flight lookup counts as empty so the caller resolves fresh.
      final joined = await awaitOrEmpty(active);
      if (joined.isNotEmpty) return joined;
    }
    final future = freshResolve();
    _inFlight[key] = future;
    try {
      final resolved = await future;
      if (resolved.isNotEmpty && identical(_inFlight[key], future)) {
        _putCache(key, resolved);
      }
      return resolved;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  /// Drops cached and in-flight entries for [episodeUrl] (used on Retry / Reload).
  void invalidate({
    required String sourceId,
    required String episodeUrl,
    String category = 'sub',
    bool allowTorrent = false,
  }) {
    final key = cacheKey(
      sourceId: sourceId,
      episodeUrl: episodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );
    _cache.remove(key);
    _inFlight.remove(key);
    _resolvedWinnerByKey.remove(key);
    if (sourceId == stremioSourceId || StremioRef.isRef(episodeUrl)) {
      _stremioProvider?.invalidatePrefetch(episodeUrl);
    }
    if (sourceId != ZmodeIds.sourceId && !ZmodeIds.isZ(episodeUrl)) {
      _sourceRepository?.invalidateSources(
        episodeUrl,
        sourceId: sourceId,
        includePrefetch: true,
      );
    }
  }

  /// Title-open background prefetch (fetch only — never auto-plays).
  ///
  /// When [PlaybackPrefs.precachePrefetchedLink] is enabled, also starts a
  /// bounded 2–5s pre-cache of the predicted default/remembered stream.
  Future<void> prefetchTitleEpisode({
    required String sourceId,
    required String episodeUrl,
    required String showUrl,
    String category = 'sub',
    List<String> availableCategories = const [],
    String? matchedSourceId,
    bool allowTorrent = false,
    bool isLive = false,
  }) async {
    if (isLive || !_prefs.autoPrefetchOnTitleOpen) return;

    final titleIdentity = '$sourceId|$showUrl|$episodeUrl|$category';
    if (_activeTitleKey != titleIdentity) {
      _titleScopeId++;
      _activeTitleKey = titleIdentity;
      // Cancel any previous title's 2–5s pre-cache when switching titles.
      unawaited(
        _backend?.cancel(PrecacheSlot.title).catchError((_) {}) ??
            Future<void>.value(),
      );
    }
    final scope = _titleScopeId;
    final key = cacheKey(
      sourceId: sourceId,
      episodeUrl: episodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );

    List<VideoSource> sources = const [];
    final warm = await joinOrCached(
      sourceId: sourceId,
      episodeUrl: episodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );
    if (warm != null && warm.isNotEmpty) {
      sources = warm;
    } else {
      final future = _fetchTitleSources(
        sourceId: sourceId,
        episodeUrl: episodeUrl,
        showUrl: showUrl,
        category: category,
        matchedSourceId: matchedSourceId,
        allowTorrent: allowTorrent,
      );
      if (future == null) return;
      _inFlight[key] = future;
      try {
        sources = await future;
        if (sources.isNotEmpty && identical(_inFlight[key], future)) {
          _putCache(key, sources);
        }
      } catch (_) {
        sources = const [];
      } finally {
        if (identical(_inFlight[key], future)) {
          _inFlight.remove(key);
        }
      }
    }

    final isStremio =
        sourceId == stremioSourceId || StremioRef.isRef(episodeUrl);
    final canPrecache =
        _prefs.precachePrefetchedLink &&
        (!isStremio || _prefs.precacheStremioStreams);
    if (sources.isEmpty || scope != _titleScopeId || !canPrecache) {
      return;
    }

    VideoSource? pick;
    if (isStremio) {
      final saved =
          (!_prefs.autoSelectFirstPrefetchedLink && _titlePrefs != null)
          ? _titlePrefs.preferredStremioLink(
              episodeUrl,
              sources,
              showUrl: showUrl,
            )
          : null;
      pick = (saved != null && _isPrecacheable(saved))
          ? saved
          : pickFirstPlayableSource(
              sources,
              allowTorrent: false,
              preferHttpOnly: true,
            );
    } else if (_prefs.autoSelectFirstPrefetchedLink) {
      pick = pickFirstPlayableSource(sources, allowTorrent: allowTorrent);
    } else {
      pick = pickPredictedSource(
        sources: sources,
        sourceId: sourceId,
        episodeUrl: episodeUrl,
        showUrl: showUrl,
        category: category,
        availableCategories: availableCategories,
        allowTorrent: allowTorrent,
      );
    }
    if (pick == null || !_isPrecacheable(pick)) return;
    final stillCanPrecache =
        _prefs.precachePrefetchedLink &&
        (!isStremio || _prefs.precacheStremioStreams);
    if (scope != _titleScopeId || !stillCanPrecache) return;
    try {
      await _backend?.precache(
        slot: PrecacheSlot.title,
        source: pick,
        targetSeconds: titlePrecacheSeconds,
        maxBytes: titlePrecacheMaxBytes,
      );
    } catch (_) {
      // Pre-cache is strictly best-effort.
    }
  }

  Future<List<VideoSource>>? _fetchTitleSources({
    required String sourceId,
    required String episodeUrl,
    required String showUrl,
    required String category,
    String? matchedSourceId,
    required bool allowTorrent,
  }) {
    if (sourceId == stremioSourceId || StremioRef.isRef(episodeUrl)) {
      final stremio = _stremioProvider;
      if (stremio == null) return null;
      return _background(
        () => stremio
            .getVideoSources(
              episodeUrl,
              fast: true,
              allowTorrent: allowTorrent,
            )
            .catchError((_) => <VideoSource>[]),
      );
    }
    if (sourceId == ZmodeIds.sourceId || ZmodeIds.isZ(episodeUrl)) {
      final resolver = _playbackResolver;
      final canonical = ZmodeIds.parseShow(showUrl);
      final explicitMatched =
          matchedSourceId != null &&
              matchedSourceId.isNotEmpty &&
              matchedSourceId != ZmodeIds.sourceId
          ? matchedSourceId
          : null;
      final pinnedSourceId =
          explicitMatched ??
          resolver?.resolvedSourceId(episodeUrl, category: category) ??
          (canonical != null ? _matchStore?.bestFor(canonical)?.sourceId : null);
      if (pinnedSourceId == null || pinnedSourceId.isEmpty) return null;
      if (resolver != null) {
        return _background(() async {
          // Resolve only against the matched source first (avoids 6–12s
          // secondary sweeps like Stremio when matched source succeeds).
          final pinned = await resolver
              .sourcesFrom(
                episodeUrl,
                pinnedSourceId,
                fast: true,
                category: category,
              )
              .catchError((_) => <VideoSource>[]);
          if (pinned.isNotEmpty) {
            recordResolvedSourceId(
              sourceId: sourceId,
              episodeUrl: episodeUrl,
              winnerSourceId: pinnedSourceId,
              category: category,
              allowTorrent: allowTorrent,
            );
            return pinned;
          }
          // Fall back to Auto Resolve only if the matched source had 0 streams.
          try {
            final r = await resolver.resolveForPlayback(
              episodeUrl,
              fast: true,
              category: category,
            );
            if (r.streams.isNotEmpty) {
              recordResolvedSourceId(
                sourceId: sourceId,
                episodeUrl: episodeUrl,
                winnerSourceId: r.match.sourceId,
                category: category,
                allowTorrent: allowTorrent,
              );
            }
            return r.streams;
          } catch (_) {
            return <VideoSource>[];
          }
        });
      }
      final cat = _catalogueRepository;
      if (cat == null) return null;
      return _background(
        () => cat
            .sources(episodeUrl, sourceId: pinnedSourceId, fast: true)
            .catchError((_) => <VideoSource>[]),
      );
    }
    final repo = _sourceRepository;
    if (repo != null) {
      return _background(
        () => repo
            .sources(episodeUrl, sourceId: sourceId, fast: true)
            .catchError((_) => <VideoSource>[]),
      );
    }
    final cat = _catalogueRepository;
    if (cat == null) return null;
    return _background(
      () => cat
          .sources(episodeUrl, sourceId: sourceId, fast: true)
          .catchError((_) => <VideoSource>[]),
    );
  }

  /// Resolves or prefetches the next episode with **Same-Server / Provider /
  /// `bingeGroup` Priority First**, falling back to the active extension /
  /// Stremio / read-only Auto Resolve ONLY when the active server lacks it.
  ///
  /// When [allowEarlyCache] is true and [PlaybackPrefs.cacheNextEpisodeEarly]
  /// is enabled, pre-caches 4–10s of the winning next-episode stream.
  Future<List<VideoSource>> prefetchNextEpisode({
    required String sourceId,
    required String nextEpisodeUrl,
    String? currentEpisodeUrl,
    String? showUrl,
    String category = 'sub',
    List<String> availableCategories = const [],
    VideoSource? activeSource,
    String? activeSourceId,
    String? serverName,
    String? bingeGroup,
    bool allowTorrent = false,
    bool allowEarlyCache = true,
    bool force = false,
  }) async {
    if (!force && !_prefs.prefetchNextEpisode) return const [];

    final effectiveServerName =
        (serverName != null && serverName.trim().isNotEmpty)
        ? serverName.trim()
        : activeSource?.label?.trim();
    final effectiveBingeGroup =
        (bingeGroup != null && bingeGroup.trim().isNotEmpty)
        ? bingeGroup.trim()
        : activeSource?.bingeGroup?.trim();

    final scope = ++_nextScopeId;
    final key = cacheKey(
      sourceId: sourceId,
      episodeUrl: nextEpisodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );

    final warm = await joinOrCached(
      sourceId: sourceId,
      episodeUrl: nextEpisodeUrl,
      category: category,
      allowTorrent: allowTorrent,
    );
    List<VideoSource> resolved;
    if (warm != null && warm.isNotEmpty) {
      resolved = warm;
    } else {
      final future = _resolveNextWithSameServerPriority(
        sourceId: sourceId,
        nextEpisodeUrl: nextEpisodeUrl,
        currentEpisodeUrl: currentEpisodeUrl,
        showUrl: showUrl,
        category: category,
        activeSource: activeSource,
        activeSourceId: activeSourceId,
        serverName: effectiveServerName,
        bingeGroup: effectiveBingeGroup,
        allowTorrent: allowTorrent,
      );
      _inFlight[key] = future;
      try {
        resolved = await future;
        if (resolved.isNotEmpty && identical(_inFlight[key], future)) {
          _putCache(key, resolved);
        }
      } catch (_) {
        resolved = const [];
      } finally {
        if (identical(_inFlight[key], future)) {
          _inFlight.remove(key);
        }
      }
    }

    if (resolved.isEmpty ||
        !allowEarlyCache ||
        scope != _nextScopeId ||
        !_prefs.cacheNextEpisodeEarly) {
      return resolved;
    }

    final pick = pickPredictedSource(
      sources: resolved,
      sourceId: sourceId,
      episodeUrl: nextEpisodeUrl,
      showUrl: showUrl,
      category: category,
      availableCategories: availableCategories,
      activeSource: activeSource,
      serverName: effectiveServerName,
      bingeGroup: effectiveBingeGroup,
      allowTorrent: allowTorrent,
    );
    if (pick != null &&
        _isPrecacheable(pick) &&
        scope == _nextScopeId &&
        _prefs.cacheNextEpisodeEarly) {
      try {
        await _backend?.precache(
          slot: PrecacheSlot.next,
          source: pick,
          targetSeconds: nextPrecacheSeconds,
          maxBytes: nextPrecacheMaxBytes,
        );
      } catch (_) {
        // Early next-episode cache is best-effort.
      }
    }
    return resolved;
  }

  Future<List<VideoSource>> _resolveNextWithSameServerPriority({
    required String sourceId,
    required String nextEpisodeUrl,
    String? currentEpisodeUrl,
    String? showUrl,
    required String category,
    VideoSource? activeSource,
    String? activeSourceId,
    String? serverName,
    String? bingeGroup,
    required bool allowTorrent,
  }) async {
    final isStremio =
        sourceId == stremioSourceId || StremioRef.isRef(nextEpisodeUrl);
    if (isStremio) {
      final stremio = _stremioProvider;
      if (stremio == null) return const [];
      final rememberedGroup =
          bingeGroup ??
          activeSource?.bingeGroup ??
          (showUrl != null && showUrl.isNotEmpty
              ? _titlePrefs?.stremioBingeGroup(showUrl)
              : null);
      // 1. Same addon + same bingeGroup/serverName (or next best on same addon) first.
      final sameAddon = await stremio
          .resolveSameServerNext(
            nextEpisodeUrl,
            bingeGroup: rememberedGroup,
            label: serverName ?? activeSource?.label,
            streamUrl: activeSource?.url,
            allowTorrent: allowTorrent,
          )
          .catchError((_) => <VideoSource>[]);
      if (_hasPlayable(sameAddon, allowTorrent: allowTorrent)) {
        return sameAddon;
      }
      // 2. Cross-addon fallback ONLY when active addon had 0 playable streams.
      return stremio
          .getVideoSources(
            nextEpisodeUrl,
            fast: true,
            allowTorrent: allowTorrent,
          )
          .catchError((_) => <VideoSource>[]);
    }

    if (sourceId == ZmodeIds.sourceId || ZmodeIds.isZ(nextEpisodeUrl)) {
      final resolver = _playbackResolver;
      if (resolver != null) {
        final explicitActive =
            activeSourceId != null &&
                activeSourceId.isNotEmpty &&
                activeSourceId != ZmodeIds.sourceId
            ? activeSourceId
            : null;
        final trackedCurrent = currentEpisodeUrl != null
            ? _resolvedWinnerByKey[cacheKey(
                sourceId: sourceId,
                episodeUrl: currentEpisodeUrl,
                category: category,
                allowTorrent: allowTorrent,
              )]
            : null;
        final canonical = ZmodeIds.parseShow(showUrl ?? '');
        final activeWinnerId =
            explicitActive ??
            trackedCurrent ??
            (currentEpisodeUrl != null
                ? resolver.resolvedSourceId(
                    currentEpisodeUrl,
                    category: category,
                  )
                : null) ??
            (canonical != null ? _matchStore?.bestFor(canonical)?.sourceId : null);
        // 1 & 2. Lock to active extension (`activeWinnerId`) first: exact/normalized
        // same server is chosen by `pickPredictedSource`, else next best stream on
        // THAT same extension.
        if (activeWinnerId != null && activeWinnerId.isNotEmpty) {
          final sameExtension = await resolver
              .sourcesFrom(
                nextEpisodeUrl,
                activeWinnerId,
                fast: true,
                category: category,
              )
              .catchError((_) => <VideoSource>[]);
          if (_hasPlayable(sameExtension, allowTorrent: allowTorrent)) {
            recordResolvedSourceId(
              sourceId: sourceId,
              episodeUrl: nextEpisodeUrl,
              winnerSourceId: activeWinnerId,
              category: category,
              allowTorrent: allowTorrent,
            );
            return sameExtension;
          }
        }
        // 3. Fallback to other extensions ONLY when active extension has 0 playable streams.
        return resolver
            .resolveForPlayback(nextEpisodeUrl, fast: true, category: category)
            .then((r) {
              if (r.streams.isNotEmpty) {
                recordResolvedSourceId(
                  sourceId: sourceId,
                  episodeUrl: nextEpisodeUrl,
                  winnerSourceId: r.match.sourceId,
                  category: category,
                  allowTorrent: allowTorrent,
                );
              }
              return r.streams;
            })
            .catchError((_) => <VideoSource>[]);
      }
      final cat = _catalogueRepository;
      if (cat == null) return const [];
      return cat
          .sources(nextEpisodeUrl, sourceId: sourceId, fast: true)
          .catchError((_) => <VideoSource>[]);
    }

    // Standard single-source extension: resolve from active sourceId.
    final repo = _sourceRepository;
    if (repo != null) {
      return repo
          .sources(nextEpisodeUrl, sourceId: sourceId, fast: true)
          .catchError((_) => <VideoSource>[]);
    }
    final cat = _catalogueRepository;
    if (cat == null) return const [];
    return cat
        .sources(nextEpisodeUrl, sourceId: sourceId, fast: true)
        .catchError((_) => <VideoSource>[]);
  }

  /// Picks the stream in strict priority:
  /// (1) exact `bingeGroup` or exact/normalized `serverName` match,
  /// (2) remembered Stremio link / title server label (exact or normalized),
  /// (3) next best playable stream within the same source.
  VideoSource? pickPredictedSource({
    required List<VideoSource> sources,
    required String sourceId,
    required String episodeUrl,
    String? showUrl,
    String category = 'sub',
    List<String> availableCategories = const [],
    VideoSource? activeSource,
    String? serverName,
    String? bingeGroup,
    bool allowTorrent = true,
  }) {
    if (sources.isEmpty) return null;
    final pool = allowTorrent
        ? sources
        : [
            for (final s in sources)
              if (s.container != SourceContainer.torrent && !isTorrentUrl(s.url))
                s,
          ];
    final candidates = pool.isNotEmpty ? pool : sources;
    final wantedKind = availableCategories.length > 1
        ? (category == 'dub' ? AudioKind.dub : AudioKind.sub)
        : (activeSource?.kind ?? AudioKind.unknown);

    final activeBinge = (bingeGroup != null && bingeGroup.trim().isNotEmpty)
        ? bingeGroup.trim()
        : activeSource?.bingeGroup?.trim();
    if (activeBinge != null && activeBinge.isNotEmpty) {
      for (final s in candidates) {
        if (s.bingeGroup?.trim() == activeBinge) return s;
      }
    }

    final activeLabel = (serverName != null && serverName.trim().isNotEmpty)
        ? serverName.trim()
        : activeSource?.label?.trim();
    if (activeLabel != null && activeLabel.isNotEmpty) {
      for (final s in candidates) {
        if ((s.label ?? '').trim().toLowerCase() ==
            activeLabel.toLowerCase()) {
          return s;
        }
      }
      final normTarget = normalizeServerName(activeLabel);
      if (normTarget.isNotEmpty) {
        for (final s in candidates) {
          if (normalizeServerName(s.label) == normTarget) return s;
        }
      }
      for (final s in candidates) {
        if (matchesNormalizedServer(
          s.label,
          activeLabel,
          candidateKind: s.kind,
          wantedKind: wantedKind,
        )) {
          return s;
        }
      }
    }

    if (activeBinge == null &&
        (activeLabel == null || activeLabel.isEmpty) &&
        _prefs.autoSelectFirstPrefetchedLink) {
      final first = pickFirstPlayableSource(
        candidates,
        allowTorrent: allowTorrent,
      );
      if (first != null) return first;
    }

    if ((sourceId == stremioSourceId || StremioRef.isRef(episodeUrl)) &&
        _titlePrefs != null) {
      final saved = _titlePrefs.preferredStremioLink(
        episodeUrl,
        candidates,
        showUrl: showUrl,
      );
      if (saved != null) return saved;
    }

    if (showUrl != null && showUrl.isNotEmpty && _titlePrefs != null) {
      final savedLabel = _titlePrefs.sourceLabel(sourceId, showUrl);
      if (savedLabel != null && savedLabel.isNotEmpty) {
        for (final s in candidates) {
          if (matchesNormalizedServer(
            s.label,
            savedLabel,
            candidateKind: s.kind,
            wantedKind: wantedKind,
          )) {
            return s;
          }
        }
      }
    }

    final preferKind = availableCategories.length > 1
        ? (category == 'dub' ? AudioKind.dub : AudioKind.sub)
        : AudioKind.unknown;
    final preferQuality =
        (showUrl != null && showUrl.isNotEmpty
            ? _titlePrefs?.quality(sourceId, showUrl)
            : null) ??
        _prefs.defaultQuality;
    return pickDefault(
      candidates,
      prefer: preferKind,
      preferQuality: preferQuality,
    );
  }

  /// Immediately cancels any pending/active title-open pre-cache.
  Future<void> cancelTitlePrefetch() {
    _titleScopeId++;
    _activeTitleKey = null;
    return _backend?.cancel(PrecacheSlot.title).catchError((_) {}) ??
        Future<void>.value();
  }

  /// Immediately cancels any pending/active early next-episode pre-cache.
  Future<void> cancelNextPrecache() {
    _nextScopeId++;
    return _backend?.cancel(PrecacheSlot.next).catchError((_) {}) ??
        Future<void>.value();
  }

  /// Cancels all active pre-caches across both slots.
  Future<void> cancelAllPrecaches() {
    _titleScopeId++;
    _nextScopeId++;
    _activeTitleKey = null;
    return _backend?.cancelAll().catchError((_) {}) ?? Future<void>.value();
  }

  /// Called when the user toggles "Pre-cache prefetched link (2–5s)".
  Future<void> onPrecachePrefetchedLinkChanged(bool enabled) async {
    await _prefs.setPrecachePrefetchedLink(enabled);
    if (!enabled) await cancelTitlePrefetch();
  }

  /// Called when the user toggles "Pre-cache Stremio streams (2–5s)".
  Future<void> onPrecacheStremioStreamsChanged(bool enabled) async {
    await _prefs.setPrecacheStremioStreams(enabled);
    if (!enabled &&
        (_activeTitleKey?.startsWith('$stremioSourceId|') ?? false)) {
      await cancelTitlePrefetch();
    }
  }

  /// Called when the user toggles "Cache next episode early (4–10s)".
  Future<void> onCacheNextEpisodeEarlyChanged(bool enabled) async {
    await _prefs.setCacheNextEpisodeEarly(enabled);
    if (!enabled) await cancelNextPrecache();
  }

  static bool _isPrecacheable(VideoSource s) {
    if (s.isDrm || s.container == SourceContainer.torrent) return false;
    if (isTorrentUrl(s.url)) return false;
    final uri = Uri.tryParse(s.url);
    final scheme = uri?.scheme.toLowerCase() ?? '';
    return scheme == 'http' || scheme == 'https';
  }

  void _putCache(String key, List<VideoSource> sources) {
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = (at: DateTime.now(), sources: sources);
  }

  @visibleForTesting
  int get cacheSize => _cache.length;

  @visibleForTesting
  int get inFlightCount => _inFlight.length;
}
