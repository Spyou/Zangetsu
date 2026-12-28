import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/metadata/title_logo_service.dart';
import '../../core/models/episode.dart';
import '../../core/models/media_detail.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/playback/my_list.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/watch_history.dart';
import '../../core/reading/read_history.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/continue_card.dart' show formatContinueRemaining;
import '../../core/ui/dock_visibility.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/list_status_sheet.dart';
import '../../core/ui/media_info_sheet.dart';
import '../../core/ui/native_cover_provider.dart';
import '../../core/ui/nav_prefs.dart';
import '../../core/zmode/zmode_ids.dart';
import '../detail/detail_screen.dart';
import '../downloads/local_list_ui.dart';
import '../sources/sources_ui.dart' show sourcesTabBar;
import '../home/home_screen.dart' show readerFor;
import '../player/native_mpv_route.dart';
import '../player/episode_player_route.dart';
import '../player/player_screen.dart';
import '../player/tv_resume_launch.dart';

/// Full history, newest-first and grouped by day (Today / Yesterday / date),
/// split into three tabs: Anime (watch history, [WatchHistory]) and Manga /
/// Novel (reading history, [ReadHistory] filtered by [ReadEntry.type]). Tap a
/// row to resume, ⋮ (✕ on TV) for the rest. The toolbar searches and selects
/// several to remove; on TV it clears the active tab.
/// Every store is a per-title last-position pointer, so there's one row per
/// show/title.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({
    super.key,
    this.initialIndex = 0,
    this.showBack = true,
    this.activeDockTab,
  });

  /// False when shown as a dock tab — nothing to pop back to.
  final bool showBack;

  /// Which tab to open on: 0 Anime, 1 Manga, 2 Novel. Callers pass the current
  /// content mode's index (the [ContentMode] enum is ordered anime/manga/novel)
  /// so opening History from a reading mode lands on the matching tab.
  final int initialIndex;

  /// The dock tab on screen, when this is one of them: leaving it ends select
  /// mode.
  final ValueNotifier<DockTab>? activeDockTab;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen>
    with SingleTickerProviderStateMixin {
  final _watch = sl<WatchHistory>();
  final _read = sl<ReadHistory>();
  final _repo = sl<CatalogueRepository>();
  final _myList = sl<MyListStore>();
  final ValueNotifier<double> _scrollOffset = ValueNotifier<double>(0);

  late int _shownIndex = widget.initialIndex.clamp(0, 2);
  late final TabController _tab = TabController(
    length: 3,
    vsync: this,
    initialIndex: _shownIndex,
  )..addListener(_onTabChanged);

  /// Repaint so the "Clear all" action tracks the active tab — but only when
  /// the selected tab actually changes, not on every frame of the slide.
  void _onTabChanged() {
    if (_tab.index != _shownIndex && mounted) {
      _exitSelect();
      setState(() => _shownIndex = _tab.index);
      unawaited(_loadForSearch());
    }
  }

  bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

  @override
  void initState() {
    super.initState();
    widget.activeDockTab?.addListener(_onDockTab);
  }

  void _onDockTab() {
    if (widget.activeDockTab?.value != DockTab.history) _exitSelect();
  }

  // ── Select several (phones) ───────────────────────────────────────────────

  bool _selecting = false;

  /// What's ticked, by [_keyOf].
  final _picked = <String, Object>{};

  /// A row is a [HistoryEntry] or a [ReadEntry].
  String _keyOf(Object e) => switch (e) {
    HistoryEntry() => '${e.sourceId}::${e.showId}',
    ReadEntry() => '${e.sourceId}::${e.showId}',
    _ => '',
  };

  String _titleOf(Object e) => switch (e) {
    HistoryEntry() => e.showTitle,
    ReadEntry() => e.title,
    _ => '',
  };

  void _enterSelect() {
    setState(() => _selecting = true);
    // While selecting, Back belongs to this screen, not the shell.
    shellBackIntercepted.value = true;
  }

  void _exitSelect() {
    if (!_selecting) return;
    setState(() {
      _selecting = false;
      _picked.clear();
    });
    // One frame late on purpose: the shell's own Back callback runs in the same
    // event as ours and must still see the flag set.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_selecting) shellBackIntercepted.value = false;
    });
  }

  void _togglePick(Object e) {
    final k = _keyOf(e);
    setState(() => _picked.remove(k) ?? (_picked[k] = e));
  }

  // ── Search (phones) ───────────────────────────────────────────────────────

  bool _searching = false;
  String _query = '';
  final _searchController = TextEditingController();

  void _toggleSearch() => setState(() {
    _searching = !_searching;
    if (!_searching) {
      _query = '';
      _searchController.clear();
    }
  });

  List<T> _matching<T extends Object>(List<T> entries) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return entries;
    return entries.where((e) => _titleOf(e).toLowerCase().contains(q)).toList();
  }

  /// The rows of the tab on screen, as shown.
  List<Object> get _shown => switch (_shownIndex) {
    0 => _matching(_anime),
    1 => _matching(_manga),
    _ => _matching(_novel),
  };

  bool _loadingForSearch = false;

  /// Older history comes from the cloud a page at a time as the list scrolls.
  /// A search looks through all of it, so it fetches the rest.
  Future<void> _loadForSearch() async {
    if (_loadingForSearch) return;
    _loadingForSearch = true;
    // A page can hold only titles already here, so one that adds nothing isn't
    // the end. Several in a row is, or there's no connection.
    var nothingNew = 0;
    try {
      while (mounted && _query.trim().isNotEmpty && nothingNew < 5) {
        final tab = _shownIndex;
        if (!_hasMore(tab)) break;
        final before = _loadedCount(tab);
        await switch (tab) {
          0 => _loadMoreAnime(),
          1 => _loadMoreReading(ProviderType.manga),
          _ => _loadMoreReading(ProviderType.novel),
        };
        nothingNew = _loadedCount(tab) == before ? nothingNew + 1 : 0;
      }
    } finally {
      _loadingForSearch = false;
    }
  }

  bool _hasMore(int tab) => switch (tab) {
    0 => _watch.hasMoreCloudPages(),
    1 => _read.hasMoreCloudPages(ProviderType.manga),
    _ => _read.hasMoreCloudPages(ProviderType.novel),
  };

  int _loadedCount(int tab) => switch (tab) {
    0 => _anime.length,
    1 => _manga.length,
    _ => _novel.length,
  };

  // ── Remove, with Undo (phones) ────────────────────────────────────────────

  void _removeWithUndo(List<Object> entries) {
    if (entries.isEmpty) return;
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final gone = entries.map(_keyOf).toSet();
    // Off the screen now; the stores also tell the cloud, which can be slow.
    setState(() {
      _anime = _anime.where((e) => !gone.contains(_keyOf(e))).toList();
      _manga = _manga.where((e) => !gone.contains(_keyOf(e))).toList();
      _novel = _novel.where((e) => !gone.contains(_keyOf(e))).toList();
    });
    _exitSelect();
    final removed = Future.wait([
      for (final e in entries)
        switch (e) {
          HistoryEntry() => _watch.remove(e.sourceId, e.showId),
          ReadEntry() => _read.remove(e.sourceId, e.showId),
          _ => Future<void>.value(),
        },
    ]);
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            entries.length == 1
                ? l10n.removedName(_titleOf(entries.first))
                : l10n.historyRemovedCount(entries.length),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          // An action keeps it up for good otherwise.
          persist: false,
          action: SnackBarAction(
            label: l10n.undo,
            onPressed: () async {
              // Back on screen now: the removal has to finish before they're
              // stored again, or it would take them, and offline that's slow.
              if (mounted) _putBack(entries);
              await removed;
              await Future.wait([
                for (final e in entries)
                  switch (e) {
                    HistoryEntry() => _watch.restore(e),
                    ReadEntry() => _read.restore(e),
                    _ => Future<void>.value(),
                  },
              ]);
              if (!mounted) return;
              _reloadAnime();
              _reloadReading();
            },
          ),
        ),
      );
  }

  void _putBack(List<Object> entries) {
    List<ReadEntry> read(List<ReadEntry> now, ProviderType type) =>
        [...now, ...entries.whereType<ReadEntry>().where((e) => e.type == type)]
          ..sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
    setState(() {
      _anime = [..._anime, ...entries.whereType<HistoryEntry>()]
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _manga = read(_manga, ProviderType.manga);
      _novel = read(_novel, ProviderType.novel);
    });
  }

  late List<HistoryEntry> _anime = _watch.all();
  late List<ReadEntry> _manga = _readOf(ProviderType.manga);
  late List<ReadEntry> _novel = _readOf(ProviderType.novel);
  bool _loadingAnimeMore = false;
  bool _loadingMangaMore = false;
  bool _loadingNovelMore = false;

  List<ReadEntry> _readOf(ProviderType t) =>
      _read.all().where((e) => e.type == t).toList();

  void _reloadAnime() => setState(() => _anime = _watch.all());
  void _reloadReading() => setState(() {
    final all = _read.all();
    _manga = all.where((e) => e.type == ProviderType.manga).toList();
    _novel = all.where((e) => e.type == ProviderType.novel).toList();
  });

  Future<void> _loadMoreAnime() async {
    if (_loadingAnimeMore || !_watch.hasMoreCloudPages()) return;
    setState(() => _loadingAnimeMore = true);
    try {
      await _watch.loadMoreFromCloud();
      if (mounted) _reloadAnime();
    } finally {
      if (mounted) setState(() => _loadingAnimeMore = false);
    }
  }

  Future<void> _loadMoreReading(ProviderType type) async {
    final isManga = type == ProviderType.manga;
    final isLoading = isManga ? _loadingMangaMore : _loadingNovelMore;
    if (isLoading || !_read.hasMoreCloudPages(type)) return;
    setState(() {
      if (isManga) {
        _loadingMangaMore = true;
      } else {
        _loadingNovelMore = true;
      }
    });
    try {
      await _read.loadMoreFromCloud(type);
      if (mounted) _reloadReading();
    } finally {
      if (mounted) {
        setState(() {
          if (isManga) {
            _loadingMangaMore = false;
          } else {
            _loadingNovelMore = false;
          }
        });
      }
    }
  }

  @override
  void dispose() {
    widget.activeDockTab?.removeListener(_onDockTab);
    if (_selecting) shellBackIntercepted.value = false;
    _searchController.dispose();
    _tab.dispose();
    _scrollOffset.dispose();
    super.dispose();
  }

  // ── Anime (watch history) ─────────────────────────────────────────────────

  MediaItem _stub(HistoryEntry e) => MediaItem(
    id: e.showId,
    title: e.showTitle,
    cover: e.cover,
    coverHeaders: e.coverHeaders,
    url: e.showUrl,
    type: ProviderType.anime,
    sourceId: e.sourceId,
  );

  Future<MediaDetail?> _detailOf(String url, String sourceId) async {
    try {
      return await _repo.detail(url, sourceId: sourceId);
    } catch (_) {
      return null;
    }
  }

  void _openDetail(MediaItem item) {
    Navigator.push(
      context,
      DetailScreen.route(item),
    ).then((_) => _reloadAnime());
  }

  /// Long-press info sheet — mirrors the Home Continue Watching card
  /// (Resume, progress, add-to-list, open detail, remove).
  void _showInfo(HistoryEntry e) {
    final stub = _stub(e);
    final pct = (e.progress * 100).round();
    showMediaInfoSheet(
      context,
      title: e.showTitle,
      cover: e.cover,
      headers: e.coverHeaders,
      detail: _detailOf(e.showUrl, e.sourceId),
      inMyList: _myList.contains(stub),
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
        return _myList.contains(stub);
      },
      onRemoveFromContinue: () async {
        if (_isTv) return _remove(e);
        _removeWithUndo([e]);
      },
    );
  }

  Future<void> _resume(HistoryEntry e) async {
    if (_isTv) {
      await resumeOnTv(context, e);
      if (mounted) _reloadAnime();
      return;
    }
    await Navigator.push(
      context,
      episodePlayerRoute(
        nativeHandoff:
            Platform.isAndroid &&
            routedPlayer(sl<PlaybackPrefs>().externalPlayerPackage) ==
                PlaybackPrefs.androidPlayerId,
        builder: (_) => PlayerScreen(
          sourceId: e.sourceId,
          episodesResolver: () => _repo.episodes(
            e.showUrl,
            category: e.category,
            sourceId: e.sourceId,
          ),
          resumeEpisodeId: e.episodeId,
          resumeEpisodeNumber: e.episodeNumber,
          resumePosition: e.position,
          resume: sl<ResumeStore>(),
          resolveSources: (u) =>
              _repo.sources(u, sourceId: e.sourceId, fast: true),
          history: _watch,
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
    _reloadAnime();
  }

  Future<void> _remove(HistoryEntry e) async {
    await _watch.remove(e.sourceId, e.showId);
    _reloadAnime();
  }

  // ── Manga / Novel (reading history) ───────────────────────────────────────

  Future<void> _resumeRead(ReadEntry e) async {
    final l10n = context.l10n;
    final chapter = Episode(
      id: e.chapterId,
      title: e.chapterNumber != null
          ? l10n.chapterLabel(e.chapterNumber!.toInt())
          : l10n.chapter,
      number: e.chapterNumber,
      url: e.chapterUrl,
    );
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => readerFor(e, chapter)),
    );
    _reloadReading();
  }

  Future<void> _removeRead(ReadEntry e) async {
    await _read.remove(e.sourceId, e.showId);
    _reloadReading();
  }

  /// Reading sources use `id == url` (both the series path), so a ReadEntry's
  /// [showId] doubles as the detail URL — enough to build a real MediaItem.
  MediaItem _readStub(ReadEntry e) => MediaItem(
    id: e.showId,
    title: e.title,
    cover: e.cover,
    url: e.showId,
    type: e.type,
    sourceId: e.sourceId,
  );

  void _openReadDetail(MediaItem item) {
    Navigator.push(
      context,
      DetailScreen.route(item),
    ).then((_) => _reloadReading());
  }

  /// Long-press info sheet for a manga/novel row — the reading twin of
  /// [_showInfo] (cover hero, synopsis, Resume, My List, Details, Remove).
  void _showReadInfo(ReadEntry e) {
    final stub = _readStub(e);
    final hasProgress = e.total > 0;
    final progress = hasProgress ? (e.pos / e.total).clamp(0.0, 1.0) : 0.0;
    final l10n = context.l10n;
    final chap = e.chapterNumber != null
        ? l10n.chapterLabel(e.chapterNumber!.toInt())
        : null;
    final pctLabel = hasProgress
        ? l10n.percentRead((progress * 100).round())
        : null;
    showMediaInfoSheet(
      context,
      title: e.title,
      cover: e.cover,
      typeLabel: e.type == ProviderType.manga ? l10n.modeManga : l10n.modeNovel,
      detail: _detailOf(e.showId, e.sourceId),
      inMyList: _myList.contains(stub),
      playLabel: l10n.resume,
      progress: hasProgress ? progress : null,
      progressLabel: [?chap, ?pctLabel].join('  ·  '),
      onPlay: () => _resumeRead(e),
      onOpenDetail: () => _openReadDetail(stub),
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
      onRemoveFromContinue: () async {
        if (_isTv) return _removeRead(e);
        _removeWithUndo([e]);
      },
    );
  }

  // ── Clear-all (acts on the active tab only) ───────────────────────────────

  bool get _activeNotEmpty => switch (_tab.index) {
    0 => _anime.isNotEmpty,
    1 => _manga.isNotEmpty,
    _ => _novel.isNotEmpty,
  };

  Future<void> _clearActiveTab() async {
    final idx = _tab.index;
    // Scoped to the active tab only — clearing one mode never touches the
    // other two. The wording names the exact mode so that's unmistakable.
    final l10n = context.l10n;
    final (noun, kind) = switch (idx) {
      0 => (l10n.historyNounShow, l10n.historyKindWatch),
      1 => (l10n.historyNounMangaItem, l10n.historyKindManga),
      _ => (l10n.historyNounNovelItem, l10n.historyKindNovel),
    };
    final ok = await AppDialog.confirm(
      context,
      title: l10n.clearKindHistoryTitle(kind),
      message: l10n.clearKindHistoryBody(noun, kind),
      confirmLabel: l10n.clearAll,
      destructive: true,
    );
    if (ok != true) return;
    _exitSelect();
    if (idx == 0) {
      await _watch.clearAll(); // local + cloud, so it can't sync back
      _reloadAnime();
    } else {
      await _read.clearType(idx == 1 ? ProviderType.manga : ProviderType.novel);
      _reloadReading();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isTv = _isTv;
    final tvTabBar = TabBar(
      controller: _tab,
      // Drop the default full-width hairline under the bar — that's the
      // "divider" that read badly; the sliding underline is the indicator.
      dividerColor: Colors.transparent,
      dividerHeight: 0,
      // Rounded accent underline hugging the label. The TabController
      // animates it between tabs and crossfades the label colour, so a tap
      // or a swipe glides the underline across.
      indicatorSize: TabBarIndicatorSize.label,
      indicator: UnderlineTabIndicator(
        borderRadius: const BorderRadius.all(Radius.circular(2)),
        borderSide: BorderSide(width: 3, color: AppColors.accent),
        insets: const EdgeInsets.symmetric(horizontal: -6),
      ),
      labelColor: AppColors.accent,
      unselectedLabelColor: AppColors.textSecondary,
      labelStyle: TextStyle(
        fontFamily: AppText.fontFamily,
        fontFamilyFallback: AppText.fontFamilyFallback,
        fontSize: 14.5,
        fontWeight: FontWeight.w700,
      ),
      unselectedLabelStyle: TextStyle(
        fontFamily: AppText.fontFamily,
        fontFamilyFallback: AppText.fontFamilyFallback,
        fontSize: 14.5,
        fontWeight: FontWeight.w600,
      ),
      overlayColor: WidgetStateProperty.all(Colors.transparent),
      tabs: [
        Tab(text: context.l10n.modeStreaming),
        Tab(text: context.l10n.modeManga),
        Tab(text: context.l10n.modeNovel),
      ],
    );

    final tabView = TabBarView(
      controller: _tab,
      children: [
        _list<HistoryEntry>(
          entries: _matching(_anime),
          hasMore: _watch.hasMoreCloudPages(),
          loadingMore: _loadingAnimeMore,
          onLoadMore: _loadMoreAnime,
          tsMs: (e) => e.updatedAt,
          row: (e, i, n) => isTv
              ? _HistoryRow(
                  entry: e,
                  onTap: () => _resume(e),
                  onLongPress: () => _showInfo(e),
                  onRemove: () => _remove(e),
                )
              : _phoneRow(
                  e,
                  i,
                  n,
                  detail: _watchedLabel(e),
                  picture: _WidePicture(entry: e),
                  onOpen: () => _resume(e),
                  onMenu: () => _showInfo(e),
                ),
          empty: _EmptyState(
            icon: Icons.history_rounded,
            title: context.l10n.nothingWatchedYet,
            subtitle: context.l10n.showsYouWatchWillAppearHere,
          ),
        ),
        _list<ReadEntry>(
          entries: _matching(_manga),
          hasMore: _read.hasMoreCloudPages(ProviderType.manga),
          loadingMore: _loadingMangaMore,
          onLoadMore: () => _loadMoreReading(ProviderType.manga),
          tsMs: (e) => e.updatedMs,
          row: _readRow,
          empty: _EmptyState(
            icon: Icons.auto_stories_outlined,
            title: context.l10n.nothingReadYet,
            subtitle: context.l10n.mangaYouReadWillAppearHere,
          ),
        ),
        _list<ReadEntry>(
          entries: _matching(_novel),
          hasMore: _read.hasMoreCloudPages(ProviderType.novel),
          loadingMore: _loadingNovelMore,
          onLoadMore: () => _loadMoreReading(ProviderType.novel),
          tsMs: (e) => e.updatedMs,
          row: _readRow,
          empty: _EmptyState(
            icon: Icons.menu_book_outlined,
            title: context.l10n.nothingReadYet,
            subtitle: context.l10n.novelsYouReadWillAppearHere,
          ),
        ),
      ],
    );

    if (isTv) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          automaticallyImplyLeading: widget.showBack,
          backgroundColor: AppColors.bg,
          surfaceTintColor: Colors.transparent,
          title: Text(context.l10n.history),
          actions: [
            if (_activeNotEmpty)
              IconButton(
                tooltip: context.l10n.clearAll,
                icon: const Icon(Icons.delete_sweep_outlined),
                onPressed: _clearActiveTab,
              ),
          ],
          bottom: tvTabBar,
        ),
        body: tabView,
      );
    }

    final page = Scaffold(
      backgroundColor: AppColors.bg,
      body: Column(
        children: [
          if (_selecting)
            _selectionBar()
          else
            ValueListenableBuilder<double>(
              valueListenable: _scrollOffset,
              builder: (context, offset, _) => FloatingGlassHeaderBar(
                title: context.l10n.history,
                showBack: widget.showBack,
                scrollProgress: (offset / 48.0).clamp(0.0, 1.0),
                actions: [
                  if (_activeNotEmpty || _searching)
                    FloatingGlassClusterAction(
                      icon: _searching
                          ? Icons.close_rounded
                          : Icons.search_rounded,
                      iconSize: 20,
                      tooltip: _searching
                          ? context.l10n.close
                          : context.l10n.search,
                      onPressed: _toggleSearch,
                    ),
                  if (_activeNotEmpty)
                    FloatingGlassClusterAction(
                      icon: Icons.checklist_rounded,
                      iconSize: 20,
                      tooltip: context.l10n.historySelect,
                      onPressed: _enterSelect,
                    ),
                ],
              ),
            ),
          if (_searching) _searchField(),
          sourcesTabBar([
            context.l10n.modeStreaming,
            context.l10n.modeManga,
            context.l10n.modeNovel,
          ], controller: _tab),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.metrics.axis == Axis.vertical) {
                  final next = notification.metrics.pixels.clamp(0.0, 120.0);
                  if (next != _scrollOffset.value) {
                    _scrollOffset.value = next;
                  }
                }
                return false;
              },
              child: Stack(
                children: [
                  tabView,
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: ValueListenableBuilder<double>(
                      valueListenable: _scrollOffset,
                      builder: (context, offset, _) => FloatingGlassTopScrim(
                        scrollProgress: (offset / 48.0).clamp(0.0, 1.0),
                        height: 18,
                        featherOnly: true,
                        color: AppColors.bg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return PopScope(
      // Back leaves select mode first, instead of leaving the screen.
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !shellTookBack) _exitSelect();
      },
      child: page,
    );
  }

  /// Replaces the header while selecting, like the one in My List: ✕, how
  /// many, Select all, Remove.
  Widget _selectionBar() {
    final l10n = context.l10n;
    final n = _picked.length;
    final shown = _shown;
    final allOn =
        shown.isNotEmpty && shown.every((e) => _picked.containsKey(_keyOf(e)));
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
        child: Container(
          padding: const EdgeInsetsDirectional.fromSTEB(8, 6, 8, 6),
          decoration: BoxDecoration(
            color: AppColors.surface.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
          ),
          child: Row(
            children: [
              IconButton.filled(
                tooltip: l10n.cancel,
                onPressed: _exitSelect,
                style: _barButton(AppColors.surface2, AppColors.accent),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '$n ${l10n.selected}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.title.copyWith(fontSize: 15.5),
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  for (final e in shown) {
                    allOn ? _picked.remove(_keyOf(e)) : _picked[_keyOf(e)] = e;
                  }
                }),
                style: TextButton.styleFrom(
                  backgroundColor: AppColors.accentSoft,
                  foregroundColor: AppColors.accent,
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: const StadiumBorder(),
                  textStyle: AppText.caption.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: Text(allOn ? l10n.historyDeselectAll : l10n.selectAll),
              ),
              const SizedBox(width: 4),
              IconButton.filled(
                tooltip: l10n.remove,
                onPressed: n == 0
                    ? null
                    // Everything here, but there is older history in the cloud
                    // that would only scroll back in: clear that too.
                    : allOn && _query.trim().isEmpty && _hasMore(_shownIndex)
                    ? _clearActiveTab
                    : () => _removeWithUndo(_picked.values.toList()),
                style: _barButton(
                  Colors.redAccent.withValues(alpha: 0.18),
                  Colors.redAccent,
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }

  ButtonStyle _barButton(Color background, Color foreground) =>
      IconButton.styleFrom(
        backgroundColor: background,
        foregroundColor: foreground,
        disabledBackgroundColor: AppColors.surface2,
        disabledForegroundColor: AppColors.textTertiary,
        fixedSize: const Size.square(36),
        minimumSize: Size.zero,
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );

  /// The search field under the header, like the one in My List.
  Widget _searchField() => Container(
    height: 42,
    margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
    padding: const EdgeInsetsDirectional.only(start: 14),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(21),
    ),
    child: Row(
      children: [
        const Icon(
          Icons.search_rounded,
          size: 18,
          color: AppColors.textSecondary,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: TextField(
            controller: _searchController,
            autofocus: true,
            style: AppText.body.copyWith(color: AppColors.textPrimary),
            cursorColor: AppColors.accent,
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: context.l10n.search2,
              hintStyle: AppText.body,
            ),
            onChanged: (v) {
              setState(() => _query = v);
              unawaited(_loadForSearch());
            },
          ),
        ),
        if (_query.isNotEmpty)
          IconButton(
            tooltip: context.l10n.clear,
            icon: const Icon(
              Icons.clear_rounded,
              size: 18,
              color: AppColors.textSecondary,
            ),
            onPressed: () => setState(() {
              _query = '';
              _searchController.clear();
            }),
          ),
      ],
    ),
  );

  // ── Phone rows ────────────────────────────────────────────────────────────

  Widget _phoneRow(
    Object e,
    int index,
    int count, {
    required String detail,
    required Widget picture,
    required VoidCallback onOpen,
    required VoidCallback onMenu,
  }) {
    final picked = _picked.containsKey(_keyOf(e));
    return Opacity(
      key: ValueKey(_keyOf(e)),
      opacity: _selecting && !picked ? 0.55 : 1,
      child: LocalPiece(
        index: index,
        count: count,
        leading: picture,
        title: _titleOf(e),
        subtitle: detail,
        badge: _selecting ? _Tick(on: picked) : null,
        onTap: _selecting ? () => _togglePick(e) : onOpen,
        onMenu: _selecting ? null : onMenu,
      ),
    );
  }

  Widget _readRow(ReadEntry e, int index, int count) => _isTv
      ? _ReadRow(
          entry: e,
          onTap: () => _resumeRead(e),
          onLongPress: () => _showReadInfo(e),
          onRemove: () => _removeRead(e),
        )
      : _phoneRow(
          e,
          index,
          count,
          detail: _readLabel(e),
          picture: _Cover(
            url: e.cover,
            headers: e.coverHeaders,
            progress: e.total > 0 && !e.finished ? e.pos / e.total : 0,
            width: 52,
            height: 76,
            radius: 10,
          ),
          onOpen: () => _resumeRead(e),
          onMenu: () => _showReadInfo(e),
        );

  String _watchedLabel(HistoryEntry e) {
    final l10n = context.l10n;
    final ep = e.episodeNumber != null
        ? l10n.episodeLabel(e.episodeNumber!.toInt())
        : null;
    final left = e.finished
        ? l10n.historyFinished
        : formatContinueRemaining(
            l10n,
            position: e.position,
            duration: e.duration,
          );
    return [?ep, ?left].join('  ·  ');
  }

  String _readLabel(ReadEntry e) {
    final l10n = context.l10n;
    final ch = e.chapterNumber != null
        ? l10n.chapterLabel(e.chapterNumber!.toInt())
        : null;
    final at = e.total <= 0
        ? null
        : e.finished
        ? l10n.historyFinished
        // Novels keep how far down the chapter you are, out of 1000.
        : e.total == 1000
        ? l10n.percentRead(e.pos ~/ 10)
        : l10n.historyPageOf(e.pos + 1, e.total);
    return [?ch, ?at].join('  ·  ');
  }

  /// Day-grouped list for one tab. [tsMs] pulls the epoch-ms timestamp off an
  /// entry so anime ([HistoryEntry.updatedAt]) and reading
  /// ([ReadEntry.updatedMs]) share this scaffolding.
  Widget _list<T>({
    required List<T> entries,
    required bool hasMore,
    required bool loadingMore,
    required Future<void> Function() onLoadMore,
    required int Function(T) tsMs,
    required Widget Function(T entry, int index, int count) row,
    required Widget empty,
  }) {
    final groups = _groupBy(context, entries, tsMs);
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (hasMore &&
            notification.metrics.extentAfter < 320 &&
            (notification is ScrollUpdateNotification ||
                notification is ScrollEndNotification)) {
          unawaited(onLoadMore());
        }
        return false;
      },
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(
          top: 4,
          bottom: MediaQuery.paddingOf(context).bottom,
        ),
        itemCount: (groups.isEmpty ? 1 : groups.length) + (hasMore ? 1 : 0),
        itemBuilder: (_, gi) {
          if (groups.isEmpty) {
            if (gi == 0) {
              return SizedBox(
                height: MediaQuery.sizeOf(context).height * 0.65,
                child: _query.trim().isEmpty
                    ? empty
                    : Center(
                        child: Text(
                          context.l10n.noResults,
                          style: AppText.body,
                        ),
                      ),
              );
            }
            return _HistoryLoadMore(loading: loadingMore);
          }
          if (gi == groups.length) {
            return _HistoryLoadMore(loading: loadingMore);
          }
          final g = groups[gi];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                child: Text(
                  g.label,
                  style: TextStyle(
                    fontFamily: AppText.fontFamily,
                    fontFamilyFallback: AppText.fontFamilyFallback,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                    color: AppColors.accent,
                  ),
                ),
              ),
              for (final (i, e) in g.entries.indexed)
                row(e, i, g.entries.length),
            ],
          );
        },
      ),
    );
  }

  // ── Day grouping ──────────────────────────────────────────────────────────
  List<_DayGroup<T>> _groupBy<T>(
    BuildContext context,
    List<T> entries,
    int Function(T) tsMs,
  ) {
    final out = <_DayGroup<T>>[];
    String? current;
    for (final e in entries) {
      final label = _dayLabel(
        context,
        DateTime.fromMillisecondsSinceEpoch(tsMs(e)),
      );
      if (label != current) {
        out.add(_DayGroup(label, []));
        current = label;
      }
      out.last.entries.add(e);
    }
    return out;
  }
}

