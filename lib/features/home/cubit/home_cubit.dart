import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart' show debugPrint, ValueNotifier;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';

import '../../../core/anilist/anilist_network_policy.dart';
import '../../../core/app_mode.dart';
import '../../../core/di/injector.dart';
import '../../../core/error/exceptions.dart';
import '../../../core/error/network_failure.dart';
import '../../../core/lnreader/novel_cloudflare.dart';
import '../../../core/models/home_row.dart';
import '../../../core/models/home_section.dart';
import '../../../core/models/media_item.dart';
import '../../../core/mode/content_mode.dart';
import '../../../core/mode/content_mode_cubit.dart';
import '../../../core/platform/apple_tv.dart';
import '../../../core/state/active_source_cubit.dart';
import '../../../core/repository/catalogue_repository.dart';
import '../../../core/tracker/tracker.dart';
import '../../../core/tracker/tracker_hub.dart';
import '../../../core/ui/home_rows_prefs.dart';
import '../../../core/zmode/home_layouts.dart';
import '../../../core/zmode/metadata_provider_prefs.dart';
import '../../../core/zmode/metadata_repository.dart';
import '../../../core/zmode/zmode_ids.dart';
import '../../../core/zmode/zmode_module.dart' show browseKindFor;
import '../../../core/zmode/zmode_prefs.dart';
import 'home_cache.dart';
import 'home_rows_composer.dart';
import 'tracker_home_rows.dart';

final _sl = GetIt.instance;

/// Immutable view-state for the Home screen. The rows are CloudStream-style:
/// the active provider decides what sections exist (and what they're named),
/// so the cubit just holds whatever [SourceRepository.home] returns.
///
/// A null [sections] means "not yet loaded OR failed". The first section also
/// feeds the hero carousel via [heroItems]; the screen renders the remaining
/// sections as browse rows.
///
/// [rows] is the merged, user-arranged view of the same load: local continue
/// row, tracker rows (when enabled in Settings → Interface → Appearance →
/// Home rows) and
/// the provider sections, in the saved order. Additive on top of [sections],
/// which stays the raw fetch so the empty/offline/hero logic is unchanged.
class HomeState extends Equatable {
  const HomeState({
    this.sections,
    this.loading = false,
    this.cloudflareUrl,
    this.offline = false,
    this.rateLimitedSeconds,
    this.rows,
  });

  /// The provider's named home rows, in order. Null until the first load.
  final List<HomeSection>? sections;

  /// True while the rows are being (re)fetched.
  final bool loading;

  /// Set when the active (Mihon) source is blocked by a Cloudflare challenge the
  /// headless solver couldn't pass — the URL to open in the visible WebView
  /// solve. Null in every other state. Drives the "Solve Cloudflare" empty view.
  final String? cloudflareUrl;

  /// The last load failed because the request never left the device — no
  /// route, DNS down, captive portal. Distinct from a source that answered
  /// with nothing: both used to render as "this source returned nothing",
  /// which sent people to reinstall extensions over a dropped connection.
  final bool offline;

  /// Seconds until the metadata provider will answer again, when the load
  /// failed because we are rate-limited. Null in every other case — a limit
  /// passes on its own, and saying how long is the difference between waiting
  /// and hunting a fault that isn't there.
  final int? rateLimitedSeconds;

  /// The merged arrangement the screens render. Null until the first load
  /// completes (skeletons show meanwhile), kept as-is across reloads so a
  /// refresh never flashes the rows away.
  final List<HomeRow>? rows;

  /// Items that drive the hero carousel. Prefers the Trending section — the
  /// banner is a trending spotlight, same as every catalogue names one (Simkl
  /// prefixes its titles, hence the startsWith) — so the opening row can be
  /// something else (recently released) without changing what the banner
  /// shows. Falls back to the first section for sources with no Trending row
  /// (CloudStream feeds, Aniyomi/Mihon Popular), which is every non-Z source.
  /// Empty until something loads.
  List<MediaItem> get heroItems {
    final s = sections;
    if (s == null || s.isEmpty) return const [];
    if (s.first.more?.sourceId == 'stremio') return stremioHeroItems(s);
    for (final section in s) {
      if (section.title.startsWith('Trending')) return section.items;
    }
    return s.first.items;
  }

  HomeState copyWith({
    List<HomeSection>? sections,
    bool? loading,
    String? cloudflareUrl,
    bool? offline,
    int? rateLimitedSeconds,
    List<HomeRow>? rows,
  }) => HomeState(
    sections: sections ?? this.sections,
    loading: loading ?? this.loading,
    cloudflareUrl: cloudflareUrl ?? this.cloudflareUrl,
    offline: offline ?? this.offline,
    rateLimitedSeconds: rateLimitedSeconds ?? this.rateLimitedSeconds,
    rows: rows ?? this.rows,
  );

