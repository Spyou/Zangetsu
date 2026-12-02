part of 'detail_screen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// DetailScreenTv — two-pane landscape Detail for Android TV / large screens.
//
// Left pane  (fixed 300 px): poster + title + meta + focusable action buttons.
// Right pane (Expanded):     D-pad-navigable tab bar + tab content.
//
// Rendered in place of [_DetailView] when [AppMode.isTv] is true (gated at the
// top of [_DetailViewState.build]). Reads [DetailCubit] from context — the same
// [BlocProvider] created by [DetailScreen.build] covers both paths; no second
// cubit is created.
//
// Focus architecture (mirrors root_shell_tv.dart):
//   [_leftScope]  — wraps the left action column.
//   [_rightScope] — wraps the right tabs + content area.
//   arrowRight from left  → hand focus to the last-focused right child (or first
//                           traversable right descendant on first entry).
//   arrowLeft  from right → try intra-right traversal first; only cross over to
//                           the left pane when already at the left edge.
// ─────────────────────────────────────────────────────────────────────────────

class DetailScreenTv extends StatefulWidget {
  const DetailScreenTv({super.key, required this.item, this.onPrefetchEpisode});
  final MediaItem item;
  final ValueChanged<String>? onPrefetchEpisode;

  @override
  State<DetailScreenTv> createState() => _DetailScreenTvState();
}

class _DetailScreenTvState extends State<DetailScreenTv> {
  int _tab = 0;
  List<String> _tabLabels(BuildContext context) {
    final l = context.l10n;
    return [l.episodes, l.cast, l.relations, l.details];
  }

  // Episode search. The query is typed in a DIALOG (opened from the left-pane
  // button) rather than an inline TextField: a focused TextField eats the
  // D-pad arrows for cursor movement, so an inline field TRAPS focus — the
  // tester literally needed a mouse to escape it. A dialog auto-opens the
  // leanback keyboard, applies on Done/submit, and hands focus back cleanly.
  String _epQuery = '';

  // Filler episode numbers (from Tenrai by MAL id), for the "FILLER" badge —
  // mirrors phone [_DetailViewState._fillerEps].
  Set<int> _fillerEps = const {};
  int? _fillerForMal;
  void _ensureFiller(int? malId) {
    if (malId == _fillerForMal) return;
    _fillerForMal = malId;
    _fillerEps = malId == null
        ? const {}
        : FillerService.instance.peekCache(malId) ?? const {};
    if (malId == null) return;
    FillerService.instance.fillerEpisodes(malId).then((s) {
      if (mounted && _fillerForMal == malId && s.isNotEmpty) {
        setState(() => _fillerEps = s);
      }
    });
  }