class _DayGroup<T> {
  _DayGroup(this.label, this.entries);
  final String label;
  final List<T> entries;
}

String _dayLabel(BuildContext context, DateTime d) {
  final l10n = context.l10n;
  final locale = Localizations.localeOf(context).toString();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return l10n.relativeToday;
  if (diff == 1) return l10n.relativeYesterday;
  if (diff < 7) return DateFormat.E(locale).format(day);
  if (day.year == now.year) {
    return DateFormat('EEE, MMM d', locale).format(day);
  }
  return DateFormat('EEE, MMM d, yyyy', locale).format(day);
}

String _clockTime(BuildContext context, DateTime d) {
  final locale = Localizations.localeOf(context).toString();
  return DateFormat.jm(locale).format(d);
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.entry,
    required this.onTap,
    required this.onLongPress,
    required this.onRemove,
  });

  final HistoryEntry entry;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final time = _clockTime(
      context,
      DateTime.fromMillisecondsSinceEpoch(e.updatedAt),
    );
    final ep = e.episodeNumber != null
        ? context.l10n.episodeLabel(e.episodeNumber!.toInt())
        : null;
    final subtitle = [?ep, time].join('  ·  ');
    return _RowShell(
      title: e.showTitle,
      subtitle: subtitle,
      cover: e.cover,
      headers: e.coverHeaders,
      progress: e.progress,
      onTap: onTap,
      onLongPress: onLongPress,
      onRemove: onRemove,
    );
  }
}