  @override
  List<Object?> get props => [
    sections,
    loading,
    cloudflareUrl,
    offline,
    rateLimitedSeconds,
    rows,
  ];
}

/// Owns the Home rows. Delegates entirely to [SourceRepository.home], which
/// returns the active provider's own sections (or a default set for providers
/// without `getHome`). No `sourceId` is passed — `home` uses the active source
/// by design, so a source switch simply re-runs [load].
///
/// The tracker library for the tracker-driven rows is read through
/// [TrackerHub] (optional so existing tests and DI setups keep working) and
/// cached for the session; connecting or disconnecting a tracker invalidates
/// the cache and re-merges.
class HomeCubit extends Cubit<HomeState> {
  HomeCubit(this._repo, {TrackerHub? trackerHub})
    : _hub = trackerHub,
      super(const HomeState());

  final CatalogueRepository _repo;
  final TrackerHub? _hub;

  TrackerHub? get _hubOrNull =>
      _hub ?? (_sl.isRegistered<TrackerHub>() ? _sl<TrackerHub>() : null);

  /// Monotonic load id. Each [load] bumps it; a fetch only emits its result if
  /// it's still the latest. This makes source switches "latest wins" — a slow
  /// previous-source fetch can't land after a newer switch and clobber the UI.
  int _gen = 0;

  /// Session cache of the tracker library, per tracker display name, so
  /// revisiting Home (or re-merging after an arrangement change) doesn't
  /// re-read the whole list. Cleared when a tracker connects/disconnects.
  (String, List<TrackerListItem>)? _trackerCache;

  /// Last-seen connection flags, so a tracker's ChangeNotifier only counts
  /// when connectivity actually flipped (it also fires for avatar/name
  /// refreshes, which must not reload Home).
  final _trackerConnected = <String, bool>{};

  bool _watchingTrackers = false;
  void _watchTrackersOnce(TrackerHub hub) {
    if (_watchingTrackers) return;
    _watchingTrackers = true;
    for (final t in hub.trackers) {
      _trackerConnected[t.displayName] = t.isConnected;
      t.addListener(() {
        final now = t.isConnected;
        if (_trackerConnected[t.displayName] == now) return;
        _trackerConnected[t.displayName] = now;
        _trackerCache = null;
        load(reset: false);
      });
    }
  }

  /// The Z Mode browse kind for this load, or null when the home is
  /// source-backed. Read per load (not cached) because mode and stream kind
  /// change under the cubit without a new registration.
  ZKind? get _browseKind {
    if (!ZModePrefs.enabled) return null;
    final mode = _sl.isRegistered<ContentModeCubit>()
        ? _sl<ContentModeCubit>().state
        : ContentMode.anime;
    return browseKindFor(mode, ZModePrefs.streamKind);
  }

  /// The storage key of the arrangement this cubit is composing, from the
  /// same inputs [_mergedRows] uses. Read per call, like [_browseKind]: mode
  /// and provider prefs both change under the cubit.
  String get _layoutKey {
    final kind = _browseKind;
    final providerPrefs = _sl.isRegistered<MetadataProviderPrefs>()
        ? _sl<MetadataProviderPrefs>()
        : null;
    return layoutKeyFor(
      sourceId: _repo.sourceId,
      zModeOn: kind != null,
      browseKind: kind,
      malPreferred: providerPrefs?.anime == AnimeProvider.mal,
      simklPreferred: providerPrefs?.video == VideoProvider.simkl,
    );
  }

