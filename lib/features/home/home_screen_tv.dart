import '../../core/metadata/streaming_service.dart';
import '../../core/zmode/metadata_provider_prefs.dart';
import '../../core/zmode/tmdb_catalogue.dart';
import '../settings/streaming_services_screen_tv.dart';
import 'cubit/home_rows_composer.dart';
import 'dart:async';
import '../../core/stremio/stremio_poster_shape.dart';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../core/app_mode.dart';
import '../../core/cache/app_image_cache.dart';
import '../../core/di/injector.dart';
import '../../core/platform/apple_tv.dart';
import '../../core/ui/global_messenger.dart';
import '../../core/ui/native_cover_provider.dart';
import '../../core/ui/banner_image_preloader.dart';
import '../../core/metadata/title_logo_service.dart';
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mangayomi/mangayomi_cloudflare.dart';
import '../../core/models/episode.dart';
import '../../core/models/home_section.dart';
import '../../core/models/media_detail.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/playback/tv_playback_helpers.dart';
import '../../core/playback/my_list.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/title_prefs.dart';
import '../../core/playback/watch_history.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/repository/source_repository.dart';
import '../../core/state/active_source_cubit.dart';
import '../../core/zmode/metadata_repository.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../core/zmode/zmode_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import '../../l10n/ui_strings.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/ui/featured_hero.dart';
import '../../core/ui/list_status_sheet.dart';
import '../../core/ui/media_info_sheet.dart';
import '../../core/ui/poster_card.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/mode/content_mode.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../../core/ui/source_switcher.dart';
import '../detail/detail_screen.dart';
import '../player/tv_playback_launch.dart';
import '../search/browse_sources_screen.dart';
import '../sources/providers_hub_screen.dart';
import '../sources/source_picker_row_actions.dart';
import 'home_screen.dart' show HomeLoadedEmptyView;
import 'see_all_screen.dart';
import 'cubit/home_cubit.dart';
import 'see_all_screen_tv.dart';
import 'streaming_services_row.dart';
import 'home_catalogue_prefs.dart';
import 'source_catalogue_home_content.dart';

part 'home_screen_tv_rail.dart';
part 'home_screen_tv_continue.dart';
part 'home_screen_tv_hero.dart';

/// TV Home: a full-screen vertically-scrolling layout with the phone's real
/// [FeaturedHero] banner followed by horizontal poster rails (one per section).
/// The hero's action buttons are wrapped in [TvFocusable] for D-pad + OK
/// navigation; the phone render of [FeaturedHero] is byte-identical (the
/// [FeaturedHero.wrapButton] param defaults to null on phone).
class HomeScreenTv extends StatefulWidget {
  const HomeScreenTv({super.key});

  @override
  State<HomeScreenTv> createState() => _HomeScreenTvState();
}

class _HomeScreenTvState extends State<HomeScreenTv> {
  /// Per-item hero metadata cache (genres + episode count). Mirrors the phone's
  /// _metaCache; futures are stored so carousel rotation never re-fetches.
  final Map<String, Future<HeroMeta?>> _metaCache = {};
  bool _resuming = false;
  late final ValueNotifier<bool> _sourceCatalogueSelection;
  bool _sourceCatalogueSelected = false;
  String? _sourceCatalogueSourceId;
  List<HomeSection> _sourceCatalogueSections = const [];
  final _sourceCatalogueController = SourceCatalogueHomeController();

  /// Stable identities so Anime ↔ Movie/TV swaps reuse the already-built
  /// 10-foot trees (hero + rails) instead of reconstructing them.
  final GlobalKey _animeCatalogKey = GlobalKey();
  final GlobalKey _movieCatalogKey = GlobalKey();

  /// tvOS: defer the Hive listenable until after the shell's first frame lands.
  bool _historyLive = !isAppleTv;