class _ReadRow extends StatelessWidget {
  const _ReadRow({
    required this.entry,
    required this.onTap,
    required this.onLongPress,
    required this.onRemove,
  });

  final ReadEntry entry;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final time = _clockTime(
      context,
      DateTime.fromMillisecondsSinceEpoch(e.updatedMs),
    );
    final ch = e.chapterNumber != null
        ? context.l10n.chapterLabel(e.chapterNumber!.toInt())
        : null;
    final subtitle = [?ch, time].join('  ·  ');
    final progress = e.total > 0 ? (e.pos / e.total).clamp(0.0, 1.0) : 0.0;
    return _RowShell(
      title: e.title,
      subtitle: subtitle,
      cover: e.cover,
      // ReadEntry stores only a plain cover URL (no per-source headers) — same
      // as the Home Continue Reading card.
      headers: null,
      progress: progress,
      onTap: onTap,
      onLongPress: onLongPress,
      onRemove: onRemove,
    );
  }
}

/// Shared row chrome for both anime and reading history: cover + progress on
/// the left, title/subtitle in the middle, ✕ on the right.
class _RowShell extends StatelessWidget {
  const _RowShell({
    required this.title,
    required this.subtitle,
    required this.cover,
    required this.headers,
    required this.progress,
    required this.onTap,
    required this.onRemove,
    this.onLongPress,
  });