  /// (Re)load the rows. Emits `loading: true` (keeping any existing sections so
  /// rows don't flash empty), fetches the provider's home, and emits the fresh
  /// result. A total failure yields an empty section list rather than throwing.
  /// [reset] clears the current rows first (used on a source switch) so the UI
  /// shows loading skeletons for the NEW source instead of lingering on the old
  /// source's content while the (possibly slow) fetch runs.
  Future<void> load({bool reset = false}) async {
    final gen = ++_gen;
    // A reset means the whole composition changed — source, provider, or the
    // title language. The cached library holds PARSED items, titles included,
    // so keeping it would show the old spelling until something else happened
    // to invalidate it.
    if (reset) _trackerCache = null;
    final sourceId = _repo.sourceId;
    final kind = _browseKind;
    final cacheKey = kind?.name ?? 'all';
    // Cold start with a remembered home: paint it on the first frame and
    // refresh silently underneath. Same rows, same order — only the wait is
    // gone. A miss simply keeps the normal loading state.
    final remembered = state.sections == null
        ? HomeCache.read(sourceId, cacheKey)
        : null;
    emit(
      reset
          ? const HomeState(loading: true)
          : state.copyWith(
              loading: true,
              sections: remembered ?? state.sections,
              rows: remembered != null
                  ? _mergedRows(remembered, kind, null, null)
                  : state.rows,
            ),
    );

    // The saved source (Mihon/Aniyomi) is still loading: wait for it instead of
    // fetching the wrong thing. Its boot step reloads Home when it is ready.
    if (sl.isRegistered<ActiveSourceCubit>() &&
        sl<ActiveSourceCubit>().restoring) {
      return;
    }

    // Tracker pick + fetch start alongside the provider fetch, so the two
    // never serialize. Best-effort throughout: no tracker, no rows.
    final hub = kind != null ? _hubOrNull : null;
    Tracker? tracker;
    Future<List<TrackerListItem>>? libraryFuture;
    if (hub != null && kind != null) {
      _watchTrackersOnce(hub);
      tracker = pickHomeTracker(
        hub,
        kind,
        preferred: layoutTrackerName(_layoutKey),
      );
      if (tracker != null) {
        final cached = _trackerCache;
        libraryFuture = cached != null && cached.$1 == tracker.displayName
            ? Future.value(cached.$2)
            : tracker
                  .fetchList()
                  .timeout(
                    const Duration(seconds: 12),
                    onTimeout: () => const [],
                  )
                  .catchError((_) => const <TrackerListItem>[]);
      }
    }

    if (isAppleTv && !_repo.hasSource(sourceId)) {
      if (isClosed || gen != _gen) return;
      emit(const HomeState(sections: [], loading: false, rows: []));
      return;
    }

    List<HomeSection> sections;
    String? cloudflareUrl;
    var offline = false;
    int? limitedSeconds;
    try {
      final homeFuture = _repo.home();
      sections = isAppleTv
          ? await homeFuture.timeout(const Duration(seconds: 20))
          : await homeFuture;
    } on TimeoutException catch (_) {
      debugPrint('[home] load timed out · source=$sourceId');
      sections = const <HomeSection>[];
      offline = true; // nothing came back at all — same story as no route
    } on CloudflareRequiredException catch (e) {
      debugPrint('[home] load needs Cloudflare · source=$sourceId');
      sections = const <HomeSection>[];
      cloudflareUrl = e.url;
    } catch (e, st) {
      debugPrint('[home] load failed · source=$sourceId · $e\n$st');
      sections = const <HomeSection>[];
      limitedSeconds = aniListRateLimitOf(e)?.seconds;
      offline = limitedSeconds == null && await isOfflineErrorConfirmed(e);
    }

    // The tracker read finishes on its own; a miss just means no tracker rows
    // this load (the provider rows are independent of it).
    List<TrackerListItem>? library;
    if (libraryFuture != null) {
      library = await libraryFuture;
      if (tracker != null) {
        _trackerCache = (tracker.displayName, library);
      }
    }

    // A novel plugin catches its own fetch errors and returns nothing, so a
    // Cloudflare challenge arrives as an empty list rather than an exception.
    // Pick it up from the latch so the solve prompt still appears. Only when
    // there is genuinely nothing to show, so a source that partly worked is
    // never interrupted.
    if (cloudflareUrl == null && sections.isEmpty) {
      cloudflareUrl = NovelCloudflare.pendingUrl;
    }
    if (sections.isNotEmpty) NovelCloudflare.clear();

    // A newer load started while we were fetching — discard this stale result.
    if (isClosed || gen != _gen) return;
    // Remember the good load so the next cold start paints instantly.
    if (sections.isNotEmpty) {
      unawaited(HomeCache.write(sourceId, cacheKey, sections));
    }
    emit(
      HomeState(
        sections: sections,
        loading: false,
        cloudflareUrl: cloudflareUrl,
        // Only meaningful when nothing came back: a partial load that hit one
        // bad row is not an offline screen.
        offline: offline && sections.isEmpty,
        rateLimitedSeconds: limitedSeconds,
        rows: _mergedRows(sections, kind, library, tracker),
      ),
    );
  }