  @override
  void initState() {
    super.initState();
    _sourceCatalogueSelected = HomeCataloguePrefs.catalogueShown;
    _sourceCatalogueSourceId = HomeCataloguePrefs.sourceIdFor(
      sl<ContentModeCubit>().state,
    );
    _sourceCatalogueSelection = HomeCataloguePrefs.sourceSelection
      ..addListener(_onSourceCatalogueSelectionChanged);
    HomeCataloguePrefs.revision.addListener(_onCatalogueRevision);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (isAppleTv) setState(() => _historyLive = true);
      final cubit = context.read<HomeCubit>();
      if (cubit.state.sections == null && !cubit.state.loading) {
        cubit.load();
      }
      if (ZModePrefs.enabled && sl.isRegistered<MetadataRepository>()) {
        cubit.primeStreamKindCacheFromMetadata();
        cubit.applyMetadataCacheIfEmpty();
      }
    });
  }

  @override
  void dispose() {
    _sourceCatalogueSelection.removeListener(
      _onSourceCatalogueSelectionChanged,
    );
    HomeCataloguePrefs.revision.removeListener(_onCatalogueRevision);
    super.dispose();
  }

  void _onSourceCatalogueSelectionChanged() {
    _refreshCatalogueSelection();
  }

  void _onCatalogueRevision() {
    _refreshCatalogueSelection();
  }

  void _refreshCatalogueSelection() {
    if (!mounted) return;
    final selected = HomeCataloguePrefs.catalogueShown;
    final sourceId = HomeCataloguePrefs.sourceIdFor(
      sl<ContentModeCubit>().state,
    );
    if (selected == _sourceCatalogueSelected &&
        sourceId == _sourceCatalogueSourceId) {
      return;
    }
    setState(() {
      _sourceCatalogueSelected = selected;
      _sourceCatalogueSections = const [];
      _sourceCatalogueSourceId = sourceId;
      if (selected && sourceId == null) {
        final activeId = context.read<ActiveSourceCubit>().state;
        if (sl.isRegistered<SourceRepository>() &&
            sl<SourceRepository>().loadedSources.any(
              (source) => source.id == activeId,
            )) {
          _sourceCatalogueSourceId = activeId;
        }
      }
    });
  }

  Future<void> _selectCatalogueTab({
    StreamKind? kind,
    HomeCatalogueKind catalogue = HomeCatalogueKind.metadata,
  }) async {
    if (kind != null) await ZModePrefs.setStreamKind(kind);
    await HomeCataloguePrefs.setCatalogue(
      sl<ContentModeCubit>().state,
      catalogue,
    );
  }

  void _selectHomeCatalogueSource(String sourceId) {
    if (sourceId == _sourceCatalogueSourceId) return;
    setState(() {
      _sourceCatalogueSourceId = sourceId;
      _sourceCatalogueSections = const [];
    });
    unawaited(
      HomeCataloguePrefs.setSourceIdFor(sl<ContentModeCubit>().state, sourceId),
    );
  }

  void _setSourceCatalogueSections(List<HomeSection> sections) {
    if (!mounted || !_sourceCatalogueSelected) return;
    setState(() => _sourceCatalogueSections = sections);
  }

  List<MediaItem> get _sourceCatalogueHeroItems {
    final sections = _sourceCatalogueSections;
    if (sections.isEmpty) return const [];
    if (_sourceCatalogueSourceId == 'stremio') {
      return stremioHeroItems(sections);
    }
    for (final section in sections) {
      if (section.title.startsWith('Trending')) return section.items;
    }
    return sections.first.items;
  }

  Widget _homeCatalogueToolbar() {
    final sourceId = _sourceCatalogueSourceId;
    final sourceIsAvailable =
        sourceId != null &&
        sl.isRegistered<SourceRepository>() &&
        sl<SourceRepository>().loadedSources.any(
          (source) => source.id == sourceId,
        );
    final showSource =
        _sourceCatalogueSelected &&
        sourceIsAvailable &&
        !HomeCataloguePrefs.stremioSelected;
    Widget tab(String label, String key, bool selected, VoidCallback onTap) =>
        TvFocusable(
          key: ValueKey(key),
          onTap: onTap,
          waitForKeyUp: true,
          variant: TvFocusVariant.float,
          scale: 1.04,
          borderRadius: 24,
          semanticLabel: label,
          builder: (focused) => Container(
            key: selected ? const ValueKey('tv-home-selected-chip') : null,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(
              color: selected || focused ? Colors.white : Colors.transparent,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: selected || focused
                    ? Colors.black
                    : AppColors.textSecondary,
                fontSize: 17,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        );
    return ValueListenableBuilder<int>(
      valueListenable: ZModePrefs.revision,
      builder: (context, _, _) => Padding(
        padding: const EdgeInsets.only(left: 12, right: 36),
        child: SizedBox(
          key: const ValueKey('tv-home-header'),
          height: 56,
          child: Row(
            children: [
              Image.asset('assets/icon/logo_mark.png', width: 42, height: 42),
              const SizedBox(width: 12),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.all(4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        tab(
                          'Anime',
                          'tv-home-tab-anime',
                          !_sourceCatalogueSelected &&
                              ZModePrefs.streamKind == StreamKind.anime,
                          () => unawaited(
                            _selectCatalogueTab(kind: StreamKind.anime),
                          ),
                        ),
                        tab(
                          'Movies & TV',
                          'tv-home-tab-movie',
                          !_sourceCatalogueSelected &&
                              ZModePrefs.streamKind == StreamKind.movie,
                          () => unawaited(
                            _selectCatalogueTab(kind: StreamKind.movie),
                          ),
                        ),
                        tab(
                          'Source Catalogue',
                          'tv-home-tab-source',
                          _sourceCatalogueSelected &&
                              !HomeCataloguePrefs.stremioSelected,
                          () => unawaited(
                            _selectCatalogueTab(
                              catalogue: HomeCatalogueKind.source,
                            ),
                          ),
                        ),
                        tab(
                          'Stremio',
                          'tv-home-tab-stremio',
                          HomeCataloguePrefs.stremioSelected,
                          () => unawaited(
                            _selectCatalogueTab(
                              catalogue: HomeCatalogueKind.stremio,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              if (showSource)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Source · ',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                    SourceSwitcher(
                      currentId: sourceId,
                      onChanged: _selectHomeCatalogueSource,
                      trailingBuilder: (id) => SourcePickerRowActions(
                        sourceId: id,
                        onCloudflareSolved: (solvedId) async {
                          if (!mounted ||
                              solvedId != _sourceCatalogueSourceId) {
                            return;
                          }
                          await _sourceCatalogueController.refresh();
                        },
                      ),
                    ),
                  ],
                )
              else
                const SizedBox(width: 42),
            ],
          ),
        ),
      ),
    );
  }

  Widget _homeHeaderSliver() => SliverToBoxAdapter(
    child: SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 8),
        child: _homeCatalogueToolbar(),
      ),
    ),
  );

  // ── Navigation helpers ────────────────────────────────────────────────────

  /// Open the Detail screen — mirrors phone's _HomeViewState._openDetail.
  void _openDetail(MediaItem item) {
    Navigator.push(context, DetailScreen.route(item));
  }

  void _openSourceCatalogueDetail(MediaItem item) {
    unawaited(() async {
      final target = await sourceCatalogueTargetFor(item);
      if (mounted) _openDetail(target);
    }());
  }

  /// Begin playback from scratch — mirrors phone's _HomeViewState._playFeatured.
  /// TV uses the native ExoPlayer player, which takes an episode LIST (not a
  /// resolver), so resolve the episodes first, then open it.
  Future<void> _play(MediaItem item) async {
    debugPrint(
      '[tv-home] _play · sourceId=${item.sourceId} '
      'url=${item.url} title=${item.title}',
    );
    final category =
        sl<TitlePrefsStore>().category(item.sourceId, item.url) ??
        sl<PlaybackPrefs>().defaultCategory;
    List<Episode> episodes;
    try {
      episodes = await sl<CatalogueRepository>().episodes(
        item.url,
        category: category,
        sourceId: item.sourceId,
      );
    } catch (_) {
      episodes = const [];
    }
    if (!mounted || episodes.isEmpty) return;
    resolveSources(String u) => sl<CatalogueRepository>().sources(
      u,
      sourceId: item.sourceId,
      fast: true,
    );
    await launchTvPlayback(
      context: context,
      sourceId: item.sourceId,
      episodes: episodes,
      startIndex: 0,
      resume: sl<ResumeStore>(),
      resolveSources: resolveSources,
      pollSources: (url) async =>
          (await sl<CatalogueRepository>().polledSources(
            url,
            sourceId: item.sourceId,
          )).sources,
      showUrl: item.url,
      showTitle: item.title,
      cover: item.cover,
      coverHeaders: item.coverHeaders,
      category: category,
      availableCategories: [
        if ((item.subCount ?? 0) > 0) 'sub',
        if ((item.dubCount ?? 0) > 0) 'dub',
      ],
      malId: item.malId,
      scrobbleTitle: item.type == ProviderType.anime ? item.title : null,
      tmdbId: item.tmdbId,
      tmdbIsTv: item.tmdbIsTv,
      imdbId: item.imdbId,
      listItem: item,
    );
    if (mounted) setState(() {});
  }

  /// Resume a Continue Watching entry — resolve its episodes, then open the
  /// ExoPlayer player at the saved episode (it seeks to the stored position on
  /// load via ResumeStore).
  Future<void> _resume(HistoryEntry e) async {
    if (_resuming) return;
    _resuming = true;
    try {
      await _resumeOnce(e);
    } finally {
      _resuming = false;
    }
  }

  Future<void> _resumeOnce(HistoryEntry e) async {
    debugPrint(
      '[tv-home] _resume · sourceId=${e.sourceId} '
      'showUrl=${e.showUrl} episodeId=${e.episodeId}',
    );
    // On TV the QuickJS runtime is empty at boot (loadAll is skipped), so use
    // the source-aware loader: it loads JS providers and leaves native sources
    // to their own managers.
    // Metadata pseudo-sources (zm) don't live in the runtime — they resolve
    // through CatalogueRouter → PlaybackResolver, so skip the check for them.
    if (e.sourceId != ZmodeIds.sourceId &&
        !await sl<SourceRepository>().ensureSourceLoaded(e.sourceId)) {
      debugPrint('[tv-home] _resume · source load FAILED for ${e.sourceId}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not load ${e.sourceId} — skipping resume'),
          ),
        );
      }
      return;
    }
    List<Episode> episodes;
    try {
      debugPrint('[tv-home] _resume · fetching episodes ...');
      episodes = await sl<CatalogueRepository>().episodes(
        e.showUrl,
        category: e.category,
        sourceId: e.sourceId,
      );
      debugPrint(
        '[tv-home] _resume · episodes fetched · count=${episodes.length}',
      );
    } catch (err, st) {
      debugPrint('[tv-home] _resume · episodes FETCH FAILED · $err\n$st');
      episodes = const [];
    }
    if (!mounted || episodes.isEmpty) {
      debugPrint(
        '[tv-home] _resume · aborting · mounted=$mounted '
        'episodesEmpty=${episodes.isEmpty}',
      );
      return;
    }
    var idx = episodes.indexWhere((ep) => ep.id == e.episodeId);
    debugPrint(
      '[tv-home] _resume · episodeId=${e.episodeId} '
      'matchedIdx=$idx episodeCount=${episodes.length}',
    );
    if (idx < 0) idx = 0;
    resolveSources(String u) =>
        sl<CatalogueRepository>().sources(u, sourceId: e.sourceId, fast: true);
    debugPrint(
      '[tv-home] _resume · launching playback · idx=$idx '
      'showTitle=${e.showTitle}',
    );
    await launchTvPlayback(
      context: context,
      sourceId: e.sourceId,
      episodes: episodes,
      startIndex: idx,
      resume: sl<ResumeStore>(),
      resolveSources: resolveSources,
      pollSources: (url) async =>
          (await sl<CatalogueRepository>().polledSources(
            url,
            sourceId: e.sourceId,
          )).sources,
      showUrl: e.showUrl,
      showTitle: e.showTitle,
      cover: e.cover,
      coverHeaders: e.coverHeaders,
      category: e.category,
      malId: e.malId,
      scrobbleTitle: e.malId != null ? e.showTitle : null,
      skipOverlay: true, // source already worked — skip the "Finding…" cover
      listItem: mediaItemForPlayback(
        sourceId: e.sourceId,
        showUrl: e.showUrl,
        showTitle: e.showTitle,
        cover: e.cover,
        coverHeaders: e.coverHeaders,
        malId: e.malId,
      ),
    );
    debugPrint('[tv-home] _resume · launch complete');
    if (mounted) setState(() {});
  }

  // ── Hero helpers ──────────────────────────────────────────────────────────

  /// True if [m] is in the user's My List. Returns false when the store is
  /// unavailable (e.g. test environments where sl is not configured).
  bool _inList(MediaItem m) {
    try {
      return sl<MyListStore>().contains(m);
    } catch (_) {
      return false;
    }
  }

  /// Genres + episode count for the hero banner, lazily fetched and cached.
  /// Metadata (`zm://`) rows already carry genres + counts on the [MediaItem]
  /// — skip [CatalogueRepository.detail] there or every stream-kind swap would
  /// re-match the title on AniKoto and pull the full episode list.
  Future<HeroMeta?> _heroMeta(MediaItem m) =>
      _metaCache.putIfAbsent('${m.sourceId}:${m.id}', () async {
        if (ZmodeIds.isZ(m.url)) {
          return HeroMeta(genres: m.genres, episodeCount: m.subCount ?? 0);
        }
        try {
          final d = await sl<CatalogueRepository>().detail(
            m.url,
            sourceId: m.sourceId,
          );
          return HeroMeta(
            genres: d.genres,
            episodeCount: d.episodes.length,
            year: d.year,
          );
        } catch (_) {
          return null;
        }
      });

  void _openBrowseSources() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const BrowseSourcesScreen()),
    );
  }

  /// Open the full-grid "See All" view of a browse row.
  /// to the TV variant when [AppMode.isTv]; a paginable row (Aniyomi
  /// popular/latest, CloudStream mainPage) carries a `more` descriptor that
  /// drives infinite scroll, everything else stays a fixed list.
  void _openSeeAll(HomeSection section, {bool sourceCatalogue = false}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SeeAllScreen(
          title: section.title,
          items: section.items,
          onTap: sourceCatalogue ? _openSourceCatalogueDetail : _openDetail,
          onLongPress: _showInfo,
          // Pagination isn't part of CatalogueRepository — go to whichever
          // repository owns the row: metadata providers stamp the Z Mode
          // source id, everything else is a real source.
          onLoadMore: section.more == null
              ? null
              : (page) => section.more!.sourceId == ZmodeIds.sourceId
                    ? sl<MetadataRepository>().browseMore(section.more!, page)
                    : sl<SourceRepository>().browseMore(section.more!, page),
        ),
      ),
    ).then((_) {
      if (mounted) setState(() {});
    });
  }

  String _typeLabel(AppLocalizations l10n, ProviderType t) =>
      t == ProviderType.movie ? l10n.movieLabel : l10n.anime;

  Future<MediaDetail?> _detailOf(String url, String sourceId) async {
    try {
      return await sl<CatalogueRepository>().detail(url, sourceId: sourceId);
    } catch (_) {
      return null;
    }
  }

  /// Netflix-style long-press info card for a browse-row item — same sheet the
  /// phone home opens on long-press. Held OK on [TvFocusable] is the TV path.
  void _showInfo(MediaItem item) {
    showMediaInfoSheet(
      context,
      title: item.title,
      englishTitle: item.englishTitle,
      cover: item.cover,
      headers: item.coverHeaders,
      typeLabel: _typeLabel(context.l10n, item.type),
      subCount: item.subCount,
      dubCount: item.dubCount,
      detail: _detailOf(item.url, item.sourceId),
      inMyList: _inList(item),
      onPlay: () => _play(item),
      onOpenDetail: () => _openDetail(item),
      onToggleMyList: () async {
        await showListStatusSheet(
          context,
          item: item,
          onChanged: () {
            if (mounted) setState(() {});
          },
        );
        return _inList(item);
      },
    );
  }

  /// Long-press info card for a Continue Watching item — Resume + Remove + My
  /// List, matching the phone home continue long-press.
  void _showContinueInfo(HistoryEntry e) {
    final stub = MediaItem(
      id: e.showId,
      title: e.showTitle,
      cover: e.cover,
      coverHeaders: e.coverHeaders,
      url: e.showUrl,
      type: ProviderType.anime,
      sourceId: e.sourceId,
    );
    final pct = (e.progress * 100).round();
    showMediaInfoSheet(
      context,
      title: e.showTitle,
      cover: e.cover,
      headers: e.coverHeaders,
      detail: _detailOf(e.showUrl, e.sourceId),
      inMyList: _inList(stub),
      playLabel: context.l10n.resume,
      progress: e.progress,
      progressLabel: e.episodeNumber != null
          ? context.l10n.episodeWatchedPct(e.episodeNumber!.toInt(), pct)
          : context.l10n.percentWatched(pct),
      onPlay: () => _resume(e),
      onOpenDetail: () => _openDetail(stub),
      onToggleMyList: () async {
        await showListStatusSheet(
          context,
          item: stub,
          onChanged: () {
            if (mounted) setState(() {});
          },
        );
        return _inList(stub);
      },
      onRemoveFromContinue: () async {
        try {
          await sl<WatchHistory>().remove(e.sourceId, e.showId);
        } catch (_) {
          showGlobalSnack("Couldn't remove from Continue Watching");
          return;
        }
        if (mounted) setState(() {});
      },
    );
  }

  /// Button decorator injected into [FeaturedHero.wrapButton]: wraps each hero
  /// action button with [TvFocusable] so it is D-pad focusable and OK-selectable.
  /// [autofocus] is true only for the primary Play button.
  Widget _tvWrapButton(
    Widget child,
    VoidCallback onTap, {
    bool autofocus = false,
    String? semanticLabel,
  }) {
    return TvFocusable(
      autofocus: autofocus,
      focusScrollAlignment: autofocus ? 1.0 : 0.5,
      variant: TvFocusVariant.float,
      scale: 1.06,
      onTap: onTap,
      semanticLabel: semanticLabel,
      // The button's own label Text is baked into child — exclude it so
      // TalkBack only hears it once (from semanticLabel above).
      child: semanticLabel == null ? child : ExcludeSemantics(child: child),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final state = context.watch<HomeCubit>().state;
    final sections = state.sections ?? const <HomeSection>[];

    // Nothing installed for this mode. The phone shows _NoSourcesGuide here;
    // TV used to fall through and render an empty scroll view — a blank pane
    // with no hint, which is what every new user sees now that the app ships
    // no sources of its own. Give it the same guide plus a focusable CTA, so
    // the D-pad has somewhere to land instead of nowhere.
    // Fail open when the cubit isn't wired up (widget tests pump this screen
    // with only Home/Auth registered) — same reasoning as `hasSourcesFor`,
    // which returns true on error so a half-initialised app never shows a
    // false "no sources" screen. Production always has it.
    final mode = sl.isRegistered<ContentModeCubit>()
        ? sl<ContentModeCubit>().state
        : null;
    debugPrint(
      '[tv-home] build · mode=$mode zMode=${ZModePrefs.enabled} '
      'sections=${sections.length} '
      'loading=${state.loading}',
    );
    // Metadata-first Home browse doesn't require installed extensions. Match
    // mobile: only show the no-sources guide in source-only mode (tests).
    if (mode != null && !ZModePrefs.enabled && !hasSourcesFor(mode)) {
      debugPrint(
        '[tv-home] build → _TvNoSourcesGuide '
        '(zMode=false, hasSourcesFor($mode)=false)',
      );
      return Scaffold(
        backgroundColor: AppColors.bg,
        body: _TvNoSourcesGuide(mode: mode),
      );
    }

    final repo = sl<CatalogueRepository>();
    final cubit = context.read<HomeCubit>();
    final loadedEmpty = cubit.showsEmptyHome;
    final activeId = context.watch<ActiveSourceCubit>().state;
    final noSourceForMode = ZModePrefs.enabled
        ? false
        : switch (mode) {
            ContentMode.manga => !sourceIdMatchesContentMode(
              activeId,
              ContentMode.manga,
            ),
            ContentMode.novel => !sourceIdMatchesContentMode(
              activeId,
              ContentMode.novel,
            ),
            ContentMode.anime => false,
            null => false,
          };

    debugPrint(
      '[tv-home] build · activeSource=$activeId '
      'loadedEmpty=$loadedEmpty noSourceForMode=$noSourceForMode',
    );

    if (!_sourceCatalogueSelected && (noSourceForMode || loadedEmpty)) {
      debugPrint(
        '[tv-home] build → HomeLoadedEmptyView '
        '(noSourceForMode=$noSourceForMode loadedEmpty=$loadedEmpty '
        'offline=${state.offline})',
      );
      return Scaffold(
        backgroundColor: AppColors.bg,
        body: HomeLoadedEmptyView(
          offline: state.offline,
          mode: mode ?? ContentMode.anime,
          sourceName: repo.displayName(repo.sourceId),
          onRetry: () => context.read<HomeCubit>().load(reset: true),
          onInstallSources: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const ProvidersHubScreen()),
          ),
          cloudflareUrl: state.cloudflareUrl,
          onSolveCloudflare: state.cloudflareUrl == null
              ? null
              : () async {
                  // Native-extension Cloudflare solve — same path as phone Home.
                  if (repo.sourceId.startsWith('mg:')) {
                    await MangayomiCloudflare.solve(state.cloudflareUrl!);
                  } else {
                    await MihonExtensionService.solveCloudflare(
                      state.cloudflareUrl!,
                    );
                  }
                  if (context.mounted) {
                    context.read<HomeCubit>().load(reset: true);
                  }
                },
        ),
      );
    }

    Widget historyBody(List<HistoryEntry> history) {
      if (_sourceCatalogueSelected) {
        return _sourceCatalogueScroll(history, mode ?? ContentMode.anime);
      }
      // Rebuild when rows arrive — NOT when Anime ↔ Movie/TV flips. The dual
      // host listens to [ZModePrefs.revision] itself and only toggles Offstage.
      return ValueListenableBuilder<int>(
        valueListenable: context.read<HomeCubit>().streamCatalogRevision,
        builder: (context, _, _) {
          final cubit = context.read<HomeCubit>();
          final animeRows = cubit.sectionsFor(StreamKind.anime);
          final movieRows = cubit.sectionsFor(StreamKind.movie);
          final haveBoth = animeRows != null && movieRows != null;
          if (haveBoth) {
            return _TvDualCatalogHost(
              animeKey: _animeCatalogKey,
              movieKey: _movieCatalogKey,
              animeSections: animeRows,
              movieSections: movieRows,
              history: history,
              loading: state.loading,
              buildCatalog: _catalogScroll,
            );
          }
          return ValueListenableBuilder<int>(
            valueListenable: ZModePrefs.revision,
            builder: (context, _, _) {
              final kind = ZModePrefs.streamKind;
              final rows = cubit.sectionsFor(kind) ?? sections;
              // Filter Continue Watching to match the active stream kind.
              // isRegistered, not a bare sl<>: this builds in shells and tests
              // where the registry isn't up, and an unguarded lookup throws
              // inside the builder — the whole rail then renders as nothing.
              final registry = sl.isRegistered<ProviderRegistry>()
                  ? sl<ProviderRegistry>()
                  : null;
              final filteredHistory = registry == null
                  ? history
                  : history.where((e) {
                      final type = registry.typeOf(e.sourceId);
                      return kind == StreamKind.anime
                          ? type != 'movie'
                          : type == 'movie';
                    }).toList();
              return _catalogScroll(
                rows,
                filteredHistory,
                loading: state.loading,
                autofocus: true,
                active: true,
                kind: kind,
              );
            },
          );
        },
      );
    }

    final body = (_historyLive && Hive.isBoxOpen(WatchHistory.boxName))
        ? ValueListenableBuilder(
            valueListenable: Hive.box<Map>(WatchHistory.boxName).listenable(),
            builder: (context, _, _) =>
                historyBody(sl<WatchHistory>().recent()),
          )
        : historyBody(const <HistoryEntry>[]);
    return Scaffold(backgroundColor: AppColors.bg, body: body);
  }

  /// Whether the streaming rail belongs on this TV home.
  ///
  /// TMDB only — the rail's cards page through the ACTIVE video catalogue, and
  /// Simkl cannot answer a `wp:` row, so on a Simkl layout every logo would
  /// open an empty grid. Same rule the phone uses, read from the same prefs.
  bool get _streamingRailApplies {
    final prefs = sl.isRegistered<MetadataProviderPrefs>()
        ? sl<MetadataProviderPrefs>()
        : null;
    return streamingRailForLayout(
      layoutKeyFor(
        sourceId: '',
        zModeOn: true,
        browseKind: ZKind.movie,
        simklPreferred: prefs?.video == VideoProvider.simkl,
      ),
    );
  }

  /// Open one service's catalogue, straight to the paginated grid — the rail
  /// already IS the service picker.
  Future<void> _openStreamingService(StreamingService s) async {
    final repo = sl<MetadataRepository>();
    final more = BrowseMore(
      sourceId: ZmodeIds.sourceId,
      kind: 'zm_video',
      categoryId: TmdbCatalogue.wpRowId(s.id),
    );
    List<MediaItem> first;
    try {
      first = await repo.browseMore(more, 1);
    } catch (_) {
      first = const [];
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SeeAllScreenTv(
          title: s.name,
          items: first,
          onTap: (m) => Navigator.push(context, DetailScreen.route(m)),
          onLoadMore: (page) => repo.browseMore(more, page),
          filterKind: ZKind.movie,
          onSearch: (query, filters, page) => repo.streamingServicePage(
            s.id,
            query: query,
            filters: filters,
            page: page,
          ),
        ),
      ),
    );
  }

  void _openStreamingServices() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const StreamingServicesScreenTv()),
  );

  Widget _catalogScroll(
    List<HomeSection> sections,
    List<HistoryEntry> history, {
    required bool loading,
    required bool autofocus,
    required bool active,
    required StreamKind kind,
  }) {
    final heroItems = sections.isNotEmpty
        ? sections.first.items
        : const <MediaItem>[];
    final heroItem = heroItems.isNotEmpty ? heroItems.first : null;
    return CustomScrollView(
      slivers: [
        _homeHeaderSliver(),
        if (heroItem != null)
          SliverToBoxAdapter(
            child: _TvHero(
              items: heroItems.take(6).toList(),
              active: active,
              inListOf: _inList,
              metaOf: _heroMeta,
              onPlay: _play,
              onInfo: _openDetail,
              onToggleList: (item) => showListStatusSheet(
                context,
                item: item,
                onChanged: () {
                  if (mounted) setState(() {});
                },
              ),
              wrapButton: _tvWrapButton,
              onBrowseSources: _openBrowseSources,
            ),
          ),
        if (history.isNotEmpty)
          SliverToBoxAdapter(
            child: _TvContinueRail(
              history: history,
              onResume: _resume,
              onLongPress: _showContinueInfo,
              firstAutofocus: autofocus && heroItem == null && !loading,
            ),
          ),
        // The streaming-service rail, under Continue Watching exactly as on
        // phone. Movie/TV pane only, and only on a TMDB layout: the cards
        // page through the active video catalogue, and Simkl cannot answer a
        // `wp:` row — on Simkl every logo would open an empty grid.
        if (kind == StreamKind.movie && _streamingRailApplies)
          SliverToBoxAdapter(
            child: StreamingServicesRow(
              onOpen: _openStreamingService,
              onSeeAll: _openStreamingServices,
              firstAutofocus:
                  autofocus && heroItem == null && history.isEmpty && !loading,
            ),
          ),
        for (var i = 0; i < sections.length; i++)
          SliverToBoxAdapter(
            child: TvRail(
              section: sections[i],
              onTap: _openDetail,
              onLongPress: _showInfo,
              onSeeAll: () => _openSeeAll(sections[i]),
              firstAutofocus:
                  autofocus &&
                  heroItem == null &&
                  history.isEmpty &&
                  i == 0 &&
                  !loading,
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 48)),
      ],
    );
  }

  Widget _sourceCatalogueScroll(List<HistoryEntry> history, ContentMode mode) {
    final heroItems = _sourceCatalogueHeroItems.take(6).toList();
    Widget sourceCatalogueContent(ContentMode contentMode) =>
        SourceCatalogueHomeContent(
          controller: _sourceCatalogueController,
          initialSourceId: HomeCataloguePrefs.sourceIdFor(contentMode),
          mode: contentMode,
          onSourceSelected: (sourceId) {
            _sourceCatalogueSourceId = sourceId;
            if (HomeCataloguePrefs.sourceIdFor(contentMode) != sourceId) {
              unawaited(
                HomeCataloguePrefs.setSourceIdFor(contentMode, sourceId),
              );
            }
          },
          onSectionsChanged: _setSourceCatalogueSections,
          showSourcePicker: false,
          sectionBuilder: (section) => TvRail(
            section: section,
            onTap: _openSourceCatalogueDetail,
            onLongPress: _showInfo,
            onSeeAll: () => _openSeeAll(section, sourceCatalogue: true),
          ),
        );

    final content = sl.isRegistered<ContentModeCubit>()
        ? BlocBuilder<ContentModeCubit, ContentMode>(
            bloc: sl<ContentModeCubit>(),
            builder: (context, currentMode) =>
                sourceCatalogueContent(currentMode),
          )
        : sourceCatalogueContent(mode);

    return CustomScrollView(
      slivers: [
        _homeHeaderSliver(),
        if (heroItems.isNotEmpty)
          SliverToBoxAdapter(
            child: _TvHero(
              items: heroItems,
              active: true,
              inListOf: _inList,
              metaOf: _heroMeta,
              onPlay: _play,
              onInfo: _openSourceCatalogueDetail,
              onToggleList: (item) => showListStatusSheet(
                context,
                item: item,
                onChanged: () {
                  if (mounted) setState(() {});
                },
              ),
              wrapButton: _tvWrapButton,
              onBrowseSources: _openBrowseSources,
            ),
          ),
        if (history.isNotEmpty)
          SliverToBoxAdapter(
            child: _TvContinueRail(
              history: history,
              onResume: _resume,
              onLongPress: _showContinueInfo,
              firstAutofocus: heroItems.isEmpty,
            ),
          ),
        SliverToBoxAdapter(child: content),
        const SliverToBoxAdapter(child: SizedBox(height: 48)),
      ],
    );
  }
}

