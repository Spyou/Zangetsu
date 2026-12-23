import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../comments/comment_notifications.dart' show commentUnread;
import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/stremio/stremio_poster_shape.dart';
import '../../core/metadata/streaming_service.dart';
import '../../core/zmode/tmdb_catalogue.dart';
import '../../core/platform/apple_tv.dart';
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mode/content_mode.dart';
import '../../core/ui/nav_prefs.dart';
import '../../core/ui/performance_prefs.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../../core/models/watch_status.dart';
import '../../core/tracker/tracker_hub.dart';
import '../../core/notify/notification_service.dart';
import '../../core/ui/global_messenger.dart';
import '../../core/update/extension_auto_updater.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/provider_manager.dart';
import '../../core/mangayomi/mangayomi_cloudflare.dart';
import '../../core/models/episode.dart';
import '../../core/models/home_row.dart';
import '../../core/models/home_section.dart';
import '../../core/models/media_detail.dart';
import '../../core/models/media_item.dart';
import '../../core/models/video_source.dart';
import '../../core/models/provider_info.dart';
import '../../core/playback/my_list.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/title_prefs.dart';
import '../../core/playback/watch_history.dart';
import '../../core/reading/read_history.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/repository/source_repository.dart';
import '../../core/privacy/incognito_mode.dart';
import '../../core/state/active_source_cubit.dart';
import '../../core/tracker/tracker.dart';
import '../../core/tracker/tracker_item_url.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/zmode/zmode_prefs.dart';
import '../../l10n/l10n.dart';
import '../../core/announce/announcement.dart';
import '../announce/announcement_sheet.dart';
import '../community/community_sheet.dart';
import '../downloads/downloads_screen.dart';
import '../notify/subscriptions_screen.dart';
import '../reader/manga_reader_screen.dart';
import '../reader/novel_reader_screen.dart';
import '../settings/streaming_services_screen.dart';
import '../sources/aniyomi_repo_tab.dart' show kAniyomiReposBoxName;
import '../sources/providers_hub_screen.dart';
import '../sources/source_picker_row_actions.dart';
import '../sources/zangetsu_sources_screen.dart';
import '../update/update_dialog.dart';
import 'continue_opening.dart';
import 'continue_section.dart';
import '../../core/ui/placement_slide.dart';
import 'my_list_screen.dart';
import 'tracker_continue_section.dart';
import '../../core/ui/content_row.dart';
import '../../core/ui/banner_style.dart';
import '../../core/ui/featured_banner_edge.dart';
import '../../core/ui/featured_banner_panels.dart';
import '../../core/ui/featured_carousel.dart';
import '../../core/ui/featured_hero.dart';
import '../../core/theme/theme_controller.dart';
import '../../core/ui/poster_palette.dart';
import 'metadata_switch_sheet.dart';
import 'home_banner_header.dart';
import 'home_catalogue_prefs.dart';
import 'home_rows_slivers.dart';
import 'source_catalogue_home_content.dart';
import '../../core/ui/list_status_sheet.dart';
import '../../core/ui/media_info_sheet.dart';
import '../../core/ui/poster_card.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/poster_source/custom_poster_source.dart';
import '../../core/ui/row_skeleton.dart';
import '../../core/ui/source_switcher.dart';
import '../../core/ui/states.dart';
import '../auth/auth_cubit.dart';
import '../auth/reconnect.dart';
import '../detail/detail_screen.dart';
import '../history/history_screen.dart';
import '../player/native_mpv_route.dart';
import '../player/episode_player_route.dart';
import '../player/player_screen.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/zmode/source_matcher.dart';
import '../../core/zmode/metadata_repository.dart';
import '../../core/zmode/playback_resolver.dart';
import '../../core/zmode/zmode_ids.dart';
import 'streaming_services_row.dart';
import 'cubit/home_cubit.dart';
import 'cubit/home_rows_composer.dart';
import 'home_screen_tv.dart';
import 'search_screen.dart';
import 'cubit/tracker_home_rows.dart' show releasedCount;
import 'see_all_screen.dart';

/// Provides the [HomeCubit] (which owns the three browse rows + the carousel's
/// trending source) and kicks off the first load. The view itself stays
/// Stateful for the per-item lazy hero-description cache and the navigation
/// helpers.
class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    this.isTabActive = true,
    this.activeDockTab,
    this.deferStartupPrompts = false,
  });

  final bool isTabActive;
  final ValueListenable<DockTab>? activeDockTab;
  final bool deferStartupPrompts;

  @override
  Widget build(BuildContext context) {
    // Use the shared singleton so the splash can warm it before this mounts.
    return BlocProvider.value(
      value: sl<HomeCubit>(),
      child: _HomeView(
        isTabActive: isTabActive,
        activeDockTab: activeDockTab,
        deferStartupPrompts: deferStartupPrompts,
      ),
    );
  }
}

class _HomeView extends StatefulWidget {
  const _HomeView({
    required this.isTabActive,
    required this.activeDockTab,
    required this.deferStartupPrompts,
  });

  final bool isTabActive;
  final ValueListenable<DockTab>? activeDockTab;
  final bool deferStartupPrompts;