  /// Re-merge the rows over the sections already held, without refetching.
  ///
  /// This is the whole answer to an arrangement change: the provider data is
  /// unchanged, only its order and visibility moved. Going through [load]
  /// instead would put a provider round trip behind every switch flip and
  /// every drag in the editor.
  void relayout() {
    final sections = state.sections;
    // Nothing fetched yet — the first load merges the new arrangement itself.
    if (sections == null) return;
    final kind = _browseKind;
    Tracker? tracker;
    List<TrackerListItem>? library;
    if (kind != null) {
      final hub = _hubOrNull;
      if (hub != null) {
        tracker = pickHomeTracker(
          hub,
          kind,
          preferred: layoutTrackerName(_layoutKey),
        );
        final cached = _trackerCache;
        // Only the cached library, never a fetch. A miss means the tracker
        // rows sit this one out, the same as a load whose read timed out.
        if (tracker != null &&
            cached != null &&
            cached.$1 == tracker.displayName) {
          library = cached.$2;
        }
      }
    }
    emit(state.copyWith(rows: _mergedRows(sections, kind, library, tracker)));
  }

  /// The sanitized, merged arrangement of one load. Pure given its inputs;
  /// kept here (not in the composer) because the layout key and platform
  /// come from app state.
  List<HomeRow> _mergedRows(
    List<HomeSection> sections,
    ZKind? kind,
    List<TrackerListItem>? library,
    Tracker? tracker,
  ) {
    final isTv = _sl.isRegistered<AppMode>() ? _sl<AppMode>().isTv : false;
    final rowSections = providerRowSections(sections, isTv: isTv);
    final withTrackerRows = kind != null;
    final layoutKey = _layoutKey;
    final withRail = streamingRailForLayout(layoutKey);
    final available = availableRowIds(
      rowSections,
      withTrackerRows: withTrackerRows,
      kind: kind,
      withStreamingRail: withRail,
    );
    final saved = HomeRowsPrefs.savedFor(layoutKey);
    final layout = sanitizeLayout(
      saved ??
          defaultLayout(
            [for (final s in rowSections) 'section:${s.title}'],
            withTrackerRows: withTrackerRows,
            kind: kind,
            withStreamingRail: withRail,
          ),
      available,
    );
    return mergeHomeRows(
      layout: layout,
      rowSections: rowSections,
      trackerRows: library != null && tracker != null
          ? buildTrackerHomeRows(
              trackerName: tracker.displayName,
              library: library,
              kind: kind!,
            )
          : const [],
    );
  }

  // ── Anime ↔ Movie/TV without a refetch ─────────────────────────────────
  //
  // From Nathen Brewer's TV work. The rail toggle rebuilt Home from scratch,
  // so flipping kind meant waiting on AniList/TMDB again; TV mounts the
  // inactive catalogue offstage and swaps, which needs the rows for the kind
  // you are NOT looking at to already be in hand.
  //
  // Added to main's cubit rather than taking his wholesale: his version had
  // dropped `rows`, `rateLimitedSeconds`, `relayout` and `trackerHub`, which
  // are the home-row arrangement and rate-limit features the phone reads.
  final Map<StreamKind, List<HomeSection>> _streamKindCache = {};

  /// Bumped whenever the cache gains rows, so TV can mount the inactive
  /// catalogue offstage before the user toggles.
  final ValueNotifier<int> streamCatalogRevision = ValueNotifier(0);

  /// Drop cached rows when the metadata provider changes — the rows differ
  /// between AniList and MAL.
  void clearStreamKindCache() {
    _streamKindCache.clear();
    if (sl.isRegistered<MetadataRepository>()) {
      sl<MetadataRepository>().clearHomeCache();
    }
  }

  /// Refreshes metadata Home after its adult-visibility policy changes.
  /// Keeps the already-fetched tracker library, but removes rows from the
  /// screen and disk before fetching under the new policy. If Z Mode is off,
  /// invalidate its caches without reloading the active source-backed Home.
  Future<void> reloadAfterAdultMetadataChange() async {
    final zModeEnabled = ZModePrefs.enabled;
    if (zModeEnabled) {
      ++_gen; // Ignore any older Home request that could still contain adult rows.
      emit(const HomeState(loading: true));
    }
    clearStreamKindCache();
    await HomeCache.clearSource(ZmodeIds.sourceId);
    if (zModeEnabled) await load();
  }

  /// A profile switch changes which local history and saved-list rows Home
  /// composes. Drop catalogue snapshots too: Kids mode can have a different
  /// adult-title policy from the profile that filled them.
  Future<void> reloadAfterProfileChange() async {
    clearStreamKindCache();
    await HomeCache.clearSource(ZmodeIds.sourceId);
    emit(const HomeState(loading: true));
    await load();
  }