/// TV twin of the phone's `_NoSourcesGuide` — shown when nothing is installed
/// for the current mode. Same wording, sized for a 10-foot screen, and its
/// button is a [TvFocusable] with autofocus so the D-pad lands on it instead of
/// on an empty screen with nothing to reach.
typedef _TvCatalogBuilder =
    Widget Function(
      List<HomeSection> sections,
      List<HistoryEntry> history, {
      required bool loading,
      required bool autofocus,
      required bool active,
      required StreamKind kind,
    });

/// Keeps both 10-foot catalogues mounted and swaps visibility without
/// rebuilding hero + rails on every Anime ↔ Movie/TV flip.
class _TvDualCatalogHost extends StatefulWidget {
  const _TvDualCatalogHost({
    required this.animeKey,
    required this.movieKey,
    required this.animeSections,
    required this.movieSections,
    required this.history,
    required this.loading,
    required this.buildCatalog,
  });

  final GlobalKey animeKey;
  final GlobalKey movieKey;
  final List<HomeSection> animeSections;
  final List<HomeSection> movieSections;
  final List<HistoryEntry> history;
  final bool loading;
  final _TvCatalogBuilder buildCatalog;

  @override
  State<_TvDualCatalogHost> createState() => _TvDualCatalogHostState();
}