  Future<void> _openEpisodeSearch() async {
    final ctrl = TextEditingController(text: _epQuery);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(ctx.l10n.searchEpisodes),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: AppText.body,
          cursorColor: AppColors.accent,
          decoration: InputDecoration(
            hintText: ctx.l10n.titleOrEpisodeNumber,
            hintStyle: AppText.body.copyWith(color: AppColors.textSecondary),
          ),
          onSubmitted: (q) => Navigator.pop(ctx, q),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, ''),
            child: Text(ctx.l10n.clear),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            style: TextButton.styleFrom(foregroundColor: AppColors.accent),
            child: Text(ctx.l10n.search),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || !mounted) return; // dismissed — keep current query
    setState(() {
      _epQuery = result.trim();
      _tab = 0; // searching implies the Episodes tab
    });
  }

  // ── My List / status ──────────────────────────────────────────────────────
  final MyListStore _myList = sl<MyListStore>();
  final ListStatusStore _listStatus = sl<ListStatusStore>();
  late WatchStatus? _status;
  late bool _inMyList;

  // ── Left ↔ Right focus bridge ─────────────────────────────────────────────
  final FocusScopeNode _leftScope = FocusScopeNode(
    debugLabel: 'tv-detail-left',
  );
  final FocusScopeNode _rightScope = FocusScopeNode(
    debugLabel: 'tv-detail-right',
  );

  /// Swallows remote Back KeyUp so it cannot land on Home and re-open this
  /// title (same leak class as [TvExoPlayerScreen]'s deferred back handling).
  bool _backKeyConsumed = false;

  KeyEventResult _onRootBackKey(FocusNode _, KeyEvent event) {
    final k = event.logicalKey;
    if (k != LogicalKeyboardKey.goBack && k != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      _backKeyConsumed = false;
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      if (!_backKeyConsumed) {
        _backKeyConsumed = true;
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.handled;
  }

  @override
  void initState() {
    super.initState();
    _status = _listStatus.statusOf(widget.item);
    _inMyList = _status != null || _myList.contains(widget.item);
    if (sl.isRegistered<DiscordRpc>()) {
      sl<DiscordRpc>().setBrowsing(
        title: widget.item.title,
        posterUrl: widget.item.cover,
      );
    }
  }

  @override
  void dispose() {
    if (sl.isRegistered<DiscordRpc>()) sl<DiscordRpc>().setBrowsing();
    _leftScope.dispose();
    _rightScope.dispose();
    super.dispose();
  }

  // D-pad RIGHT from the left pane → move into the right pane.
  KeyEventResult _onLeftKey(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowRight) {
      final last = _rightScope.focusedChild;
      if (last != null) {
        last.requestFocus();
      } else {
        _rightScope.traversalDescendants
            .where((n) => n.canRequestFocus)
            .firstOrNull
            ?.requestFocus();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // D-pad LEFT from the right pane: try intra-pane traversal first; only
  // cross to the left pane when already at the left edge.
  KeyEventResult _onRightKey(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      final moved =
          FocusManager.instance.primaryFocus?.focusInDirection(
            TraversalDirection.left,
          ) ??
          false;
      if (!moved) _leftScope.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ── Resume index (identical to _DetailViewState._resumeIndex) ─────────────
  int _resumeIndex(List<Episode> eps) {
    final store = sl<ResumeStore>();
    int? highestMarked;
    for (int j = 0; j < eps.length; j++) {
      final mark = store.get(widget.item.sourceId, widget.item.url, eps[j].id);
      if (mark != null) highestMarked = j;
    }
    if (highestMarked == null) return 0;
    final mark = store.get(
      widget.item.sourceId,
      widget.item.url,
      eps[highestMarked].id,
    )!;
    if (!mark.finished) return highestMarked;
    if (highestMarked + 1 < eps.length) return highestMarked + 1;
    return highestMarked;
  }

  /// Resume target for Play (mirrors _DetailViewState._resumeTarget): local
  /// playback first, else the connected tracker's watched count (single-season).
  ({int index, bool hasResume}) _resumeTarget(List<Episode> eps) {
    if (eps.isEmpty) return (index: 0, hasResume: false);
    final store = sl<ResumeStore>();
    final hasLocal = eps.any(
      (e) => store.get(widget.item.sourceId, widget.item.url, e.id) != null,
    );
    if (hasLocal) return (index: _resumeIndex(eps), hasResume: true);
    final p = _trackerProgress;
    if (p != null && p > 0 && seasonsOf(eps).length <= 1) {
      for (var j = 0; j < eps.length; j++) {
        final n = eps[j].number?.toInt();
        if (n != null && n > p) return (index: j, hasResume: true);
      }
    }
    return (index: 0, hasResume: false);
  }

  bool _stremioSheetOpen = false;

  /// Pick a link, then check that the episode and addon are still valid.
  Future<VideoSource?> _pickStremioSource(
    List<Episode> episodes,
    int index,
    MediaDetail detail,
  ) async {
    if (_stremioSheetOpen ||
        index < 0 ||
        index >= episodes.length ||
        !StremioRef.isRef(episodes[index].url)) {
      return null;
    }
    final ref = StremioRef.parse(episodes[index].url);
    final manager = sl<StremioManager>();
    final revision = manager.byId(ref.installationId)?.revision;
    if (!manager.canOpen(ref)) {
      showAppToast(context, 'This addon is no longer installed');
      return null;
    }
    _stremioSheetOpen = true;
    try {
      final title = episodes[index].title.isEmpty
          ? detail.title
          : '${detail.title} · ${episodes[index].title}';
      final picked = await showStremioEpisodeLinksSheet(
        context,
        manager: manager,
        ref: ref,
        title: title,
        bannerUrl: detail.banner ?? detail.cover,
        bannerHeaders: detail.coverHeaders,
      );
      if (!mounted || picked == null) return null;
      if (!manager.canOpen(ref, revision: revision)) {
        showAppToast(context, 'Addon changed — pick the link again');
        return null;
      }
      if (index >= episodes.length ||
          StremioRef.parse(episodes[index].url) != ref) {
        showAppToast(context, 'Episode changed — pick the link again');
        return null;
      }
      return picked;
    } catch (_) {
      if (mounted) showAppToast(context, 'Could not open Stremio links');
      return null;
    } finally {
      _stremioSheetOpen = false;
    }
  }

  // ── Player launch (mirrors _DetailViewState._openPlayer exactly) ──────────
  Future<void> _openPlayer(
    List<Episode> episodes,
    int index,
    MediaDetail detail,
    String category,
  ) async {
    // Same as the phone screen: a finished download plays from disk first.
    if (index >= 0 && index < episodes.length) {
      final ep = episodes[index];
      final dl = await sl<DownloadManager>().finishedForEpisode(
        sourceId: widget.item.sourceId,
        showId: widget.item.id,
        episodeId: ep.id,
        episodeUrl: ep.url,
        malId: detail.malId ?? widget.item.malId,
        episodeNumber: ep.number,
      );
      if (dl != null) {
        if (!mounted) return;
        await launchDownloadedEpisode(
          context,
          dl,
          episodes: episodes,
          startIndex: index,
          fallbackResolveSources: (url) => sl<CatalogueRepository>().sources(
            url,
            sourceId: widget.item.sourceId,
            fast: true,
          ),
        );
        return;
      }
    }
    if (!mounted) return;
    VideoSource? seed;
    if (usesStremioLinks(widget.item.sourceId)) {
      seed = await _pickStremioSource(episodes, index, detail);
      if (!mounted || seed == null) return;
    }
    // Same as the phone screen: name the source that stops short of this
    // episode and let the viewer choose the sweep rather than imposing it
    // (see [Episode.unavailable]). Re-applied on top of the TV rewrite.
    if (index >= 0 && index < episodes.length && !episodes[index].available) {
      final sweep = await showEpisodeUnavailable(context, episodes[index]);
      if (!sweep || !mounted) return;
    }
    final available = <String>[
      if ((detail.subCount ?? 0) > 0) 'sub',
      if ((detail.dubCount ?? 0) > 0) 'dub',
    ];
    final availableCategories = available.isEmpty ? [category] : available;
    final preferred =
        sl<TitlePrefsStore>().category(widget.item.sourceId, widget.item.url) ??
        sl<PlaybackPrefs>().defaultCategory;
    final launchCategory =
        !showSubDubFor(detail) && availableCategories.contains(preferred)
        ? preferred
        : category;
    resolveSources(String u) {
      final picked = seed;
      if (picked != null && u == episodes[index].url) {
        seed = null;
        return Future.value([picked]);
      }
      return sl<CatalogueRepository>().sources(
        u,
        sourceId: widget.item.sourceId,
        fast: true,
      );
    }

    await launchTvPlayback(
      context: context,
      sourceId: widget.item.sourceId,
      episodes: episodes,
      startIndex: index,
      resume: sl<ResumeStore>(),
      resolveSources: resolveSources,
      pollSources: (url) async =>
          (await sl<CatalogueRepository>().polledSources(
            url,
            sourceId: widget.item.sourceId,
          )).sources,
      showUrl: widget.item.url,
      showTitle: detail.title,
      cover: detail.cover ?? widget.item.cover,
      coverHeaders: detail.coverHeaders ?? widget.item.coverHeaders,
      loadingArtwork: detail.banner ?? widget.item.banner,
      category: launchCategory,
      availableCategories: availableCategories,
      malId: detail.malId ?? widget.item.malId,
      scrobbleTitle: detail.type == ProviderType.anime ? detail.title : null,
      tmdbId: detail.tmdbId ?? widget.item.tmdbId,
      tmdbIsTv: detail.tmdbIsTv,
      imdbId: detail.imdbId ?? widget.item.imdbId,
      listItem: widget.item,
      synopsis: detail.description,
      year: detail.year,
      cast: detail.cast,
    );
  }

  Future<void> _openListSheet(MediaDetail detail) async {
    await showListStatusSheet(
      context,
      item: widget.item,
      malId: detail.malId ?? widget.item.malId,
      tmdbId: detail.tmdbId ?? widget.item.tmdbId,
      tmdbIsTv: detail.tmdbIsTv,
      imdbId: detail.imdbId ?? widget.item.imdbId,
      onChanged: () {
        if (!mounted) return;
        setState(() {
          _status = _listStatus.statusOf(widget.item);
          _inMyList = _status != null || _myList.contains(widget.item);
        });
      },
    );
  }

  // Tracker-driven episode grey-out (mirrors the phone view).
  int? _trackerProgress;
  bool _trackerFetchStarted = false;

  /// Whether any connected tracker has this title on a list — drives the
  /// Tracking action's icon. Mirrors the phone view.
  bool _tracked = false;

  void _maybeFetchTrackerProgress(MediaDetail detail) {
    if (_trackerFetchStarted) return;
    _trackerFetchStarted = true;
    final hub = sl<TrackerHub>();
    if (!hub.anyConnected) return;
    final isAnime = detail.type == ProviderType.anime;
    final pins = sl<TrackerBindingStore>().get(
      TrackerBindingStore.keyOf(widget.item.sourceId, widget.item.url),
    );
    hub
        .fetchEntry(
          malId: detail.malId ?? widget.item.malId,
          title: isAnime ? detail.title : null,
          tmdbId: detail.tmdbId ?? widget.item.tmdbId,
          tmdbIsTv: detail.tmdbIsTv,
          imdbId: detail.imdbId ?? widget.item.imdbId,
          pinnedIds: pins.isEmpty ? null : pins,
        )
        .then((e) {
          if (!mounted) return;
          final p = e?.progress;
          setState(() {
            _tracked = e?.onList ?? false;
            if (p != null && p > 0) _trackerProgress = p;
          });
        });
  }

  /// Whether the Tracking action should show — same rule as the phone view: a
  /// tracker is connected AND it can track this title (anime always; movies/TV
  /// only via Simkl with a tmdb/imdb id).
  bool _trackingAvailable(MediaDetail detail) {
    final hub = sl<TrackerHub>();
    if (!hub.anyConnected) return false;
    if (detail.type == ProviderType.anime) return true;
    final simklOn = hub.connected.any((t) => t.displayName == 'Simkl');
    final hasId =
        (detail.tmdbId ?? widget.item.tmdbId) != null ||
        ((detail.imdbId ?? widget.item.imdbId)?.isNotEmpty ?? false);
    return simklOn && hasId;
  }

  /// Open the tracker sync sheet (status / score / episode progress) on TV.
  Future<void> _openTrackingSheet(MediaDetail detail) async {
    final applied = await showTrackerSyncSheet(
      context,
      title: detail.title,
      isAnime: detail.type == ProviderType.anime,
      malId: detail.malId ?? widget.item.malId,
      tmdbId: detail.tmdbId ?? widget.item.tmdbId,
      tmdbIsTv: detail.tmdbIsTv,
      imdbId: detail.imdbId ?? widget.item.imdbId,
      bindingKey: TrackerBindingStore.keyOf(
        widget.item.sourceId,
        widget.item.url,
      ),
    );
    if (applied != null && mounted && applied > (_trackerProgress ?? 0)) {
      setState(() => _trackerProgress = applied);
    }
    // Re-read: the sheet may have added or removed tracking, and a removal
    // applies nothing for [applied] to report.
    if (!mounted) return;
    _trackerFetchStarted = false;
    _maybeFetchTrackerProgress(detail);
  }

  Future<void> _openDownloadSheet({
    required MediaDetail detail,
    required String category,
    required Map<int, List<Episode>> episodesBySeason,
    required int initialSeason,
  }) async {
    if (!await ensureTvPlaybackSourcesOrPrompt(
      context,
      showUrl: widget.item.url,
    )) {
      return;
    }
    if (!mounted) return;
    final total = episodesBySeason.values.fold<int>(0, (a, b) => a + b.length);
    if (total == 0) {
      _snack(context.l10n.noEpisodesToDownload);
      return;
    }
    if (total == 1) {
      await _pickSourceAndDownload(
        episodesBySeason.values.first.first,
        detail,
        category,
      );
      return;
    }
    final availableCategories = <String>[
      if ((detail.subCount ?? 0) > 0) 'sub',
      if ((detail.dubCount ?? 0) > 0) 'dub',
    ];
    final res =
        await showModalBottomSheet<
          ({String quality, String category, List<Episode> episodes})
        >(
          context: context,
          backgroundColor: AppColors.surface,
          isScrollControlled: true,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          builder: (_) => _DownloadSheet(
            title: detail.title,
            episodesBySeason: episodesBySeason,
            initialSeason: initialSeason,
            initialCategory: category,
            availableCategories: availableCategories,
            coverUrl: detail.cover ?? widget.item.cover ?? '',
            coverHeaders: detail.coverHeaders ?? widget.item.coverHeaders,
            resolve: (ep) => sl<CatalogueRepository>().sources(
              ep.url,
              sourceId: widget.item.sourceId,
            ),
            resolveEpisodes: _episodesByCategory,
          ),
        );
    if (res == null || !mounted) return;
    _startDownload(detail, res.category, res.quality, res.episodes);
  }

  Future<Map<int, List<Episode>>> _episodesByCategory(String category) async {
    final d = await sl<CatalogueRepository>().detail(
      widget.item.url,
      category: category,
      sourceId: widget.item.sourceId,
    );
    final byS = <int, List<Episode>>{};
    for (final e in d.episodes) {
      (byS[seasonOf(e) ?? 1] ??= <Episode>[]).add(e);
    }
    if (byS.isEmpty) byS[1] = d.episodes;
    return byS;
  }

  Future<void> _pickSourceAndDownload(
    Episode ep,
    MediaDetail detail,
    String category,
  ) async {
    final item = widget.item;
    final res = await showModalBottomSheet<_SingleDownloadChoice>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _SourcePickerSheet(
        title: ep.title.trim().isNotEmpty ? ep.title : detail.title,
        category: category,
        episode: ep,
        availableCategories: [
          if ((detail.subCount ?? 0) > 0) 'sub',
          if ((detail.dubCount ?? 0) > 0) 'dub',
        ],
        resolveEpisodes: _episodesByCategory,
        resolve: (episode) => sl<CatalogueRepository>().sources(
          episode.url,
          sourceId: item.sourceId,
        ),
      ),
    );
    if (res == null || !mounted) return;
    unawaited(
      sl<DownloadManager>().enqueueSource(
        sourceId: item.sourceId,
        showId: item.id,
        showTitle: detail.title,
        cover: detail.cover ?? item.cover,
        coverHeaders: detail.coverHeaders ?? item.coverHeaders,
        showUrl: item.url,
        category: res.category,
        episode: res.episode,
        source: res.chosen,
        qualityLabel: res.chosen.quality ?? 'auto',
        fallbacks: res.all,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        malId: detail.malId ?? item.malId,
      ),
    );
    _snack(context.l10n.addedToDownloads);
  }

  void _startDownload(
    MediaDetail detail,
    String category,
    String quality,
    List<Episode> episodes,
  ) {
    final item = widget.item;
    unawaited(
      sl<DownloadManager>().enqueueEpisodes(
        sourceId: item.sourceId,
        showId: item.id,
        showTitle: detail.title,
        cover: detail.cover ?? item.cover,
        coverHeaders: detail.coverHeaders ?? item.coverHeaders,
        showUrl: item.url,
        category: category,
        quality: quality,
        episodes: episodes,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        malId: detail.malId ?? item.malId,
      ),
    );
    _snack(
      episodes.length == 1
          ? context.l10n.addedToDownloads
          : context.l10n.downloadingNEpisodes(episodes.length),
    );
  }

  Future<void> _openRelation(MediaRelation r) async {
    _snack(context.l10n.findingTitle(r.title));
    try {
      final results = await sl<CatalogueRepository>().search(
        r.title,
        sourceId: widget.item.sourceId,
      );
      if (!mounted) return;
      if (results.isEmpty) {
        _snack(context.l10n.titleIsntOnThisSource(r.title));
        return;
      }
      Navigator.of(context).push(DetailScreen.route(results.first));
    } catch (_) {
      if (mounted) _snack(context.l10n.couldntOpenTitle(r.title));
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            msg,
            style: AppText.caption.copyWith(color: Colors.white),
          ),
          backgroundColor: AppColors.surface2,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<DetailCubit, DetailState>(
      builder: (context, state) {
        if (state.status == DetailStatus.loading) {
          return Scaffold(
            backgroundColor: AppColors.bg,
            body: Center(
              child: CircularProgressIndicator(color: AppColors.accent),
            ),
          );
        }
        if (state.status == DetailStatus.error || state.detail == null) {
          return Scaffold(
            backgroundColor: AppColors.bg,
            body: EmptyState(
              icon: Icons.error_outline,
              message: context.l10n.failedToLoadThisTitle,
            ),
          );
        }
        return _buildTwoPane(context, state, state.detail!);
      },
    );
  }

  Widget _buildTwoPane(
    BuildContext context,
    DetailState state,
    MediaDetail detail,
  ) {
    final item = widget.item;
    final category = state.category;
    final eps = detail.episodes;
    final store = sl<ResumeStore>();
    // Kick the (cached, once-per-malId) filler lookup for the FILLER badge.
    _ensureFiller(detail.malId ?? item.malId);
    // Once-per-detail tracker-progress lookup for episode grey-out.
    _maybeFetchTrackerProgress(detail);

    // Resume / play label (mirrors _DetailViewState._buildBody).
    final resume = _resumeTarget(eps);
    final resumeIdx = resume.index;
    if (eps.isNotEmpty &&
        detail.type != ProviderType.manga &&
        detail.type != ProviderType.novel) {
      widget.onPrefetchEpisode?.call(eps[resumeIdx].url);
    }
    final hasAnyMark = eps.any(
      (e) => store.get(item.sourceId, item.url, e.id) != null,
    );
    final episodeNum = eps.isNotEmpty
        ? (eps[resumeIdx].number?.toInt() ?? resumeIdx + 1)
        : 1;
    final buttonLabel = resume.hasResume
        ? context.l10n.continueEpisode(episodeNum)
        : context.l10n.play;

    // Cover.
    final coverUrl = detail.cover ?? item.cover ?? '';
    final coverHeaders = detail.coverHeaders ?? item.coverHeaders;

    // Season data (mirrors _DetailViewState._buildBody).
    final seasonSet = seasonsOf(eps);
    final hasMultipleSeasons = seasonSet.length > 1;
    final currentSeason = hasMultipleSeasons
        ? (seasonSet.contains(state.selectedSeason)
              ? state.selectedSeason
              : seasonSet.first)
        : 1;
    final seasonEps = hasMultipleSeasons
        ? episodesInSeason(eps, currentSeason)
        : eps;

    final episodesBySeason = <int, List<Episode>>{};
    if (hasMultipleSeasons) {
      for (final e in eps) {
        (episodesBySeason[seasonOf(e) ?? 1] ??= <Episode>[]).add(e);
      }
    } else {
      episodesBySeason[1] = eps;
    }

    final sourceName = _sourceLabel(item.sourceId);
    final statusStr = statusLabel(detail.status);

    // Meta line (mirrors _DetailViewState._buildBody).
    final metaParts = <String>[];
    if ((detail.year ?? '').isNotEmpty) metaParts.add(detail.year!);
    if (hasMultipleSeasons) {
      metaParts.add(context.l10n.seasonCount(seasonSet.length));
    } else if (eps.isNotEmpty) {
      metaParts.add(context.l10n.episodeCount(eps.length));
    }
    if (statusStr.isNotEmpty) metaParts.add(statusStr);
    final metaLine = metaParts.join('  ·  ');

    return Focus(
      onKeyEvent: _onRootBackKey,
      child: Scaffold(
        backgroundColor: AppColors.bg,
        // Back sits in the left column (above the poster) so D-pad up from Play
        // can reach it. Overlaying it on the poster made it unreachable.
        body: SafeArea(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── LEFT pane: poster + title + meta + action buttons ─────────
              Focus(
                focusNode: _leftScope,
                onKeyEvent: _onLeftKey,
                child: SizedBox(
                  width: 300,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Poster (2:3 aspect) with Back above it, inside this
                      // flex so action buttons below keep their height.
                      Expanded(
                        flex: 5,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Padding(
                              padding: EdgeInsets.fromLTRB(8, 4, 12, 0),
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: TvBackButton(),
                              ),
                            ),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  8,
                                  12,
                                  0,
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: coverUrl.isNotEmpty
                                      ? CachedNetworkImage(
                                          imageUrl: coverUrl,
                                          cacheManager: AppImageCache
                                              .cacheManagerOrDefault,
                                          httpHeaders: coverHeaders,
                                          fit: BoxFit.cover,
                                          width: double.infinity,
                                          memCacheWidth: 400,
                                          placeholder: (_, _) => ColoredBox(
                                            color: AppColors.surface2,
                                          ),
                                          errorWidget: (_, _, _) => ColoredBox(
                                            color: AppColors.surface2,
                                          ),
                                        )
                                      : ColoredBox(color: AppColors.surface2),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      // Title + meta + action buttons
                      Expanded(
                        flex: 4,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(20, 14, 12, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                detail.title,
                                style: AppText.headline.copyWith(fontSize: 18),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (metaLine.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  metaLine,
                                  style: AppText.caption.copyWith(
                                    color: AppColors.textSecondary,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                              const SizedBox(height: 16),
                              // Play button — autofocus: always the first focused
                              // element when the detail screen opens on TV.
                              TvFocusable(
                                key: const ValueKey('tv-detail-play'),
                                autofocus: true,
                                variant: TvFocusVariant.float,
                                scale: 1.0,
                                onTap: eps.isNotEmpty
                                    ? () => _openPlayer(
                                        eps,
                                        resumeIdx,
                                        detail,
                                        category,
                                      )
                                    : () {},
                                semanticLabel: buttonLabel,
                                // _PlayButton is shared with the phone view —
                                // exclude its own label Text here instead of
                                // touching the widget, so semanticLabel above
                                // is the only thing TalkBack hears.
                                child: ExcludeSemantics(
                                  child: _PlayButton(
                                    label: buttonLabel,
                                    onPressed: eps.isNotEmpty
                                        ? () => _openPlayer(
                                            eps,
                                            resumeIdx,
                                            detail,
                                            category,
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              // Download button
                              TvFocusable(
                                key: const ValueKey('tv-detail-download'),
                                variant: TvFocusVariant.float,
                                scale: 1.0,
                                onTap: () => _openDownloadSheet(
                                  detail: detail,
                                  category: category,
                                  episodesBySeason: episodesBySeason,
                                  initialSeason: currentSeason,
                                ),
                                semanticLabel: context.l10n.download,
                                // _DownloadButton is shared with the phone
                                // view — exclude its Text, same as Play above.
                                builder: (focused) => ExcludeSemantics(
                                  child: _DownloadButton(
                                    label: context.l10n.download,
                                    onPressed: () => _openDownloadSheet(
                                      detail: detail,
                                      category: category,
                                      episodesBySeason: episodesBySeason,
                                      initialSeason: currentSeason,
                                    ),
                                  ),
                                ),
                              ),
                              // Z Mode: matched source + "Wrong title?" — lets
                              // the user override the resolved source, same as
                              // the phone view.
                              if (ZmodeIds.isZ(widget.item.url)) ...[
                                const SizedBox(height: 10),
                                MatchLine(
                                  canonical: ZmodeIds.parseShow(
                                    widget.item.url,
                                  )!,
                                  title: detail.title,
                                  altTitle: detail.englishTitle,
                                  malId: detail.malId,
                                  metadataAliases: [
                                    if (detail.englishTitle != null)
                                      detail.englishTitle!,
                                    if (detail.nativeTitle != null)
                                      detail.nativeTitle!,
                                    ...detail.synonyms,
                                  ],
                                ),
                                const SizedBox(height: 10),
                              ],
                              const SizedBox(height: 10),
                              // Episode search — under Play/Download (tester
                              // request). Opens the type-dialog; the active
                              // query shows on the label so it's obvious a
                              // filter is applied.
                              TvFocusable(
                                key: const ValueKey('tv-detail-ep-search'),
                                variant: TvFocusVariant.pill,
                                onTap: _openEpisodeSearch,
                                semanticLabel: _epQuery.isEmpty
                                    ? context.l10n.searchEpisodes
                                    : context.l10n.searchColon(_epQuery),
                                // _IconAction is shared with the phone view —
                                // exclude its own label, same as Play above.
                                child: ExcludeSemantics(
                                  child: _IconAction(
                                    icon: _epQuery.isEmpty
                                        ? Icons.search_rounded
                                        : Icons.filter_alt_rounded,
                                    active: _epQuery.isNotEmpty,
                                    label: _epQuery.isEmpty
                                        ? context.l10n.searchEpisodes
                                        : context.l10n.searchColon(_epQuery),
                                    tooltip: context.l10n.searchEpisodes,
                                    onTap: _openEpisodeSearch,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              // My List button (same icon-over-label as phone)
                              TvFocusable(
                                key: const ValueKey('tv-detail-mylist'),
                                variant: TvFocusVariant.pill,
                                onTap: () => _openListSheet(detail),
                                semanticLabel:
                                    _status?.shortLabel ?? context.l10n.myList,
                                // _IconAction is shared with the phone view —
                                // exclude its own label, same as Play above.
                                child: ExcludeSemantics(
                                  child: _IconAction(
                                    icon: _inMyList
                                        ? Icons.check_rounded
                                        : Icons.add_rounded,
                                    active: _inMyList,
                                    label:
                                        _status?.shortLabel ??
                                        context.l10n.myList,
                                    tooltip: _inMyList
                                        ? context.l10n.changeStatus
                                        : context.l10n.addToMyList,
                                    onTap: () => _openListSheet(detail),
                                  ),
                                ),
                              ),
                              if (_trackingAvailable(detail)) ...[
                                const SizedBox(height: 10),
                                // Tracker sync — status / score / progress
                                // pushed to every connected tracker.
                                TvFocusable(
                                  key: const ValueKey('tv-detail-tracking'),
                                  variant: TvFocusVariant.pill,
                                  onTap: () => _openTrackingSheet(detail),
                                  semanticLabel: context.l10n.tracking,
                                  child: ExcludeSemantics(
                                    child: _IconAction(
                                      icon: _tracked
                                          ? Icons.published_with_changes_rounded
                                          : Icons.sync_rounded,
                                      active: _tracked,
                                      label: context.l10n.tracking,
                                      tooltip: _tracked
                                          ? context
                                                .l10n
                                                .trackedEditStatusScoreProgress
                                          : context
                                                .l10n
                                                .syncStatusScoreProgress,
                                      onTap: () => _openTrackingSheet(detail),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const VerticalDivider(width: 1, color: AppColors.hairline),
              // ── RIGHT pane: focusable tab bar + content ────────────────────
              Expanded(
                child: Focus(
                  focusNode: _rightScope,
                  onKeyEvent: _onRightKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Tab bar — each label is a TvFocusable. Wrapped in a
                      // horizontal scroll so it never overflows on narrow screens.
                      SizedBox(
                        height: 56,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                          child: Row(
                            children: [
                              Expanded(
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      for (
                                        int i = 0;
                                        i < _tabLabels(context).length;
                                        i++
                                      )
                                        Padding(
                                          padding:
                                              const EdgeInsetsDirectional.only(
                                                end: 4,
                                              ),
                                          child: TvFocusable(
                                            key: ValueKey('tv-detail-tab-$i'),
                                            variant: TvFocusVariant.pill,
                                            onTap: () =>
                                                setState(() => _tab = i),
                                            semanticLabel: _tabLabels(
                                              context,
                                            )[i],
                                            builder: (focused) => Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 14,
                                                    vertical: 8,
                                                  ),
                                              // Excluded — semanticLabel above
                                              // already announces the tab name.
                                              child: ExcludeSemantics(
                                                child: Text(
                                                  _tabLabels(context)[i],
                                                  style: AppText.headline.copyWith(
                                                    fontSize: 15,
                                                    // Active tab reads from bright
                                                    // white + bold, not a red tint.
                                                    color: focused
                                                        ? Colors.black
                                                        : (_tab == i
                                                              ? AppColors
                                                                    .textPrimary
                                                              : AppColors
                                                                    .textSecondary),
                                                    fontWeight: _tab == i
                                                        ? FontWeight.w700
                                                        : FontWeight.w500,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                              if (_tab == 0 && showSubDubFor(detail)) ...[
                                const SizedBox(width: 8),
                                for (final (i, version, label) in [
                                  (0, 'sub', context.l10n.sub),
                                  (1, 'dub', context.l10n.dub),
                                ])
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      start: 4,
                                    ),
                                    child: Semantics(
                                      selected: category == version,
                                      child: TvFocusable(
                                        key: ValueKey('tv-version-$i'),
                                        variant: TvFocusVariant.pill,
                                        onTap: () =>
                                            _changeEpisodeVersion(context, version),
                                        semanticLabel: label,
                                        builder: (focused) => DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: focused
                                                ? Colors.transparent
                                                : category == version
                                                ? AppColors.accentSoft
                                                : AppColors.surface2,
                                            borderRadius: BorderRadius.circular(
                                              20,
                                            ),
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 5,
                                            ),
                                            child: ExcludeSemantics(
                                              child: Text(
                                                label,
                                                style: AppText.caption.copyWith(
                                                  fontSize: 12,
                                                  color: focused
                                                      ? Colors.black
                                                      : AppColors.textPrimary,
                                                  fontWeight:
                                                      category == version
                                                      ? FontWeight.w700
                                                      : FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const Divider(height: 1, color: AppColors.hairline),
                      // Tab content
                      Expanded(
                        child: IndexedStack(
                          index: _tab,
                          children: [
                            // ── Episodes ──────────────────────────────────────
                            _TvEpisodeList(
                              key: const ValueKey('tv-detail-episodes'),
                              eps: eps,
                              seasonEps: seasonEps,
                              fillerEps: _fillerEps,
                              query: _epQuery,
                              hasMultipleSeasons: hasMultipleSeasons,
                              seasonSet: seasonSet,
                              currentSeason: currentSeason,
                              onSelectSeason: context
                                  .read<DetailCubit>()
                                  .selectSeason,
                              sourceId: item.sourceId,
                              showId: item.id,
                              showUrl: item.url,
                              coverUrl: coverUrl,
                              coverHeaders: coverHeaders,
                              hasAnyMark: hasAnyMark,
                              resumeIndex: _resumeIndex,
                              trackerProgress: _trackerProgress,
                              onOpen: (i) =>
                                  _openPlayer(eps, i, detail, category),
                              onDownload: (ep) =>
                                  _pickSourceAndDownload(ep, detail, category),
                              hasScheduledVideos: detail.hasScheduledVideos,
                            ),
                            // ── Cast ─────────────────────────────────────────
                            _CastTab(
                              cast: state.cast.isNotEmpty
                                  ? state.cast
                                  : [
                                      for (final n in detail.cast)
                                        CastMember(name: n),
                                    ],
                            ),
                            // ── Relations ──────────────────────────────────
                            _RelationsTab(
                              relations: state.relations,
                              seasons: state.seasons,
                              onOpen: _openRelation,
                              tvFocus: true,
                            ),
                            // ── Details ────────────────────────────────────
                            _DetailsTab(
                              sourceName: sourceName,
                              statusStr: statusStr,
                              genres: detail.genres,
                              studios: detail.studios,
                              episodeCount: eps.length,
                              year: detail.year,
                              description: detail.description,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TV episode list — each row is a [TvFocusable]-wrapped [_EpisodeRow] so
// D-pad up/down + OK navigates and plays. Long seasons use the same 50-episode
// range chips as mobile [_EpisodesTab]. Uses the SAME [_EpisodeRow] widget the
// phone Detail uses, so the visual design is byte-for-byte identical.
// ─────────────────────────────────────────────────────────────────────────────

class _TvEpisodeList extends StatefulWidget {
  const _TvEpisodeList({
    super.key,
    required this.eps,
    required this.seasonEps,
    required this.fillerEps,
    required this.hasMultipleSeasons,
    required this.seasonSet,
    required this.currentSeason,
    required this.onSelectSeason,
    required this.sourceId,
    required this.showId,
    required this.showUrl,
    required this.coverUrl,
    required this.coverHeaders,
    required this.hasAnyMark,
    required this.resumeIndex,
    required this.onOpen,
    required this.onDownload,
    this.trackerProgress,
    this.query = '',
    this.hasScheduledVideos = false,
  });

  final List<Episode> eps;
  final List<Episode> seasonEps;
  final Set<int> fillerEps;
  final bool hasMultipleSeasons;
  final Set<int> seasonSet;
  final int currentSeason;
  final ValueChanged<int> onSelectSeason;
  final String sourceId;
  final String showId;
  final String showUrl;
  final String coverUrl;
  final Map<String, String>? coverHeaders;
  final bool hasAnyMark;
  final int Function(List<Episode>) resumeIndex;

  /// Connected tracker's watched-episode count (grey-out); null when none.
  final int? trackerProgress;
  final void Function(int fullIndex) onOpen;
  final void Function(Episode ep) onDownload;

  /// Episode search query (typed in the left pane's dialog). Same matcher as
  /// the phone: title substring or episode number.
  final String query;

  /// Catalogue knows episodes exist but none released yet — show "not yet
  /// aired" instead of "no episodes". Defaults off; existing callers unchanged.
  final bool hasScheduledVideos;

  @override
  State<_TvEpisodeList> createState() => _TvEpisodeListState();
}

class _TvEpisodeListState extends State<_TvEpisodeList> {
  int _rangeIndex = 0;

  List<Episode> get _filteredEps =>
      filterEpisodes(widget.seasonEps, widget.query);

  int _initialRange() {
    if (!widget.hasAnyMark || widget.seasonEps.isEmpty) return 0;
    final resumeEp = widget.eps[widget.resumeIndex(widget.eps)];
    final local = _filteredEps.indexOf(resumeEp);
    return episodeRangeIndex(local);
  }

  @override
  void initState() {
    super.initState();
    _rangeIndex = _initialRange();
  }

  @override
  void didUpdateWidget(covariant _TvEpisodeList old) {
    super.didUpdateWidget(old);
    if (old.currentSeason != widget.currentSeason ||
        old.query != widget.query ||
        old.seasonEps.length != widget.seasonEps.length) {
      _rangeIndex = _initialRange();
    } else {
      final maxRange = episodeRangeCount(_filteredEps.length);
      if (maxRange > 0 && _rangeIndex > maxRange - 1) {
        _rangeIndex = maxRange - 1;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final eps = widget.eps;
    final filtered = _filteredEps;
    if (widget.seasonEps.isEmpty) {
      return EmptyState(
        icon: Icons.video_library_outlined,
        message: widget.hasScheduledVideos
            ? context.l10n.episodesNotYetAired
            : context.l10n.noEpisodesAvailableFromThisSource,
      );
    }
    final store = sl<ResumeStore>();
    final total = filtered.length;
    final rangeCount = episodeRangeCount(total);
    final showRanges = rangeCount > 1;
    final maxRange = rangeCount == 0 ? 0 : rangeCount - 1;
    final rangeIndex = _rangeIndex.clamp(0, maxRange);
    final slice = episodeRangeSlice(rangeIndex, total);
    final visible = total == 0
        ? filtered
        : filtered.sublist(slice.start, slice.end);

    final Widget listView;
    if (filtered.isEmpty) {
      // Query matched nothing — keep the search field on screen (it's above),
      // just swap the list for a hint.
      listView = EmptyState(
        icon: Icons.search_off_rounded,
        message: context.l10n.noEpisodesMatchYourSearch,
      );
    } else {
      listView = ListView.builder(
        padding: const EdgeInsets.only(bottom: 32),
        itemCount: visible.length,
        itemBuilder: (context, i) {
          final ep = visible[i];
          final fullIndex = eps.indexOf(ep);
          final mark = store.get(widget.sourceId, widget.showUrl, ep.id);
          final inProgress =
              mark != null && !mark.finished && mark.duration > Duration.zero;
          final watched =
              (mark != null && mark.finished) ||
              (widget.trackerProgress != null &&
                  !widget.hasMultipleSeasons &&
                  ep.number != null &&
                  ep.number!.toInt() <= widget.trackerProgress!);
          final resume =
              widget.hasAnyMark && fullIndex == widget.resumeIndex(eps);
          final fraction = inProgress
              ? (mark.position.inMilliseconds / mark.duration.inMilliseconds)
                    .clamp(0.0, 1.0)
              : 0.0;
          final epNum = ep.number?.toInt() ?? (fullIndex + 1);
          final displayTitle = widget.hasMultipleSeasons
              ? cleanTitle(ep.title)
              : ep.title;
          final heading = displayTitle.isNotEmpty
              ? '$epNum. $displayTitle'
              : 'Episode $epNum';
          return TvListFocusable(
            key: ValueKey('tv-ep-$fullIndex'),
            onTap: () => widget.onOpen(fullIndex),
            onLongPress: () => showTvEpisodeDescriptionDialog(
              context,
              ep: ep,
              epNum: epNum,
              displayTitle: displayTitle,
            ),
            semanticLabel: heading,
            child: ExcludeSemantics(
              child: RepaintBoundary(
                child: _EpisodeRow(
                  ep: ep,
                  epNum: epNum,
                  displayTitle: displayTitle,
                  filler: isFillerEpisode(ep, widget.fillerEps, fallbackNumber: epNum),
                  coverUrl: widget.coverUrl,
                  coverHeaders: widget.coverHeaders,
                  isWatched: watched,
                  isInProgress: inProgress,
                  isResume: resume,
                  fraction: fraction,
                  onTap: () => widget.onOpen(fullIndex),
                  onDownload: () => widget.onDownload(ep),
                  sourceId: widget.sourceId,
                  showId: widget.showId,
                ),
              ),
            ),
          );
        },
      );
    }

    final chips = <Widget>[];
    if (widget.hasMultipleSeasons) {
      final seasons = widget.seasonSet.toList()..sort();
      final seasonIndex = seasons.indexOf(widget.currentSeason);
      chips.add(
        TvEpisodeRangeChips(
          count: seasons.length,
          selected: seasonIndex >= 0 ? seasonIndex : 0,
          labelFor: (i) => 'Season ${seasons[i]}',
          onSelect: (i) => widget.onSelectSeason(seasons[i]),
          chipKey: (i) => ValueKey('tv-season-${seasons[i]}'),
        ),
      );
    }
    if (showRanges) {
      chips.add(
        TvEpisodeRangeChips(
          count: rangeCount,
          selected: rangeIndex,
          labelFor: (i) => episodeRangeLabel(filtered, i),
          onSelect: (i) => setState(() => _rangeIndex = i),
        ),
      );
    }

    if (chips.isEmpty) return listView;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        ...chips,
        const SizedBox(height: 12),
        Expanded(child: listView),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TV episode synopsis — long-press an episode row to read the full description.
// The scroll body is focusable and moves with D-pad up/down; arrow-down at the
// end hands focus to Close.
// ─────────────────────────────────────────────────────────────────────────────

Future<void> showTvEpisodeDescriptionDialog(
  BuildContext context, {
  required Episode ep,
  required int epNum,
  String? displayTitle,
}) {
  final l10n = context.l10n;
  final srcTitle = (displayTitle ?? ep.title).trim();
  final titleText =
      episodeDisplayTitle(ep, sourceTitle: srcTitle, number: epNum) ?? '';
  final heading = titleText.isNotEmpty
      ? '$epNum. $titleText'
      : l10n.episodeLabel(epNum);
  final desc = (ep.description != null && ep.description!.trim().isNotEmpty)
      ? ep.description!.trim()
      : l10n.noDescriptionAvailable;

  return showDialog<void>(
    context: context,
    barrierColor: Colors.black54,
    builder: (ctx) =>
        _TvEpisodeDescriptionDialog(title: heading, description: desc),
  );
}

class _TvEpisodeDescriptionDialog extends StatefulWidget {
  const _TvEpisodeDescriptionDialog({
    required this.title,
    required this.description,
  });

  final String title;
  final String description;

  @override
  State<_TvEpisodeDescriptionDialog> createState() =>
      _TvEpisodeDescriptionDialogState();
}

class _TvEpisodeDescriptionDialogState
    extends State<_TvEpisodeDescriptionDialog> {
  final _closeFocus = FocusNode();

  @override
  void dispose() {
    _closeFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final height = MediaQuery.sizeOf(context).height * 0.65;

    return Dialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 96, vertical: 64),
      child: SizedBox(
        width: 720,
        height: height,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(40, 36, 40, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                style: AppText.largeTitle.copyWith(fontSize: 26),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 12),
              Text(
                l10n.synopsis,
                style: AppText.caption.copyWith(
                  color: AppColors.textTertiary,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: _TvSynopsisScroll(
                  description: widget.description,
                  onReachEnd: () => _closeFocus.requestFocus(),
                ),
              ),
              const SizedBox(height: 20),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TvFocusable(
                  focusNode: _closeFocus,
                  variant: TvFocusVariant.pill,
                  onTap: () => Navigator.pop(context),
                  semanticLabel: l10n.close,
                  builder: (focused) => DecoratedBox(
                    decoration: BoxDecoration(
                      color: focused ? Colors.white : AppColors.accent,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 36,
                        vertical: 14,
                      ),
                      child: Text(
                        l10n.close,
                        style: AppText.headline.copyWith(
                          fontSize: 18,
                          color: focused ? Colors.black : Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TvSynopsisScroll extends StatefulWidget {
  const _TvSynopsisScroll({
    required this.description,
    required this.onReachEnd,
  });

  final String description;
  final VoidCallback onReachEnd;

  @override
  State<_TvSynopsisScroll> createState() => _TvSynopsisScrollState();
}

class _TvSynopsisScrollState extends State<_TvSynopsisScroll> {
  final _scroll = ScrollController();
  final _focus = FocusNode();
  bool _focused = false;

  static const _step = 72.0;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (_focused != _focus.hasFocus) {
      setState(() => _focused = _focus.hasFocus);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _atTop => !_scroll.hasClients || _scroll.offset <= 0;
  bool get _atBottom =>
      !_scroll.hasClients ||
      _scroll.offset >= _scroll.position.maxScrollExtent - 1;

  void _scrollBy(double delta) {
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    _scroll.animateTo(
      (_scroll.offset + delta).clamp(0.0, max),
      duration: const Duration(milliseconds: 100),
      curve: Curves.easeOut,
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (_atBottom) {
        widget.onReachEnd();
        return KeyEventResult.handled;
      }
      _scrollBy(_step);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (_atTop) return KeyEventResult.ignored;
      _scrollBy(-_step);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.pageDown) {
      if (_atBottom) {
        widget.onReachEnd();
        return KeyEventResult.handled;
      }
      _scrollBy(_step * 3);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.pageUp) {
      if (_atTop) return KeyEventResult.ignored;
      _scrollBy(-_step * 3);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: _focused ? Colors.white54 : AppColors.hairline,
            width: _focused ? 2 : 1,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Text(
              widget.description,
              style: AppText.body.copyWith(
                fontSize: 18,
                height: 1.45,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