  /// Copies prefetched metadata rows into the per-kind cache.
  void rememberStreamKindRows(StreamKind kind, List<HomeSection> sections) {
    if (sections.isEmpty) return;
    _streamKindCache[kind] = sections;
    streamCatalogRevision.value++;
    applyMetadataCacheIfEmpty();
  }

  /// Pull any rows [MetadataRepository] already cached (prefetch / warm).
  void primeStreamKindCacheFromMetadata() {
    if (!sl.isRegistered<MetadataRepository>()) return;
    final meta = sl<MetadataRepository>();
    var changed = false;
    for (final kind in StreamKind.values) {
      final rows = meta.peekHomeCache(browseKindFor(ContentMode.anime, kind));
      if (rows != null && rows.isNotEmpty) {
        _streamKindCache[kind] = rows;
        changed = true;
      }
    }
    if (changed) {
      streamCatalogRevision.value++;
      applyMetadataCacheIfEmpty();
    }
  }

  /// When metadata home prefetch succeeds after an empty/failed first fetch,
  /// paint the cached rows so Home doesn't stay on "Couldn't load AniList".
  void applyMetadataCacheIfEmpty() {
    if (!ZModePrefs.enabled || isClosed) return;
    if (state.loading) return;
    if (state.sections != null && state.sections!.isNotEmpty) return;
    if (!sl.isRegistered<ContentModeCubit>() ||
        sl<ContentModeCubit>().state != ContentMode.anime) {
      return;
    }
    final rows = _cachedRowsForStreamKind(ZModePrefs.streamKind);
    if (rows == null || rows.isEmpty) return;
    // copyWith, not a fresh HomeState: this class carries `rows` and
    // `rateLimitedSeconds` that the phone screen reads, and listing fields by
    // hand here would drop them.
    emit(state.copyWith(sections: rows, loading: false));
    // …and re-merge the ARRANGEMENT over the sections we just swapped in.
    // Without this, `sections` changed while `state.rows` kept pointing at the
    // old set — so Home fell back to raw sections and the arrangement's own
    // rows (Continue on AniList, new episodes) simply stopped appearing.
    relayout();
  }

  /// True when the cubit has no paintable rows — including the metadata
  /// stream cache, which can fill while [HomeState.sections] is still empty.
  bool get showsEmptyHome {
    if (state.loading) return false;
    if (state.sections != null && state.sections!.isNotEmpty) return false;
    if (ZModePrefs.enabled &&
        sl.isRegistered<ContentModeCubit>() &&
        sl<ContentModeCubit>().state == ContentMode.anime) {
      final cached = sectionsFor(ZModePrefs.streamKind);
      if (cached != null && cached.isNotEmpty) return false;
    }
    return state.sections != null && state.sections!.isEmpty;
  }

  /// Anime ↔ Movie/TV flip. Shows cached rows immediately when revisiting a
  /// kind, and only falls back to a real load when there is nothing cached.
  ///
  /// Adapted from his version to main's cubit: his called a private
  /// `_fetchHome` this one doesn't have, so the miss path goes through
  /// [load] — the same fetch, just the entry point this class actually has.
  Future<void> loadForStreamKindChange() async {
    if (!sl.isRegistered<ContentModeCubit>() ||
        sl<ContentModeCubit>().state != ContentMode.anime) {
      return load(reset: true);
    }
    final kind = ZModePrefs.streamKind;
    final cached = _cachedRowsForStreamKind(kind);
    if (cached != null) {
      // Phone Home reads state.sections. TV keeps both catalogues mounted and
      // swaps on ZModePrefs.revision — emitting there would rebuild the
      // 10-foot hero and every poster, and freeze for seconds.
      final tv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
      if (!tv) {
        emit(state.copyWith(sections: cached, loading: false));
        // Same reason as applyMetadataCacheIfEmpty: swapping sections without
        // re-merging leaves state.rows describing the previous set, and the
        // arrangement's own rows vanish.
        relayout();
      }
      return;
    }
    return load(reset: true);
  }

  /// Cached rows for [kind], if a previous load/prefetch already has them.
  List<HomeSection>? sectionsFor(StreamKind kind) =>
      _cachedRowsForStreamKind(kind);

  List<HomeSection>? _cachedRowsForStreamKind(StreamKind kind) {
    final hit = _streamKindCache[kind];
    if (hit != null) return hit;
    if (!sl.isRegistered<MetadataRepository>()) return null;
    final rows = sl<MetadataRepository>().peekHomeCache(
      browseKindFor(ContentMode.anime, kind),
    );
    if (rows != null && rows.isNotEmpty) _streamKindCache[kind] = rows;
    return rows;
  }
}