class _TvDualCatalogHostState extends State<_TvDualCatalogHost> {
  /// Autofocus only on the first paint — not on every Anime ↔ Movie/TV swap
  /// (re-autofocus was walking the full 10-foot tree and freezing the UI).
  bool _firstBuild = true;

  @override
  void initState() {
    super.initState();
    ZModePrefs.revision.addListener(_onStreamKind);
  }

  @override
  void dispose() {
    ZModePrefs.revision.removeListener(_onStreamKind);
    super.dispose();
  }

  void _onStreamKind() {
    if (!mounted) return;
    setState(() {});
  }

  Widget _pane({
    required StreamKind kind,
    required GlobalKey key,
    required List<HomeSection> rows,
  }) {
    final visible = ZModePrefs.streamKind == kind;
    final grantAutofocus = visible && _firstBuild;
    // Filter Continue Watching to match this pane's stream kind so anime
    // titles don't appear on the Movie/TV page and vice-versa.
    // Same isRegistered guard as the rail above.
    final registry = sl.isRegistered<ProviderRegistry>()
        ? sl<ProviderRegistry>()
        : null;
    final filteredHistory = registry == null
        ? widget.history
        : widget.history.where((e) {
            final type = registry.typeOf(e.sourceId);
            return kind == StreamKind.anime ? type != 'movie' : type == 'movie';
          }).toList();
    return Offstage(
      offstage: !visible,
      child: ExcludeFocus(
        excluding: !visible,
        child: KeyedSubtree(
          key: key,
          child: RepaintBoundary(
            child: widget.buildCatalog(
              rows,
              filteredHistory,
              loading: visible && widget.loading,
              autofocus: grantAutofocus,
              active: visible,
              kind: kind,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stack = Stack(
      key: const ValueKey('tv-home-dual-catalog'),
      fit: StackFit.expand,
      children: [
        _pane(
          kind: StreamKind.anime,
          key: widget.animeKey,
          rows: widget.animeSections,
        ),
        _pane(
          kind: StreamKind.movie,
          key: widget.movieKey,
          rows: widget.movieSections,
        ),
      ],
    );
    _firstBuild = false;
    return stack;
  }
}

class _TvNoSourcesGuide extends StatelessWidget {
  const _TvNoSourcesGuide({required this.mode});

  final ContentMode mode;

  @override
  Widget build(BuildContext context) {
    final (icon, _) = switch (mode) {
      ContentMode.anime => (Icons.live_tv_rounded, 'shows'),
      ContentMode.manga => (Icons.auto_stories_rounded, 'manga'),
      ContentMode.novel => (Icons.menu_book_rounded, 'novels'),
    };
    final l10n = context.l10n;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: AppColors.accent.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 54, color: AppColors.accent),
          ),
          const SizedBox(height: 24),
          Text(
            l10n.noModeSourcesYet(contentModeLabel(l10n, mode)),
            textAlign: TextAlign.center,
            style: AppText.headline.copyWith(fontSize: 26),
          ),
          const SizedBox(height: 12),
          Text(
            l10n.addSourceFromProvidersHint(contentModeContentNoun(l10n, mode)),
            textAlign: TextAlign.center,
            style: AppText.body.copyWith(
              color: AppColors.textSecondary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 30),
          TvFocusable(
            autofocus: true,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const BrowseSourcesScreen(),
              ),
            ),
            // ExcludeFocus so the D-pad stops on the TvFocusable itself, not on
            // the button inside it — same reason the TV onboarding buttons do.
            child: ExcludeFocus(
              child: SizedBox(
                height: 56,
                child: FilledButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const BrowseSourcesScreen(),
                    ),
                  ),
                  icon: const Icon(Icons.add_rounded, size: 22),
                  label: Text(l10n.browseSources),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                    ),
                    textStyle: AppText.button.copyWith(color: Colors.white),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