  @override
  State<_HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<_HomeView>
    with SingleTickerProviderStateMixin {
  /// How far the page is pulled down past its top, in px (0 at rest). The
  /// banner grows with it and eases back when the finger lifts.
  final ValueNotifier<double> _pull = ValueNotifier<double>(0);
  double _pullFrom = 0;
  late final AnimationController _pullBack =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 320),
      )..addListener(() {
        _pull.value =
            _pullFrom * (1 - Curves.easeOutCubic.transform(_pullBack.value));
      });
  static const double _maxPull = 200;

  bool _onPullNotification(ScrollNotification n) {
    if (PerformancePrefs.enabled || n.metrics.axis != Axis.vertical) {
      return false;
    }
    if (n is OverscrollNotification &&
        n.overscroll < 0 &&
        n.dragDetails != null) {
      _pullBack.stop();
      // Gets heavier the further you pull, like rubber.
      final grip = 0.55 * (1 - _pull.value / _maxPull);
      _pull.value = (_pull.value - n.overscroll * grip).clamp(0, _maxPull);
    } else if (n is ScrollEndNotification && _pull.value > 0) {
      _pullFrom = _pull.value;
      _pullBack.forward(from: 0);
    }
    return false; // pull-to-refresh above still sees it
  }

  final _repo = sl<CatalogueRepository>();
  final _myList = sl<MyListStore>();
  final _sourceCatalogueController = SourceCatalogueHomeController();
  final ValueNotifier<double> _headerScrollOffset = ValueNotifier<double>(0);

  /// False once the banner has scrolled away, so it stops changing slides
  /// nobody can see.
  final ValueNotifier<bool> _heroOnScreen = ValueNotifier<bool>(true);
  final FloatingGlassScrollHide _headerHide = FloatingGlassScrollHide();
  StreamSubscription<ContentMode>? _sourceCatalogueModeSubscription;
  late final ValueNotifier<bool> _sourceCatalogueSelection;
  // Per-mode pick, loaded in initState (needs the cubit) and reloaded on
  // every mode switch — a single shared id is what made manga forget anime.
  String? _sourceCatalogueSourceId;
  List<HomeSection> _sourceCatalogueSections = const [];
  bool _sourceCatalogueSelected = HomeCataloguePrefs.catalogueShown;

  /// Hero metadata cache: key = "sourceId:id". Futures are stored so they're
  /// never re-fetched on carousel rotation; pre-warmed when hero items load.
  final Map<String, Future<HeroMeta?>> _metaCache = {};
  bool _heroPrewarmed = false;
  bool _resumePrewarmed = false;
  bool _openingSourceCatalogueItem = false;

  /// Poster-tinted background colour for the hero-driven adaptive wash
  /// (null → normal theme background). Fed by [FeaturedHero.onArtColor].
  final ValueNotifier<Color?> _heroTint = ValueNotifier(null);

  // Auto update-check runs at most once per app process (not on every rebuild
  // or tab revisit). Static so it survives this widget being recreated.
  static bool _updateChecked = false;

  /// Continue cards mid-dissolve (key → ghost entry), retained in the row
  /// until the ash finishes and [_commitContinueExit] removes them for real —
  /// same exiting-retention as My List's poster grid.
  final _exitingWatch = <String, HistoryEntry>{};
  final _exitingReading = <String, ReadEntry>{};

  /// Committed-but-unconfirmed continue removals (w:/r: prefixed ghost keys).
  /// The row hides these the instant the commit starts so the slot closes and
  /// neighbours glide right away — instead of waiting out the store write
  /// plus the cloud round-trip, which is the seconds-long gap. Same shape as
  /// My List's `_gone`.
  final _goneContinue = <String>{};
  final _pendingContinue = <String, Future<void> Function()>{};

  @override
  void initState() {
    super.initState();
    _listenForWidgetResume();
    _sourceCatalogueSelection = HomeCataloguePrefs.sourceSelection;
    _sourceCatalogueSelection.addListener(_onSourceCatalogueSelectionChanged);
    HomeCataloguePrefs.revision.addListener(_onCatalogueRevision);
    _sourceCatalogueSourceId = HomeCataloguePrefs.sourceIdFor(
      sl<ContentModeCubit>().state,
    );
    _sourceCatalogueModeSubscription = sl<ContentModeCubit>().stream.listen((
      mode,
    ) {
      if (!mounted) return;
      if (_sourceCatalogueSelected) {
        // Reload THIS mode's saved source: the content widget resolves its
        // fallback from the id we hand it, so handing it the other mode's id
        // would persist a fallback over this mode's real pick.
        setState(() {
          _sourceCatalogueSourceId = HomeCataloguePrefs.sourceIdFor(mode);
          _sourceCatalogueSections = const [];
        });
      }
    });
    ThemeController.revision.addListener(_onThemeRevision);
    // The splash usually pre-warms the rows; only fetch here if it didn't
    // (e.g. first run right after onboarding, or a source with no warm yet).
    // tvOS: provider JS loads AFTER the splash (runDeferredAppleTvBootTasks).
    // load() here races that step and wedges QuickJS on the first RootShell
    // frame — looks stuck on the splash after a cloud restore (onboarded=true
    // pushes Home immediately; fresh installs see Onboarding first and miss it).
    if (!isAppleTv) {
      final cubit = context.read<HomeCubit>();
      if (cubit.state.sections == null && !cubit.state.loading) cubit.load();
    }
    _maybeStartLaunchChecks();
  }

  @override
  void didUpdateWidget(covariant _HomeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deferStartupPrompts && !widget.deferStartupPrompts) {
      _maybeStartLaunchChecks();
    }
  }

  void _maybeStartLaunchChecks() {
    if (widget.deferStartupPrompts || _updateChecked || isAppleTv) return;
    _updateChecked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await maybeShowUpdateDialog(context);
      if (mounted) await maybeShowCommunitySheet(context);
      if (mounted) await maybeShowAnnouncement(context);
    });
    _checkSourceUpdates();
  }

  Future<void> _commitContinueExit(String key) async {
    final watch = _exitingWatch.remove(key);
    final reading = _exitingReading.remove(key);
    final goneKey = watch != null
        ? 'w::$key'
        : reading != null
        ? 'r::$key'
        : null;
    Future<void> commit() async {
      if (watch != null) {
        await sl<WatchHistory>().remove(watch.sourceId, watch.showId);
      } else if (reading != null) {
        await sl<ReadHistory>().remove(reading.sourceId, reading.showId);
      }
    }

    if (goneKey == null) return;
    if (_pendingContinue.containsKey(goneKey)) {
      await _pendingContinue[goneKey]!();
      return;
    }
    // Hide the slot NOW and glide shut while the store (and the cloud
    // round-trip inside the commit) catch up — never after. The rebuild is
    // deferred a frame: committing from an unmount-phase dispose (screen
    // popped as the ash ended) must not setState synchronously.
    _pendingContinue[goneKey] = commit;
    _goneContinue.add(goneKey);
    safeRebuild(this);
    try {
      await commit();
    } catch (_) {
      _goneContinue.remove(goneKey);
      _pendingContinue.remove(goneKey);
      if (!mounted) return;
      safeRebuild(this);
      showGlobalSnack(
        reading != null
            ? "Couldn't remove from Continue Reading"
            : "Couldn't remove from Continue Watching",
      );
      return;
    }
    _pendingContinue.remove(goneKey);
  }

  @override
  void dispose() {
    _pullBack.dispose();
    _pull.dispose();
    _widgetLinkSub?.cancel();
    _openingContinue.dispose();
    _sourceCatalogueModeSubscription?.cancel();
    _sourceCatalogueSelection.removeListener(
      _onSourceCatalogueSelectionChanged,
    );
    HomeCataloguePrefs.revision.removeListener(_onCatalogueRevision);
    ThemeController.revision.removeListener(_onThemeRevision);
    _headerScrollOffset.dispose();
    _heroOnScreen.dispose();
    _headerHide.dispose();
    _heroTint.dispose();
    super.dispose();
  }

  void _onThemeRevision() {
    if (mounted) setState(() {});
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
      _sourceCatalogueSourceId = sourceId;
      _sourceCatalogueSections = const [];
      if (selected && sourceId == null) {
        _sourceCatalogueSourceId = sl<ActiveSourceCubit>().state;
      }
    });
  }

  Future<void> _openHomeCataloguePicker() async {
    final selection = await showMetadataSwitchSheet(
      context,
      sourceCatalogueSelected: HomeCataloguePrefs.sourceSelected,
      stremioCatalogueSelected: HomeCataloguePrefs.stremioSelected,
    );
    if (!mounted || selection == null) return;
    final mode = sl<ContentModeCubit>().state;
    final kind = switch (selection) {
      HomeCatalogueSelection.metadata => HomeCatalogueKind.metadata,
      HomeCatalogueSelection.source => HomeCatalogueKind.source,
      HomeCatalogueSelection.stremio => HomeCatalogueKind.stremio,
    };
    if (kind == HomeCataloguePrefs.catalogueKind) return;
    await HomeCataloguePrefs.setCatalogue(mode, kind);
  }

  void _selectHomeCatalogueSource(String sourceId) {
    final mode = sl<ContentModeCubit>().state;
    if (sourceId == _sourceCatalogueSourceId &&
        sourceId == HomeCataloguePrefs.sourceIdFor(mode)) {
      return;
    }
    setState(() {
      _sourceCatalogueSourceId = sourceId;
      _sourceCatalogueSections = const [];
    });
    unawaited(HomeCataloguePrefs.setSourceIdFor(mode, sourceId));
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

  /// Best-effort, non-blocking check for CloudStream source updates on launch.
  /// READ-ONLY (re-fetches catalogs, downloads nothing); posts a notification
  /// when updates exist and the user left that toggle on. Deferred a few seconds
  /// so it never competes with first content load, and fully guarded so it can
  /// NEVER affect startup or playback.
  Future<void> _checkSourceUpdates() async {
    final prefs = sl<PlaybackPrefs>();
    final autoUpdate = prefs.autoUpdateExtensions;
    // The read-only notify path below is Android-only; keep that gate unless
    // we're auto-updating (JS providers auto-update on any platform).
    if (!autoUpdate && !Platform.isAndroid) return;
    await Future<void>.delayed(const Duration(seconds: 4));
    if (!mounted) return;

    // Auto-update path: apply updates across all ecosystems, throttled to
    // ~once a day across launches. Best-effort — never touches startup.
    if (autoUpdate) {
      final now = DateTime.now().millisecondsSinceEpoch;
      const dayMs = 24 * 60 * 60 * 1000;
      if (now - prefs.lastExtensionUpdateMs < dayMs) return;
      await prefs.setLastExtensionUpdateMs(now);
      final updated = await ExtensionAutoUpdater.run();
      if (!mounted) return;
      if (updated > 0) {
        final title = context.l10n.extensionsUpdated;
        await NotificationService.instance.showMessage(
          id: 779100,
          title: title,
          body:
              '$updated extension${updated == 1 ? '' : 's'} updated to the latest version.',
        );
      }
      return;
    }

    try {
      final csManager = sl<CloudStreamManager>();
      final csCount = await csManager.checkAllUpdates();

      var aniCount = 0;
      try {
        final repoUrls = Hive.isBoxOpen(kAniyomiReposBoxName)
            ? Hive.box<String>(kAniyomiReposBoxName).values.toList()
            : const <String>[];
        if (repoUrls.isNotEmpty) {
          aniCount = await sl<AniyomiManager>().checkAllUpdates(repoUrls);
        }
      } catch (_) {
        /* aniyomi check must never break the CS check or startup */
      }

      final total = csCount + aniCount;
      if (total > 0 && csManager.notifyUpdates) {
        await NotificationService.instance.showSourceUpdates(count: total);
      }
    } catch (_) {
      /* never affects startup */
    }
  }

  /// Genres + episode count for the hero banner (lazily fetched, cached).
  ///
  /// Settles on the FIRST of two answers: the partial a metadata title hands
  /// over once its catalogue has replied, or the finished detail. A metadata
  /// title's `detail()` also pairs the title with an installed source before
  /// it returns, and that pairing searches every installed source in turn —
  /// one report spent 18 seconds on a title no source carried, with the
  /// banner's caption blank the whole time and the carousel rotating on. The
  /// caption is genres, a count and a year; the catalogue supplies all three
  /// up front, and the source is only needed for episode *urls*, which the
  /// banner never reads. Once that partial result arrives, the unused source
  /// match is abandoned so Home cannot keep provider work running underneath
  /// a detail screen.
  ///
  /// A source-backed title never calls `onPartial` — it has nothing to search
  /// for — and completes on the second branch exactly as it always did.
  Future<HeroMeta?> _heroMeta(MediaItem m) =>
      _metaCache.putIfAbsent('${m.sourceId}:${m.id}', () async {
        final first = Completer<MediaDetail?>();
        void settle(MediaDetail? d) {
          if (!first.isCompleted) first.complete(d);
        }

        // _detailOf swallows its errors, so this always settles.
        unawaited(
          _detailOf(
            m.url,
            m.sourceId,
            onPartial: settle,
            abandoned: () => first.isCompleted,
          ).then(settle),
        );
        final d = await first.future;
        if (d == null) return null;
        return HeroMeta(
          genres: d.genres,
          episodeCount: d.episodes.length,
          year: d.year,
        );
      });

  /// Warm ONLY the first hero's metadata (the slide shown first). The rest load
  /// lazily, one at a time, as the carousel rotates — each via the hero's own
  /// `FutureBuilder` on [_heroMeta] (cached). Firing ALL of them up front fired
  /// one `detail()` per hero AT ONCE; for a heavy CloudStream source (e.g.
  /// MovieBox) those N concurrent `load()`s saturated the read pool and froze
  /// the UI thread → ANR. One-at-a-time on rotation is fine even for MovieBox.
  /// Resolve the stream for the top Continue Watching row before it is tapped.
  ///
  /// It is the most-tapped thing on Home, and the caches that make a resolve
  /// instant live in memory only — so the first play after opening the app
  /// always paid full price (7.3s median across 139 plays on 2.2.0, 20s at
  /// p90). The episode url is already on the history row, so this costs one
  /// resolve and no source search.
  ///
  /// Only the first row: warming the whole rail would fire a resolve per show
  /// for shows nobody asked for. Fire-and-forget, after the frame, so it never
  /// competes with Home rendering — and a failure just means Play does the
  /// work itself, as before.
  void _prewarmResume() {
    if (_resumePrewarmed) return;
    _resumePrewarmed = true;
    final rows = sl<WatchHistory>().all();
    if (rows.isEmpty) return;
    final e = rows.first;
    if (e.episodeUrl.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ProviderManager.inBackground(() {
        // Z Mode's source id is only a catalogue pseudo-id. Use the actual
        // source remembered for this title and stop there: a speculative
        // startup warm must never turn into an Auto Resolve sweep.
        if (e.sourceId == ZmodeIds.sourceId) {
          if (!sl.isRegistered<PlaybackResolver>()) {
            return Future.value(<VideoSource>[]);
          }
          return sl<PlaybackResolver>().prewarmRememberedSource(e.episodeUrl);
        }
        return _repo.sources(e.episodeUrl, sourceId: e.sourceId, fast: true);
      }).catchError((_) => <VideoSource>[]);
    });
  }

  void _prewarmHeroMeta(List<MediaItem> items) {
    if (_heroPrewarmed || items.isEmpty) return;
    _heroPrewarmed = true;
    _prewarmResume();
    _heroMeta(items.first);
  }

  void _openDetail(MediaItem item) {
    // Only rebuild Home if this visit actually changed My List — Continue
    // Watching/Reading rows already listen to their Hive boxes, so a blanket
    // setState made every back-press rebuild the whole page for nothing.
    final listRev = _myList.revision.value;
    Navigator.push(context, DetailScreen.route(item)).then((_) {
      if (mounted && _myList.revision.value != listRev) setState(() {});
    });
  }

  Future<void> _withSourceCatalogueItem(
    MediaItem item,
    FutureOr<void> Function(MediaItem) action,
  ) async {
    if (_openingSourceCatalogueItem) return;
    _openingSourceCatalogueItem = true;
    try {
      final target = await sourceCatalogueTargetFor(item);
      if (mounted) await action(target);
    } finally {
      _openingSourceCatalogueItem = false;
    }
  }

  void _openSourceCatalogueDetail(MediaItem item) {
    unawaited(_withSourceCatalogueItem(item, _openDetail));
  }

  void _showSourceCatalogueInfo(MediaItem item) {
    unawaited(_withSourceCatalogueItem(item, _showInfo));
  }

  String _typeLabel(ProviderType t) =>
      t == ProviderType.movie ? 'Movie' : 'Anime';

  Future<MediaDetail?> _detailOf(
    String url,
    String sourceId, {
    void Function(MediaDetail partial)? onPartial,
    bool Function()? abandoned,
  }) async {
    try {
      return await _repo.detail(
        url,
        sourceId: sourceId,
        onPartial: onPartial,
        abandoned: abandoned,
      );
    } catch (_) {
      return null;
    }
  }

  /// Netflix-style long-press info card for a browse-row item.
  void _showInfo(MediaItem item) {
    showMediaInfoSheet(
      context,
      title: item.title,
      englishTitle: item.englishTitle,
      cover: item.cover,
      headers: item.coverHeaders,
      typeLabel: _typeLabel(item.type),
      subCount: item.subCount,
      dubCount: item.dubCount,
      detail: _detailOf(item.url, item.sourceId),
      inMyList: _myList.contains(item),
      onPlay: () => _playFeatured(item),
      onOpenDetail: () => _openDetail(item),
      onToggleMyList: () async {
        await showListStatusSheet(
          context,
          item: item,
          onChanged: () {
            if (mounted) setState(() {});
          },
        );
        return _myList.contains(item);
      },
    );
  }

  /// Long-press info card for a Continue Watching item — adds Resume + Remove.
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
      inMyList: _myList.contains(stub),
      playLabel: 'Resume',
      progress: e.progress,
      progressLabel: e.episodeNumber != null
          ? 'Episode ${e.episodeNumber!.toInt()} · $pct% watched'
          : '$pct% watched',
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
        return _myList.contains(stub);
      },
      onRemoveFromContinue: () {
        // The sheet already popped: hold the card as a ghost so the ash
        // plays in place, then commit the removal when it finishes.
        final key = watchGhostKey(e);
        if (_exitingWatch.containsKey(key)) return;
        _exitingWatch[key] = e;
        if (mounted) setState(() {});
      },
    );
  }

  /// Long-press info card for a Continue Reading item — the manga/novel twin of
  /// [_showContinueInfo]: Read + Remove + My List, backed by [ReadHistory].
  void _showContinueReadingInfo(ReadEntry e) {
    final showUrl = e.detailUrl;
    final stub = MediaItem(
      id: e.showId,
      title: e.title,
      cover: e.cover,
      url: showUrl,
      type: e.type,
      sourceId: e.sourceId,
    );
    final pct = e.total > 0 ? ((e.pos / e.total) * 100).round() : 0;
    final progress = e.total > 0 ? (e.pos / e.total).clamp(0.0, 1.0) : 0.0;
    showMediaInfoSheet(
      context,
      title: e.title,
      cover: e.cover,
      detail: _detailOf(showUrl, e.sourceId),
      inMyList: _myList.contains(stub),
      playLabel: 'Read',
      progress: progress,
      progressLabel: e.chapterNumber != null
          ? 'Chapter ${e.chapterNumber!.toInt()} · $pct% read'
          : '$pct% read',
      onPlay: () => _resumeReading(e),
      onOpenDetail: () => _openDetail(stub),
      onToggleMyList: () async {
        await showListStatusSheet(
          context,
          item: stub,
          onChanged: () {
            if (mounted) setState(() {});
          },
        );
        return _myList.contains(stub);
      },
      onRemoveFromContinue: () {
        final key = readGhostKey(e);
        if (_exitingReading.containsKey(key)) return;
        _exitingReading[key] = e;
        if (mounted) setState(() {});
      },
    );
  }

  Future<void> _playFeatured(MediaItem item) async {
    // Manga/novel: the hero's primary action says "Read", so it must not drop
    // into the video player. Route to the title instead — Detail owns the real
    // Read button, which resolves the chapter list, picks up the saved reading
    // position and routes manga vs novel to the right reader. Duplicating that
    // here would mean re-implementing chapter resolution on Home.
    if (sl<ContentModeCubit>().state.isReading) {
      _openDetail(item);
      return;
    }
    // A metadata title only plays once a source has been paired with it. If
    // that pairing isn't known yet, go to Detail rather than into the player:
    // Detail resolves it, and when nothing matches it says so (dimmed Play,
    // "No episodes available from this source", Wrong title?). Pushing the
    // player instead just spins and fails, and that got more likely once one
    // declared source replaced the search-every-source sweep.
    //
    // `saved` is a synchronous store read, so a title you have opened before
    // still plays instantly — only the unknown ones take the detour.
    if (ZmodeIds.isZ(item.url)) {
      final c = ZmodeIds.parseShow(item.url);
      if (c == null || sl<SourceMatcher>().saved(c) == null) {
        _openDetail(item);
        return;
      }
    }
    // Fresh play: prefer a saved per-title sub/dub choice, else the global
    // default category, else 'sub'.
    final category =
        sl<TitlePrefsStore>().category(item.sourceId, item.url) ??
        sl<PlaybackPrefs>().defaultCategory;
    // Instant nav — the player resolves the episode list behind its loader.
    await Navigator.push(
      context,
      episodePlayerRoute(
        nativeHandoff: _nativePlayerHandoff,
        builder: (_) => PlayerScreen(
          sourceId: item.sourceId,
          episodesResolver: () =>
              _repo.episodes(item.url, sourceId: item.sourceId),
          resume: sl<ResumeStore>(),
          resolveSources: (u) =>
              _repo.sources(u, sourceId: item.sourceId, fast: true),
          history: sl<WatchHistory>(),
          showTitle: item.title,
          loadingLogo: item.titleLogo,
          loadingBackdrop: item.banner,
          cover: item.cover,
          coverHeaders: item.coverHeaders,
          showUrl: item.url,
          downloadShowId: item.id,
          category: category,
          malId: item.malId,
          scrobbleTitle: item.type == ProviderType.anime ? item.title : null,
          tmdbId: item.tmdbId,
          tmdbIsTv: item.tmdbIsTv,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// True when PlayerScreen will hand off to the native ExoPlayer activity.
  /// The route must then paint nothing (like Detail's handoff) so the grey
  /// loading skeleton never flashes before the Activity takes over. No seed
  /// or override here, so the choice is exactly [PlaybackPrefs]'s package.
  bool get _nativePlayerHandoff =>
      Platform.isAndroid &&
      routedPlayer(sl<PlaybackPrefs>().externalPlayerPackage) ==
          PlaybackPrefs.androidPlayerId;

  // The Continue Watching widget opens zangetsu://resume?s=<source>&id=<show>.
  // Handled here because this is where Home's own resume lives, so a widget
  // tap runs the very same path as tapping the card.
  static bool _widgetInitialHandled = false;
  static String? _lastWidgetLink;
  static DateTime _lastWidgetAt = DateTime.fromMillisecondsSinceEpoch(0);
  StreamSubscription<Uri>? _widgetLinkSub;

  void _listenForWidgetResume() {
    if (!Platform.isAndroid) return;
    final links = AppLinks();
    _widgetLinkSub = links.uriLinkStream.listen(_onWidgetLink, onError: (_) {});
    // The launch link is remembered by the plugin and would be handed to every
    // Home that gets rebuilt later (profile or mode switch), resuming again.
    if (_widgetInitialHandled) return;
    _widgetInitialHandled = true;
    links
        .getInitialLink()
        .then((u) {
          if (u != null) _onWidgetLink(u);
        })
        .catchError((_) {});
  }

  void _onWidgetLink(Uri uri) {
    if (uri.scheme != 'zangetsu' || uri.host != 'resume' || !mounted) return;
    // The launch link can arrive on both the stream and getInitialLink.
    final now = DateTime.now();
    if (_lastWidgetLink == '$uri' &&
        now.difference(_lastWidgetAt) < const Duration(seconds: 3)) {
      return;
    }
    _lastWidgetLink = '$uri';
    _lastWidgetAt = now;
    final source = uri.queryParameters['s'];
    final show = uri.queryParameters['id'];
    final entry = sl<WatchHistory>()
        .all()
        .where((e) => e.sourceId == source && e.showId == show)
        .firstOrNull;
    if (entry != null) unawaited(_resume(entry));
  }

  /// The Continue Watching card that has grown into the opening popup.
  final _openingContinue = ValueNotifier<String?>(null);

  /// A tap on a Continue Watching card: it grows into the episode card, which
  /// stays up until the player covers it.
  Future<void> _resumeFromCard(HistoryEntry e, ContinueTap tap) async {
    if (_openingContinue.value != null) return;
    final prefs = sl<PlaybackPrefs>();
    final navigator = Navigator.of(context);
    late final ContinueOpeningRoute route;
    route = ContinueOpeningRoute(
      entry: e,
      tap: tap,
      upright:
          prefs.playerOrientation == 'portrait' ||
          (prefs.playerOrientation == 'system' &&
              MediaQuery.orientationOf(context) == Orientation.portrait),
      edgeToEdge: _nativePlayerHandoff && prefs.portraitVideoEdgeToEdge,
      load: () => _repo.episodes(
        e.showUrl,
        category: e.category,
        sourceId: e.sourceId,
      ),
      onEmpty: () => ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.noEpisodesAvailableFromThisSource)),
      ),
      onReady: (episodes, run) async {
        final artwork = _nativePlayerHandoff
            ? await continuePosterFile(tap)
            : null;
        if (!mounted) return;
        final player = _resume(
          e,
          episodes: episodes,
          cardHandoff: () => {
            'cardShownMs': run.shownMs ?? 0,
            'cardProgress': e.progress,
            'cardArtwork': ?artwork,
          },
        );
        await Future.any([player, _playerCoversHome()]);
        if (route.isActive) navigator.removeRoute(route);
      },
    );
    final poster = continuePoster(e, tap);
    if (poster != null) {
      await Future.any([
        precacheImage(poster, context, onError: (_, _) {}),
        Future<void>.delayed(const Duration(milliseconds: 120)),
      ]);
      if (!mounted || _openingContinue.value != null) return;
    }
    _openingContinue.value = watchGhostKey(e);
    unawaited(navigator.push(route));
    await route.completed;
    if (mounted) _openingContinue.value = null;
  }

  /// The Android players are a screen of their own that opens over this one; ours
  /// slides in.
  Future<void> _playerCoversHome() async {
    if (_nativePlayerHandoff) {
      for (var i = 0; i < 60; i++) {
        final state = WidgetsBinding.instance.lifecycleState;
        if (state != null && state != AppLifecycleState.resumed) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 700));
  }

  /// Resumes [e]. Without [episodes] (the banner sheet, the home-screen widget)
  /// the player opens at once and fetches the list behind its own loader.
  Future<void> _resume(
    HistoryEntry e, {
    List<Episode> episodes = const [],
    Map<String, Object> Function()? cardHandoff,
  }) async {
    final index = continueEpisodeIndex(e, episodes);
    await Navigator.push(
      context,
      episodePlayerRoute(
        nativeHandoff: _nativePlayerHandoff,
        builder: (_) => PlayerScreen(
          sourceId: e.sourceId,
          episodes: episodes,
          startIndex: index < 0 ? 0 : index,
          episodesResolver: episodes.isNotEmpty
              ? null
              : () => _repo.episodes(
                  e.showUrl,
                  category: e.category,
                  sourceId: e.sourceId,
                ),
          cardHandoff: cardHandoff,
          resumeEpisodeId: e.episodeId,
          resumeEpisodeNumber: e.episodeNumber,
          resumePosition: e.position,
          resume: sl<ResumeStore>(),
          resolveSources: (u) =>
              _repo.sources(u, sourceId: e.sourceId, fast: true),
          history: sl<WatchHistory>(),
          showTitle: e.showTitle,
          cover: e.cover,
          coverHeaders: e.coverHeaders,
          showUrl: e.showUrl,
          category: e.category,
          malId: e.malId,
          scrobbleTitle: e.malId != null ? e.showTitle : null,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// Resume from Continue Reading. [ReadEntry] only carries the last-read
  /// CHAPTER's own url (not the show's page url — unlike [HistoryEntry],
  /// which has both), so this can't re-resolve the show's full chapter list
  /// up front the way [_resume] does for video. It reopens exactly that one
  /// chapter at its saved scroll position (restored by the reader itself via
  /// ReadStore) and passes `resolveChapters: true` — the reader fetches the
  /// full list itself in the background and lights up prev/next once it
  /// lands, without touching the chapter already on screen.
  ///
  /// Routes to [MangaReaderScreen] or [NovelReaderScreen] by [ReadEntry.type]
  /// — see [readerFor]. [ReadEntry] has no malId of its own (it's populated
  /// from the tapped MediaItem/detail at read-start, same as WatchHistory's
  /// scrobbleTitle path), so a resumed session still can't scrobble; that's
  /// an existing gap, not something this resume path can close on its own.
  Future<void> _resumeReading(ReadEntry e) async {
    final chapter = Episode(
      id: e.chapterId,
      title: e.chapterNumber != null
          ? 'Chapter ${e.chapterNumber!.toInt()}'
          : 'Chapter',
      number: e.chapterNumber,
      url: e.chapterUrl,
    );
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => readerFor(e, chapter)),
    );
    if (mounted) setState(() {});
  }

  /// Row entrance is now handled per-item by [RevealItem] (the cascade
  /// cascade). This wrapper used to fade the whole row in, which MASKED that
  /// cascade — so it's now a passthrough, kept only so its call sites are
  /// untouched. Returns [child] unchanged.
  Widget _animated(Widget child) => child;

  /// Clearance + source/incognito chips beneath the pinned Liquid Glass bar.
  Widget _buildHeader({bool edgeBanner = false}) {
    Widget sourceSwitcher() {
      if (HomeCataloguePrefs.stremioSelected) return const SizedBox.shrink();
      if (!_sourceCatalogueSelected) return const HomeSourceSwitcherSlot();
      final sourceId = _sourceCatalogueSourceId;
      if (sourceId == null) return const SizedBox.shrink();
      return SourceSwitcher(
        currentId: sourceId,
        onChanged: _selectHomeCatalogueSource,
        trailingBuilder: (id) => SourcePickerRowActions(
          sourceId: id,
          onCloudflareSolved: (solvedId) async {
            if (!mounted || solvedId != _sourceCatalogueSourceId) return;
            await _sourceCatalogueController.refresh();
          },
        ),
      );
    }

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 58, 16, 0),
        child: ValueListenableBuilder<int>(
          valueListenable: ZModePrefs.revision,
          builder: (context, _, _) {
            final showSource =
                !HomeCataloguePrefs.stremioSelected &&
                (_sourceCatalogueSelected || !ZModePrefs.enabled);
            return ValueListenableBuilder<bool>(
              valueListenable: IncognitoMode.notifier,
              builder: (context, incognito, _) {
                if (!showSource && !incognito) {
                  return const SizedBox.shrink();
                }
                return Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    if (incognito) const _IncognitoChip(),
                    if (showSource) sourceSwitcher(),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  void _syncHeroOnScreen(ScrollMetrics metrics) {
    if (!mounted || metrics.axis != Axis.vertical) return;
    _heroOnScreen.value = metrics.pixels < heroHeightFor(context);
  }

  /// Clears the adaptive tint after the current frame — [bannerBuilder] runs
  /// during build, so the notifier must not be written synchronously there.
  void _clearHeroTintSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _heroTint.value = null;
    });
  }

  /// The banner for [bannerId], with the same items and the same callbacks
  /// whichever one is showing.
  Widget _featuredBanner(
    String bannerId,
    List<MediaItem> heroItems,
    bool isActive,
  ) {
    final reading = sl<ContentModeCubit>().state.isReading;
    void toggleList(MediaItem m) {
      Future<void> showSheet(MediaItem target) => showListStatusSheet(
        context,
        item: target,
        onChanged: () {
          if (mounted) setState(() {});
        },
      );
      if (_sourceCatalogueSelected) {
        unawaited(_withSourceCatalogueItem(m, showSheet));
      } else {
        unawaited(showSheet(m));
      }
    }

    void onInfo(MediaItem m) => _sourceCatalogueSelected
        ? _openSourceCatalogueDetail(m)
        : _openDetail(m);
    void onPlay(MediaItem m) {
      if (_sourceCatalogueSelected) {
        unawaited(_withSourceCatalogueItem(m, _playFeatured));
      } else {
        unawaited(_playFeatured(m));
      }
    }

    switch (bannerId) {
      case BannerStyle.panelsId:
        _clearHeroTintSoon();
        return FeaturedBannerPanels(
          items: heroItems,
          reading: reading,
          isActive: isActive,
          inList: (m) => _myList.contains(m),
          onPlay: onPlay,
          onInfo: onInfo,
          onToggleList: toggleList,
          meta: _heroMeta,
        );
      case BannerStyle.edgeId:
        return FeaturedBannerEdge(
          items: heroItems,
          reading: reading,
          isActive: isActive,
          onInfo: onInfo,
          meta: _heroMeta,
          onArtColor: ThemeController.adaptiveColour
              ? (c) => _heroTint.value = c == null
                    ? null
                    : tintFromDominant(c, blend: adaptiveColourBlend)
              : null,
          backgroundTint: ThemeController.adaptiveColour ? _heroTint : null,
        );
      default:
        // Auto-rotating carousel (up to 6 trending items)
        return FeaturedCarousel(
          items: heroItems,
          reading: reading,
          inList: (m) => _myList.contains(m),
          onPlay: onPlay,
          onInfo: onInfo,
          onToggleList: toggleList,
          meta: _heroMeta,
          style: HeroTransition.cinematic,
          onArtColor: ThemeController.adaptiveColour
              ? (c) => _heroTint.value = c == null
                    ? null
                    : tintFromDominant(c, blend: adaptiveColourBlend)
              : null,
          backgroundTint: ThemeController.adaptiveColour ? _heroTint : null,
          isActive: isActive,
        );
    }
  }

  /// Bell → Notifications screen inside the Liquid Glass cluster. The accent
  /// dot shows while any announcement is unseen and clears itself reactively.
  Widget _notificationBell(
    BuildContext context, {
    double scrollProgress = 0.0,
  }) {
    void openNotifications() => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SubscriptionsScreen()),
    );

    Widget bell() {
      final style = resolveFloatingGlassStyle(
        context,
        scrollProgress: scrollProgress,
      );
      final hasUnread =
          commentUnread.value > 0 ||
          (Hive.isBoxOpen(AnnouncementStore.boxName) &&
              AnnouncementStore().unseenCount() > 0);
      return FloatingGlassClusterAction(
        tooltip: context.l10n.notifications,
        scrollProgress: scrollProgress,
        onPressed: openNotifications,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(
              Icons.notifications_rounded,
              size: 21,
              color: style.foreground,
            ),
            if (hasUnread)
              Positioned(
                top: -1,
                right: -1,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: style.accent,
                    border: Border.all(
                      color: Theme.of(context).colorScheme.surface,
                      width: 1.5,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    // Rebuild the dot when the announcements box changes (e.g. markAllSeen),
    // or when comment notifications arrive / are read.
    return ValueListenableBuilder<int>(
      valueListenable: commentUnread,
      builder: (context, _, child) {
        if (!Hive.isBoxOpen(AnnouncementStore.boxName)) return bell();
        return ValueListenableBuilder(
          valueListenable: Hive.box(AnnouncementStore.boxName).listenable(),
          builder: (context, _, child) => bell(),
        );
      },
    );
  }

  /// Builds one provider-defined browse row (poster cards). The section is
  /// already guaranteed non-empty by [SourceRepository.home].
  Widget _sectionRow(HomeSection section, {bool sourceCatalogue = false}) {
    final items = section.items;
    final landscapeMode = posterLayout(context) == PosterCardLayout.wide;
    final aspects = items
        .map((item) => stremioPosterAspect(item, landscape: landscapeMode))
        .toList();

    String? artworkUrl(int index) {
      final item = items[index];
      final aspect = aspects[index];
      final wide = aspect == null ? landscapeMode : aspect > 1;
      return CustomPosterSource.urlForItem(
            item,
            surface: CustomPosterSurface.home,
            shape: wide ? 'landscape' : 'poster',
          ) ??
          (item.sourceId == 'stremio'
              ? stremioPosterImage(item, landscape: landscapeMode)
              : landscapeMode && item.banner?.isNotEmpty == true
              ? item.banner
              : item.cover);
    }

    final widths = [
      for (final aspect in aspects)
        aspect == null
            ? posterRowWidth(context)
            : (aspect > 1
                      ? 184
                      : aspect == 1
                      ? 144
                      : 116) *
                  posterCardScale(context),
    ];
    final heights = [
      for (var i = 0; i < items.length; i++)
        aspects[i] == null
            ? posterRowHeight(context)
            : posterCellHeight(
                widths[i],
                artAspectRatio: aspects[i],
                textScaler: MediaQuery.textScalerOf(context),
                titleInside: posterTitleInside(
                  context,
                  wide: aspects[i]! > 1,
                  item: items[i],
                ),
              ),
    ];
    return _animated(
      ContentRow(
        title: section.title,
        titleStyle: AppText.homeShelfTitle,
        itemWidth: posterRowWidth(context),
        itemWidthForIndex: (i) => widths[i],
        itemHeight: heights.fold<double>(0, (a, b) => a > b ? a : b),
        itemCount: items.length,
        prefetchUrl: artworkUrl,
        prefetchHeaders: (i) =>
            artworkUrl(i) == items[i].cover ? items[i].coverHeaders : null,
        onSeeAll: () => _openSeeAll(section, sourceCatalogue: sourceCatalogue),
        itemBuilder: (c, i) => Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            height: heights[i],
            child: PosterCard(
              title: items[i].title,
              logoItem: items[i],
              surface: CustomPosterSurface.home,
              imageUrl: items[i].cover,
              headers: items[i].coverHeaders,
              cellWidth: widths[i],
              wideOverride: aspects[i] == null ? null : aspects[i]! > 1,
              wideImageUrl: items[i].banner,
              genres: items[i].genres,
              isAdult: items[i].isAdult,
              qualityBadge: items[i].quality,
              scoreBadge: items[i].score,
              dubBadge: items[i].dubBadge,
              onTap: () => sourceCatalogue
                  ? _openSourceCatalogueDetail(items[i])
                  : _openDetail(items[i]),
              onLongPress: () => sourceCatalogue
                  ? _showSourceCatalogueInfo(items[i])
                  : _showInfo(items[i]),
            ),
          ),
        ),
      ),
    );
  }

  /// Open one streaming service's catalogue from the rail.
  ///
  /// Goes straight to the paginated grid rather than via the services screen —
  /// the rail already IS the service picker, so a stop in between would be a
  /// screen you pass through.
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
        builder: (_) => SeeAllScreen(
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

  /// One row of the merged home arrangement, as a sliver. Every [HomeRow]
  /// type maps to the widget that already renders that shape — the sealed
  /// switch makes a future row type a compile error here instead of a silent
  /// gap, and the local row reuses [ContinueSection] itself so its reactive
  /// Hive/mode behaviour is identical wherever the user drags it.
  Widget _homeRowSliver(HomeRow row) => row is LocalContinueHomeRow
      ? ContinueSection(
          onResume: _resumeFromCard,
          opening: _openingContinue,
          onLongPress: _showContinueInfo,
          onSeeAll: _openHistory,
          onResumeReading: _resumeReading,
          onLongPressReading: _showContinueReadingInfo,
          exitingIds: {..._exitingWatch.keys, ..._exitingReading.keys},
          ghostWatch: _exitingWatch.values.toList(),
          ghostReading: _exitingReading.values.toList(),
          hiddenIds: _goneContinue,
          pendingIds: _pendingContinue.keys.toSet(),
          onExited: _commitContinueExit,
        )
      : SliverToBoxAdapter(child: _homeRowContent(row));

  Widget _homeRowContent(HomeRow row) => switch (row) {
    LocalContinueHomeRow() => throw StateError(
      'Continue is rendered as a sliver',
    ),
    StreamingServicesHomeRow() => StreamingServicesRow(
      onOpen: _openStreamingService,
      onSeeAll: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const StreamingServicesScreen(),
        ),
      ),
    ),
    ProviderHomeRow(:final section) => _sectionRow(section),
    TrackerContinueHomeRow(:final items, :final trackerName) =>
      TrackerContinueSection(
        items: items,
        trackerName: trackerName,
        onOpen: _openTrackerEntry,
        onSeeAll: () => _openTrackerList(trackerName, WatchStatus.watching),
        onLongPress: _showTrackerInfo,
      ),
    NewEpisodesHomeRow(:final items, :final trackerName) => NewEpisodesSection(
      items: items,
      trackerName: trackerName,
      onOpen: _openTrackerEntry,
      onSeeAll: () => _openNewEpisodes(items),
      onLongPress: _showTrackerInfo,
    ),
    TrackerListHomeRow(:final status, :final items, :final trackerName) =>
      TrackerListSection(
        status: status,
        items: items,
        trackerName: trackerName,
        onOpen: _openTrackerEntry,
        onSeeAll: () => _openTrackerList(trackerName, status),
        onLongPress: _showTrackerInfo,
      ),
  };

  List<Widget> _sourceCatalogueHomeSlivers(List<HomeRow> rows) {
    final slivers = <Widget>[];
    var insertedCatalogue = false;
    void insertCatalogue() {
      if (insertedCatalogue) return;
      insertedCatalogue = true;
      slivers.add(_sourceCatalogueHomeSliver());
    }

    for (final row in rows) {
      // Only the selected source contributes catalogue rows. Keep the local
      // Continue row, but do not mix AniList/MAL tracker rows into this view.
      if (row is ProviderHomeRow || row is StreamingServicesHomeRow) {
        insertCatalogue();
      } else if (row is LocalContinueHomeRow) {
        slivers.add(_homeRowSliver(row));
      }
    }
    if (!insertedCatalogue) insertCatalogue();
    return slivers;
  }

  Widget _sourceCatalogueHomeSliver() {
    return BlocBuilder<ContentModeCubit, ContentMode>(
      bloc: sl<ContentModeCubit>(),
      builder: (context, mode) => SourceCatalogueHomeContent(
        sliver: true,
        controller: _sourceCatalogueController,
        // Fresh prefs read, not the field: the cubit emits before our stream
        // listener refreshes the field, and handing the content a stale
        // (other-mode) id here is exactly what persisted fallbacks over picks.
        initialSourceId: HomeCataloguePrefs.sourceIdFor(mode),
        onSourceSelected: (sourceId) {
          _sourceCatalogueSourceId = sourceId;
          if (HomeCataloguePrefs.sourceIdFor(mode) == null) {
            unawaited(HomeCataloguePrefs.setSourceIdFor(mode, sourceId));
          }
        },
        onSectionsChanged: _setSourceCatalogueSections,
        sectionBuilder: (section) =>
            _sectionRow(section, sourceCatalogue: true),
        showSourcePicker: false,
        mode: mode,
      ),
    );
  }

  /// "See all" on New Episodes: the same entries as a grid, keeping the count
  /// badge so the reason each one is here survives the jump.
  ///
  /// A fixed list, not a paginated one — this row is computed from the library
  /// already in hand, so there is no next page to ask anyone for.
  void _openNewEpisodes(List<TrackerListItem> items) {
    final waiting = {
      for (final e in items) e.item.id: releasedCount(e) - (e.progress ?? 0),
    };
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SeeAllScreen(
          title: context.l10n.homeRowNewEpisodes,
          items: [for (final e in items) e.item],
          onTap: _openTrackerItem,
          tagsFor: (item) => ['+${waiting[item.id] ?? 0}'],
        ),
      ),
    );
  }

  /// "See all" on a tracker row: that tracker's whole library, opened on the
  /// tab the row came from.
  ///
  /// Reuses [MyListScreen] rather than a thinner grid, the same way the lists
  /// hub does — statuses, custom lists, sort and filter all keep working, and
  /// a purpose-built screen would have quietly lost them.
  void _openTrackerList(String trackerName, WatchStatus status) {
    if (!sl.isRegistered<TrackerHub>()) return;
    Tracker? tracker;
    for (final t in sl<TrackerHub>().trackers) {
      if (t.displayName == trackerName) tracker = t;
    }
    if (tracker == null) return;
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => MyListScreen(
          initialTracker: tracker,
          // The row was built for the mode Home is in, so the library has to
          // open on the same kind rather than following the app afterwards.
          initialKind: sl<ContentModeCubit>().state,
          initialStatus: status,
        ),
      ),
    );
  }

  /// Open a tracker entry from the home rows. The stub carries no provider,
  /// but it carries the id the metadata catalogue is keyed by, so a tap opens
  /// its Detail page directly; an entry with no id falls back to a search for
  /// its own title — the same open path My List uses.
  void _openTrackerEntry(TrackerListItem entry) => _openTrackerItem(entry.item);

  /// The info sheet for a tracker row, the same one every other poster on Home
  /// opens on a long-press. Re-keyed first so the sheet can look the title up
  /// in the catalogue — a raw stub carries no resolvable url.
  void _showTrackerInfo(TrackerListItem entry) =>
      _showInfo(playableTrackerItem(entry.item) ?? entry.item);

  /// The same open, from a bare item — the See All grid hands back MediaItems.
  void _openTrackerItem(MediaItem item) {
    final playable = playableTrackerItem(item);
    if (playable != null) {
      _openDetail(playable);
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(initialQuery: item.title),
      ),
    );
  }

  /// Open the full history screen ("See all"). Lands on the tab matching the
  /// current content mode — the [ContentMode] enum is ordered anime/manga/novel,
  /// the same order as the History tabs — so reading modes open on Manga/Novel.
  void _openHistory() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            HistoryScreen(initialIndex: sl<ContentModeCubit>().state.index),
      ),
    ).then((_) {
      if (mounted) setState(() {});
    });
  }

  /// Open the full-grid "See All" view of a browse row.
  void _openSeeAll(HomeSection section, {bool sourceCatalogue = false}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SeeAllScreen(
          title: section.title,
          items: section.items,
          lazyFixedList: section.more == null && section.lazyFallback,
          onTap: sourceCatalogue ? _openSourceCatalogueDetail : _openDetail,
          onLongPress: sourceCatalogue ? _showSourceCatalogueInfo : _showInfo,
          // Only paginable rows carry a `more` descriptor; everything else
          // stays a fixed list. Pagination isn't part of CatalogueRepository,
          // so go to whichever repository owns the row: the metadata providers
          // stamp the Z Mode source id, everything else is a real source.
          onLoadMore: section.more == null
              ? null
              // Compare the source id, NOT ZmodeIds.isZ — that tests a zm://
              // URL, and a sourceId is never one, so every metadata row would
              // have been sent to the source repository instead.
              : (page) => section.more!.sourceId == ZmodeIds.sourceId
                    ? sl<MetadataRepository>().browseMore(section.more!, page)
                    : sl<SourceRepository>().browseMore(section.more!, page),
        ),
      ),
    ).then((_) {
      if (mounted) setState(() {});
    });
  }

  /// Shown at the top of Home when the session lapsed — cloud sync is silently
  /// off until the user reconnects. Tapping re-authenticates in place (no logout
  /// / no wipe) and then refreshes Home to surface the freshly-synced rows.
  Widget _reconnectBanner() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Material(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () async {
            final ok = await showReconnectDialog(context) ?? false;
            if (ok && mounted) context.read<HomeCubit>().load();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Icon(
                  Icons.sync_problem_rounded,
                  color: AppColors.accent,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(context.l10n.reconnectToSync, style: AppText.body),
                      Text(
                        'Your session expired — tap to sign in and sync your library.',
                        style: AppText.caption,
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (sl<AppMode>().isTv) return const HomeScreenTv();
    // Local Continue Watching/Reading stays visible signed out; cloud sync
    // still needs an account.
    final authState = context.watch<AuthCubit>().state;
    final loggedIn = authState.isLoggedIn;
    // Session lapsed (logged-in from cache only) → cloud sync is silently off.
    final needsReconnect = loggedIn && authState.needsReconnect;

    return BlocListener<ActiveSourceCubit, String>(
      listenWhen: (prev, curr) => prev != curr,
      listener: (context, _) {
        if (!mounted) return;
        _metaCache.clear();
        _heroPrewarmed = false;
        // reset:true clears the old source's rows so the switch is visible
        // immediately (skeletons), even if the new source's home is slow.
        context.read<HomeCubit>().load(reset: true);
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        // Extend content behind the status bar; the floating header handles
        // its own SafeArea(bottom: false).
        body: Stack(
          children: [
            // Adaptive colour: poster-tinted wash behind everything, only
            // while the setting is on (Theme & colour → Adaptive colour).
            if (ThemeController.adaptiveColour)
              PosterTintLayer(notifier: _heroTint),
            RefreshIndicator(
              color: AppColors.accent,
              onRefresh: () {
                // Pull-to-refresh is the user saying "try again", so it also
                // re-tests a session the startup check only assumed was dead
                // (the "Reconnect to sync" banner). force: it must not sit out
                // the cool-off when someone deliberately pulled.
                if (sl.isRegistered<AuthCubit>()) {
                  unawaited(sl<AuthCubit>().revalidateIfFlagged(force: true));
                }
                if (_sourceCatalogueSelected) {
                  return _sourceCatalogueController.refresh();
                }
                return context.read<HomeCubit>().load();
              },
              child: BlocBuilder<HomeCubit, HomeState>(
                builder: (context, state) {
                  final sections = state.sections ?? const <HomeSection>[];
                  // Which sections render as rows (the phone drops a
                  // non-repeating first section so the hero isn't duplicated
                  // right below itself) is decided by the cubit's merge now —
                  // providerRowSections in home_rows_composer.dart, moved
                  // verbatim from here. This build only branches on whether a
                  // load finished at all.
                  final showSkeletons = state.loading && sections.isEmpty;
                  // The load finished but the source returned no rows — almost
                  // always a dead/blocked site (or a search-only source). Show a
                  // clear message instead of a blank screen.
                  final loadedEmpty =
                      !state.loading &&
                      state.sections != null &&
                      state.sections!.isEmpty;
                  // Manga/novel with nothing installed: the mode-switch fallback
                  // sets a matching source when one exists, so a reading mode
                  // still on a non-matching (usually stale anime) active id means
                  // nothing's installed for it — show the install guide and drop
                  // the leaking anime rows/hero. Cheap DI-free prefix check, so
                  // it's safe to run every build (unlike categorizedSources()).
                  // Anime's own zero-source case (skipped setup) has no source to
                  // load and flows through `loadedEmpty` → HomeLoadedEmptyView.
                  // Z Mode manga/novel rows come from AniList, not an installed
                  // `mihon:`/`lnr:` source, so the active-source prefix check
                  // would wrongly call a fetch that just succeeded "no sources".
                  final activeId = context.read<ActiveSourceCubit>().state;
                  final noSourceForMode =
                      _sourceCatalogueSelected || ZModePrefs.enabled
                      ? false
                      : switch (sl<ContentModeCubit>().state) {
                          ContentMode.manga => !sourceIdMatchesContentMode(
                            activeId,
                            ContentMode.manga,
                          ),
                          ContentMode.novel => !sourceIdMatchesContentMode(
                            activeId,
                            ContentMode.novel,
                          ),
                          ContentMode.anime => false,
                        };
                  return NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      if (notification.depth == 0) {
                        _headerHide.onScroll(notification);
                      }
                      if (notification.depth == 0 &&
                          notification.metrics.axis == Axis.vertical) {
                        _syncHeroOnScreen(notification.metrics);
                        final next = notification.metrics.pixels.clamp(
                          0.0,
                          120.0,
                        );
                        if (next != _headerScrollOffset.value) {
                          _headerScrollOffset.value = next;
                        }
                      }
                      return _onPullNotification(notification);
                    },
                    // The page can also move without a scroll, when its rows
                    // change and it gets shorter.
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: (notification) {
                        if (notification.depth == 0) {
                          _syncHeroOnScreen(notification.metrics);
                        }
                        return false;
                      },
                      child: CustomScrollView(
                        slivers: [
                          // ── Hero + floating header (first sliver) ─────────────────
                          SliverToBoxAdapter(
                            child: Builder(
                              builder: (context) {
                                final heroItems = _sourceCatalogueSelected
                                    ? _sourceCatalogueHeroItems
                                    : state.heroItems;
                                final hasHero = heroItems.isNotEmpty;
                                if (hasHero) _prewarmHeroMeta(heroItems);
                                // No hero (loading / empty / no source): clear any
                                // wash left over from the last poster.
                                if (!hasHero || noSourceForMode) {
                                  _clearHeroTintSoon();
                                }

                                return HomeBannerHeader(
                                  pull: _pull,
                                  bannerStyle: BannerStyle.current,
                                  hasHero: hasHero && !noSourceForMode,
                                  loading:
                                      showSkeletons &&
                                      !noSourceForMode &&
                                      !_sourceCatalogueSelected,
                                  bannerBuilder: (bannerId) {
                                    final activeDockTab = widget.activeDockTab;
                                    return ListenableBuilder(
                                      listenable: Listenable.merge([
                                        activeDockTab,
                                        _heroOnScreen,
                                      ]),
                                      builder: (_, _) => _featuredBanner(
                                        bannerId,
                                        heroItems,
                                        _heroOnScreen.value &&
                                            (activeDockTab == null
                                                ? widget.isTabActive
                                                : activeDockTab.value ==
                                                      DockTab.home),
                                      ),
                                    );
                                  },
                                  headerBuilder: (edgeBanner) =>
                                      _buildHeader(edgeBanner: edgeBanner),
                                );
                              },
                            ),
                          ),

                          // ── Reconnect banner (session lapsed → sync is off) ───────
                          if (needsReconnect)
                            SliverToBoxAdapter(child: _reconnectBanner()),

                          // ── The arrangement ─────────────────────────────────────
                          // state.rows is the merged view of this load: the local
                          // Continue row, the tracker rows the user enabled, and the
                          // provider sections, in the saved order (Settings →
                          // Interface → Appearance → Home rows). ContinueSection renders wherever
                          // the layout puts it — the same widgets as before, just
                          // arranged. Before the first merge lands (rows null), the
                          // ContinueSection keeps its old spot above the skeletons
                          // so the loading screen is exactly today's.
                          if (state.rows case final rows?)
                            if (_sourceCatalogueSelected)
                              ..._sourceCatalogueHomeSlivers(rows)
                            else
                              ...homeRowsSlivers(
                                rows,
                                rowBuilder: _homeRowContent,
                                continueBuilder: () => _homeRowSliver(
                                  const LocalContinueHomeRow(),
                                ),
                              )
                          else ...[
                            ContinueSection(
                              onResume: _resumeFromCard,
                              opening: _openingContinue,
                              onLongPress: _showContinueInfo,
                              onSeeAll: _openHistory,
                              onResumeReading: _resumeReading,
                              onLongPressReading: _showContinueReadingInfo,
                              exitingIds: {
                                ..._exitingWatch.keys,
                                ..._exitingReading.keys,
                              },
                              ghostWatch: _exitingWatch.values.toList(),
                              ghostReading: _exitingReading.values.toList(),
                              hiddenIds: _goneContinue,
                              pendingIds: _pendingContinue.keys.toSet(),
                              onExited: _commitContinueExit,
                            ),
                            if (_sourceCatalogueSelected)
                              _sourceCatalogueHomeSliver(),
                          ],

                          // ── Skeletons while the first load runs / empty states ───
                          // The provider rows themselves are part of state.rows
                          // above; this branch only owns the loading placeholders
                          // and the "nothing came back" views.
                          if (!_sourceCatalogueSelected &&
                              showSkeletons &&
                              !noSourceForMode)
                            ...List.generate(
                              3,
                              (_) => const SliverToBoxAdapter(
                                child: RowSkeleton(),
                              ),
                            )
                          else if (!_sourceCatalogueSelected &&
                              (noSourceForMode || loadedEmpty))
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: HomeLoadedEmptyView(
                                offline: state.offline,
                                mode: sl<ContentModeCubit>().state,
                                // Name whatever ACTUALLY answered: in Z Mode the
                                // rows come from AniList/MAL/TMDB/Simkl, not the
                                // active source, so blaming the source was simply
                                // pointing at the wrong thing. The router hands
                                // back the right name in either mode.
                                sourceName: _repo.displayName(_repo.sourceId),
                                // A metadata catalogue, not an installed source —
                                // the "switch source at the top" advice does not
                                // apply to it.
                                isMetadataProvider:
                                    _repo.sourceId == ZmodeIds.sourceId,
                                rateLimitedSeconds: state.rateLimitedSeconds,
                                onRetry: () =>
                                    context.read<HomeCubit>().load(reset: true),
                                // No-source guide points at the Providers hub (all
                                // ecosystems); the source-returned-nothing case
                                // (_SourceUnavailable) keeps its retry.
                                onInstallSources: () =>
                                    Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) =>
                                            const ProvidersHubScreen(),
                                      ),
                                    ),
                                // Cloudflare-blocked source: solve, then reload after
                                // the user closes the WebView.
                                cloudflareUrl: state.cloudflareUrl,
                                onSolveCloudflare: state.cloudflareUrl == null
                                    ? null
                                    : () async {
                                        final solve =
                                            _repo.sourceId.startsWith('mg:')
                                            ? MangayomiCloudflare.solve
                                            : MihonExtensionService
                                                  .solveCloudflare;
                                        await solve(state.cloudflareUrl!);
                                        if (context.mounted) {
                                          context.read<HomeCubit>().load(
                                            reset: true,
                                          );
                                        }
                                      },
                              ),
                            ),

                          // ── Bottom padding ────────────────────────────────────────
                          // Clear the floating dock, which overlays content (the
                          // shell's extendBody reserves it no space of its own).
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: MediaQuery.paddingOf(context).bottom,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: FloatingGlassHideOnScroll(
                hide: _headerHide.hidden,
                child: Stack(
                  children: [
                    ValueListenableBuilder<double>(
                      valueListenable: _headerScrollOffset,
                      builder: (context, offset, _) => FloatingGlassTopScrim(
                        scrollProgress: (offset / 48.0).clamp(0.0, 1.0),
                      ),
                    ),
                    ValueListenableBuilder<double>(
                      valueListenable: _headerScrollOffset,
                      builder: (context, offset, _) {
                        final progress = (offset / 48.0).clamp(0.0, 1.0);
                        return FloatingGlassHeaderBar(
                          scrollProgress: progress,
                          leading: FloatingGlassCircleButton(
                            tooltip: 'Zangetsu',
                            scrollProgress: progress,
                            onPressed: () => _openHomeCataloguePicker(),
                            child: ClipOval(
                              child: Image.asset(
                                'assets/icon/logo_mark.png',
                                width: 31,
                                height: 31,
                                fit: BoxFit.contain,
                              ),
                            ),
                          ),
                          actions: [
                            HomeDownloadsAction(scrollProgress: progress),
                            _notificationBell(
                              context,
                              scrollProgress: progress,
                            ),
                            HomeSearchAction(
                              scrollProgress: progress,
                              fixedSourceId: _sourceCatalogueSelected
                                  ? _sourceCatalogueSourceId
                                  : null,
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Header download shortcut → [DownloadsScreen]. Hidden while Downloads is
/// a dock tab, so the bar and the header never offer it twice — same rule
/// as [HomeSearchAction].
class HomeDownloadsAction extends StatelessWidget {
  const HomeDownloadsAction({super.key, this.scrollProgress = 0.0});

  final double scrollProgress;

  @override
  Widget build(BuildContext context) {
    // Bare NavPrefs reads no Hive box and returns the default dock (no
    // Downloads) — the same guard the shell uses for widget tests.
    final prefs = sl.isRegistered<NavPrefs>() ? sl<NavPrefs>() : NavPrefs();
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) => prefs.tabs.contains(DockTab.downloads)
          ? const SizedBox.shrink()
          : FloatingGlassClusterAction(
              icon: Icons.download_rounded,
              iconSize: 21,
              tooltip: context.l10n.downloads,
              scrollProgress: scrollProgress,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const DownloadsScreen(),
                ),
              ),
            ),
    );
  }
}

/// Opens [SearchScreen] — the Home header way in. Hidden while Search is a
/// dock tab, so the bar and the header never offer it twice. Normally Search
/// follows Z Mode; Home passes [fixedSourceId] when its Source Catalogue is
/// selected so the query stays on that source.
class HomeSearchAction extends StatelessWidget {
  const HomeSearchAction({
    super.key,
    this.fixedSourceId,
    this.scrollProgress = 0.0,
  });

  final String? fixedSourceId;
  final double scrollProgress;

  @override
  Widget build(BuildContext context) {
    // Bare NavPrefs reads no Hive box and returns the default dock (no
    // Search) — the same guard the shell uses for widget tests.
    final prefs = sl.isRegistered<NavPrefs>() ? sl<NavPrefs>() : NavPrefs();
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) => prefs.tabs.contains(DockTab.search)
          ? const SizedBox.shrink()
          : FloatingGlassClusterAction(
              icon: Icons.search_rounded,
              iconSize: 21,
              tooltip: context.l10n.search,
              scrollProgress: scrollProgress,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SearchScreen(fixedSourceId: fixedSourceId),
                ),
              ),
            ),
    );
  }
}

/// The header's source switcher. Hidden while Z Mode is on — the active
/// source doesn't affect anything on screen there (Home is metadata-driven)
/// and the control would be misleading. Shown with Z Mode off, where Home is
/// source-driven and this is how you change which one.
///
/// Reactive to [ZModePrefs.revision] (a [ValueListenableBuilder], not a
/// listener on [_HomeViewState]) so flipping the toggle updates this
/// immediately without needing the rest of Home to rebuild.
///
/// Extracted as its own widget — rather than inlined in [_HomeViewState]'s
/// build — so this is testable without pumping the real [HomeScreen], whose
/// `initState` fires a real network call.
class HomeSourceSwitcherSlot extends StatelessWidget {
  const HomeSourceSwitcherSlot({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ZModePrefs.revision,
      builder: (context, _, _) => !ZModePrefs.enabled
          ? BlocBuilder<ActiveSourceCubit, String>(
              builder: (context, id) => SourceSwitcher(
                currentId: id,
                onChanged: (newId) =>
                    context.read<ActiveSourceCubit>().setSource(newId),
                trailingBuilder: (sourceId) => SourcePickerRowActions(
                  sourceId: sourceId,
                  onCloudflareSolved: (solvedId) async {
                    if (!context.mounted ||
                        context.read<ActiveSourceCubit>().state != solvedId) {
                      return;
                    }
                    await context.read<HomeCubit>().load(reset: true);
                  },
                ),
                onInstallSources: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const ZangetsuSourcesScreen(openToRepos: true),
                  ),
                ),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}

/// Home's "provider returned no sections" branch. A reading mode with
/// literally nothing installed for it gets a message that says so, with an
/// action into the install flow — today's [_SourceUnavailable] ("couldn't
/// load, try again") is flat wrong there, since nothing failed, there's just
/// nothing set up. Anime mode (and a reading mode whose installed source
/// failed to load) keeps [_SourceUnavailable] exactly as before.
///
/// Extracted as its own widget — rather than inlined in [_HomeViewState]'s
/// build — so this decision is testable without pumping the real
/// [HomeScreen], whose `initState` fires a real network call.
class HomeLoadedEmptyView extends StatelessWidget {
  const HomeLoadedEmptyView({
    super.key,
    required this.mode,
    required this.sourceName,
    required this.onRetry,
    required this.onInstallSources,
    this.cloudflareUrl,
    this.onSolveCloudflare,
    this.cloudflareUnsupported = false,
    this.offline = false,
    this.isMetadataProvider = false,
    this.rateLimitedSeconds,
  });

  final ContentMode mode;
  final String sourceName;

  /// Whether [sourceName] is a metadata catalogue (AniList, TMDB…) rather than
  /// an installed source. They fail the same way but the remedy differs, and
  /// telling someone to "switch source at the top" when the catalogue is down
  /// points at a control that has nothing to do with it.
  final bool isMetadataProvider;

  /// Seconds until it will answer again, when the failure was a rate limit.
  final int? rateLimitedSeconds;
  final VoidCallback onRetry;

  /// Nothing reached the network. Takes priority over the no-sources guide:
  /// offering to install extensions is useless advice when the problem is the
  /// connection, and it is the wrong thing to blame.
  final bool offline;
  final VoidCallback onInstallSources;

  /// Non-null when the active source is blocked by a Cloudflare challenge;
  /// [onSolveCloudflare] opens the visible solve WebView and reloads after.
  final String? cloudflareUrl;
  final Future<void> Function()? onSolveCloudflare;
  final bool cloudflareUnsupported;

  @override
  Widget build(BuildContext context) {
    // A Cloudflare block takes priority over the no-sources guide: the source
    // IS installed, it's just gated behind a challenge the user can solve.
    if (cloudflareUrl != null &&
        (onSolveCloudflare != null || cloudflareUnsupported)) {
      return _SourceUnavailable(
        sourceName: sourceName,
        onRetry: onRetry,
        onSolveCloudflare: onSolveCloudflare,
        cloudflareUnsupported: cloudflareUnsupported,
      );
    }
    if (offline) {
      return _SourceUnavailable(
        sourceName: sourceName,
        onRetry: onRetry,
        offline: true,
      );
    }
    // Metadata catalogue (Z Mode) browses AniList/TMDB/MAL — installed
    // streaming extensions are only needed at play time, so an empty home
    // here means the catalogue fetch failed, not "nothing installed". His
    // guard, kept on top of this screen.
    if (!ZModePrefs.enabled && !hasSourcesFor(mode)) {
      return _NoSourcesGuide(mode: mode, onBrowse: onInstallSources);
    }
    return _SourceUnavailable(
      sourceName: sourceName,
      onRetry: onRetry,
      offline: offline,
      isMetadataProvider: isMetadataProvider,
      rateLimitedSeconds: rateLimitedSeconds,
    );
  }
}

/// Friendly "nothing installed for this mode yet" state — a mode-aware icon in
/// a soft accent circle, a warm one-liner, and a single rounded button into
/// Providers. Replaces the bare [EmptyState] so an empty manga/novel/streaming
/// home reads as "let's set this up" rather than an error.
class _NoSourcesGuide extends StatelessWidget {
  const _NoSourcesGuide({required this.mode, required this.onBrowse});

  final ContentMode mode;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    final label = mode.label; // Streaming / Manga / Novel
    final (icon, noun) = switch (mode) {
      ContentMode.anime => (Icons.live_tv_rounded, 'shows'),
      ContentMode.manga => (Icons.auto_stories_rounded, 'manga'),
      ContentMode.novel => (Icons.menu_book_rounded, 'novels'),
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(40, 24, 40, 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 104,
              height: 104,
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 46, color: AppColors.accent),
            ),
            const SizedBox(height: 22),
            Text(
              'No $label sources yet',
              textAlign: TextAlign.center,
              style: AppText.headline.copyWith(fontSize: 20),
            ),
            const SizedBox(height: 10),
            Text(
              'Add a source from Providers and your $noun will show up here.',
              textAlign: TextAlign.center,
              style: AppText.body.copyWith(
                color: AppColors.textSecondary,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 26),
            FilledButton.icon(
              onPressed: onBrowse,
              icon: const Icon(Icons.add_rounded, size: 20),
              label: Text(context.l10n.browseSources),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 26,
                  vertical: 13,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
                textStyle: AppText.button.copyWith(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown on Home when the active source finished loading but returned no rows —
/// typically a dead/blocked site. Offers a retry and points to the source
/// switcher. Continue Watching (app-side) still renders above this.
class _SourceUnavailable extends StatelessWidget {
  const _SourceUnavailable({
    required this.sourceName,
    required this.onRetry,
    this.onSolveCloudflare,
    this.cloudflareUnsupported = false,
    this.offline = false,
    this.isMetadataProvider = false,
    this.rateLimitedSeconds,
  });

  final String sourceName;
  final VoidCallback onRetry;

  /// See [HomeLoadedEmptyView.isMetadataProvider].
  final bool isMetadataProvider;

  /// See [HomeLoadedEmptyView.rateLimitedSeconds].
  final int? rateLimitedSeconds;

  /// The request never left the device. Says so instead of blaming the source
  /// — telling someone in a tunnel that their extension is down is how people
  /// end up reinstalling working extensions.
  final bool offline;

  /// When set, this is a Cloudflare block (not a generic outage): show a shield
  /// + a primary "Solve Cloudflare" action that opens the visible solve WebView.
  final Future<void> Function()? onSolveCloudflare;
  final bool cloudflareUnsupported;

  static const Color _cloudflareOrange = Color(0xFFF48120);

  @override
  Widget build(BuildContext context) {
    final isCloudflare = onSolveCloudflare != null || cloudflareUnsupported;
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 40, 36, 56),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              color: isCloudflare
                  ? _cloudflareOrange.withValues(alpha: 0.14)
                  : AppColors.surface,
              shape: BoxShape.circle,
            ),
            child: Icon(
              isCloudflare
                  ? Icons.shield_rounded
                  : offline
                  ? Icons.wifi_off_rounded
                  : Icons.cloud_off_rounded,
              size: 40,
              color: isCloudflare ? _cloudflareOrange : AppColors.textTertiary,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            isCloudflare
                ? '$sourceName is protected by Cloudflare'
                : offline
                ? context.l10n.offlineTitle
                : rateLimitedSeconds != null
                ? context.l10n.providerNeedsBreather(sourceName)
                : isMetadataProvider
                ? context.l10n.providerHavingAMoment(sourceName)
                : context.l10n.sourceNotAnswering(sourceName),
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            isCloudflare
                ? cloudflareUnsupported
                      ? 'Cloudflare verification for Mangayomi sources is not '
                            'available on iOS yet. Unprotected sources still work.'
                      : 'Complete the Cloudflare check once and this source will '
                            'load normally from then on.'
                : offline
                ? "Nothing could reach the network. Check your connection "
                      "and try again — $sourceName is probably fine."
                : rateLimitedSeconds != null
                ? context.l10n.providerNeedsBreatherBody(rateLimitedSeconds!)
                : isMetadataProvider
                ? context.l10n.providerHavingAMomentBody
                : context.l10n.sourceNotAnsweringBody,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 14,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 24),
          if (isCloudflare) ...[
            if (!cloudflareUnsupported) ...[
              ElevatedButton.icon(
                onPressed: () => onSolveCloudflare!(),
                icon: const Icon(Icons.shield_rounded, size: 20),
                label: Text(context.l10n.solveCloudflare),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _cloudflareOrange,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 30,
                    vertical: 13,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(26),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(context.l10n.retry),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.textSecondary,
                ),
              ),
            ],
          ] else
            ElevatedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 20),
              label: Text(context.l10n.retry),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(
                  horizontal: 30,
                  vertical: 13,
                ),
                textStyle: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(26),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The reader `_resumeReading` pushes for a resumed
/// [ReadEntry]: [MangaReaderScreen] for [ProviderType.manga], otherwise
/// [NovelReaderScreen] (novel, and [ReadEntry.type]'s legacy-row default).
/// Pulled out as a plain top-level function so the routing decision is
/// testable without pumping the whole [HomeScreen] (whose initState makes a
/// real update-check network call and opens community/announcement Hive
/// boxes).
Widget readerFor(ReadEntry e, Episode chapter) {
  if (e.type == ProviderType.manga) {
    return MangaReaderScreen(
      sourceId: e.sourceId,
      showId: e.showId,
      showUrl: e.detailUrl,
      showTitle: e.title,
      cover: e.cover,
      chapters: [chapter],
      startIndex: 0,
      resolveChapters: true,
      malId: e.commentMalId,
    );
  }
  return NovelReaderScreen(
    sourceId: e.sourceId,
    showId: e.showId,
    showUrl: e.detailUrl,
    showTitle: e.title,
    cover: e.cover,
    chapters: [chapter],
    startIndex: 0,
    resolveChapters: true,
    malId: e.commentMalId,
  );
}

/// The "nothing is being recorded" badge, shown only while incognito is on.
///
/// Accent-tinted, not grey. It marks an ACTIVE mode, and in this app's colour
/// language grey-on-grey is what a disabled control looks like — the opposite
/// of what this means. It also has to hold its own beside the wordmark and
/// four actions, which a low-contrast pill wedged against the logo did not.
///
/// Tap anywhere on it to leave incognito.
class _IncognitoChip extends StatelessWidget {
  const _IncognitoChip();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: IncognitoMode.notifier,
    builder: (context, on, _) {
      if (!on) return const SizedBox.shrink();
      final l10n = context.l10n;
      return Padding(
        // Its own breathing room. The old chip carried a right margin only, so
        // it sat flush against the wordmark.
        padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
        child: Tooltip(
          message: l10n.incognitoMode,
          child: GestureDetector(
            onTap: () => IncognitoMode.set(false),
            behavior: HitTestBehavior.opaque,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.accentSoft,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: AppColors.accent.withValues(alpha: 0.35),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.visibility_off_rounded,
                      size: 14,
                      color: AppColors.accent,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      l10n.incognito,
                      style: TextStyle(
                        fontFamily: AppText.fontFamily,
                        fontFamilyFallback: AppText.fontFamilyFallback,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                        color: AppColors.accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