  final String title;
  final String subtitle;
  final String? cover;
  final Map<String, String>? headers;
  final double progress;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      splashColor: AppColors.accent.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Row(
          children: [
            _Cover(url: cover, headers: headers, progress: progress),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.headline.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: context.l10n.remove,
              icon: const Icon(
                Icons.close_rounded,
                color: AppColors.textTertiary,
                size: 20,
              ),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

/// Rounded cover thumbnail with a thin progress bar pinned to its base.
class _Cover extends StatelessWidget {
  const _Cover({
    required this.url,
    required this.headers,
    required this.progress,
    this.width = 48,
    this.height = 72,
    this.radius = 8,
  });

  final String? url;
  final Map<String, String>? headers;
  final double progress;
  final double width, height, radius;

  @override
  Widget build(BuildContext context) {
    final p = progress.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (url == null || url!.isEmpty)
              ColoredBox(color: AppColors.surface2)
            else
              Image(
                // Some sources' covers only load through their own client.
                // Decoded at the size shown rather than cached full-res.
                image: ResizeImage(
                  nativeCoverProvider(url!, headers),
                  width: (width * 3).round(),
                ),
                fit: BoxFit.cover,
                // Holds the cover until the wide picture is ready.
                gaplessPlayback: true,
                errorBuilder: (_, _, _) =>
                    ColoredBox(color: AppColors.surface2),
              ),
            if (p > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 3,
                child: Row(
                  // A box with no child is flat unless stretched.
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: (p * 1000).round(),
                      child: ColoredBox(color: AppColors.accent),
                    ),
                    Expanded(
                      flex: ((1.0 - p) * 1000).round(),
                      child: const ColoredBox(color: AppColors.hairline),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The select mode circle, ticked or not.
class _Tick extends StatelessWidget {
  const _Tick({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) => Semantics(
    checked: on,
    child: Container(
      width: 24,
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: on ? AppColors.accent : Colors.transparent,
        border: Border.all(
          color: on ? AppColors.accent : AppColors.textSecondary,
          width: 2,
        ),
      ),
      child: on
          ? const Icon(Icons.check_rounded, size: 15, color: Colors.black)
          : null,
    ),
  );
}

/// The title a season belongs to: a picture search knows "Show", rarely
/// "Show: Season 2 - Subtitle" or "Show (Dub)".
@visibleForTesting
String historyPictureTitle(String title) {
  final base = title
      .replaceFirst(
        RegExp(
          r'[\s:,\-–]*\b(season\s*\d+|\d+(st|nd|rd|th)\s+season|part\s*\d+|cour\s*\d+)\b.*$',
          caseSensitive: false,
        ),
        '',
      )
      .replaceFirst(RegExp(r'\s*[(\[].*$'), '')
      .trim();
  return base.isEmpty ? title : base;
}

/// A wide picture of the show, the one Home's banner uses. The cover stands in
/// until it's found, and stays when there is none.
class _WidePicture extends StatefulWidget {
  const _WidePicture({required this.entry});

  final HistoryEntry entry;

  @override
  State<_WidePicture> createState() => _WidePictureState();
}

class _WidePictureState extends State<_WidePicture> {
  /// One lookup at a time, so a long list doesn't flood the service.
  static Future<void> _queue = Future.value();

  String? _url;

  @override
  void initState() {
    super.initState();
    _find();
  }

  @override
  void didUpdateWidget(_WidePicture old) {
    super.didUpdateWidget(old);
    if (old.entry.showTitle != widget.entry.showTitle) {
      _url = null;
      _find();
    }
  }

  void _find() {
    if (!sl.isRegistered<TitleLogoService>()) return;
    final e = widget.entry;
    final z = ZmodeIds.parseShow(e.showUrl);
    final item = MediaItem(
      id: e.showId,
      title: historyPictureTitle(e.showTitle),
      url: e.showUrl,
      // An anime lookup prefers a series over a film of the same name, which is
      // wrong for a film. Only its length gives one away here.
      type: z?.kind == ZKind.movie || e.duration.inMinutes >= 60
          ? ProviderType.movie
          : ProviderType.anime,
      sourceId: e.sourceId,
      tmdbId: z != null && z.id.startsWith('tmdb:')
          ? int.tryParse(z.id.substring(5))
          : null,
      tmdbIsTv: z?.kind == ZKind.tv,
    );
    _queue = _queue
        .then((_) async {
          if (!mounted || widget.entry.showId != e.showId) return;
          final url = await sl<TitleLogoService>().bannerFor(item);
          if (url == null || !mounted || widget.entry.showId != e.showId) {
            return;
          }
          // It's a full-size picture; the row needs a small one.
          setState(() => _url = url.replaceFirst('/original/', '/w300/'));
        })
        .catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    return _Cover(
      url: _url ?? e.cover,
      headers: _url == null ? e.coverHeaders : null,
      progress: e.finished ? 0 : e.progress,
      width: 112,
      height: 66,
      radius: 10,
    );
  }
}

class _HistoryLoadMore extends StatelessWidget {
  const _HistoryLoadMore({required this.loading});

  final bool loading;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    child: loading
        ? const Center(
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : const SizedBox.shrink(),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 56,
              color: AppColors.textTertiary.withValues(alpha: 0.6),
            ),
            const SizedBox(height: 16),
            Text(title, style: AppText.headline.copyWith(fontSize: 16)),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: AppText.caption.copyWith(color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
