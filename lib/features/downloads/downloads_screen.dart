import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../core/cache/app_image_cache.dart';
import '../../core/ui/dock_visibility.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/settings_widgets.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/download/chapter_download_store.dart';
import '../../core/download/download_manager.dart';
import '../../core/download/download_prefs.dart';
import '../../core/download/download_record.dart';
import '../../core/download/local_videos.dart';
import '../../core/mode/content_mode.dart';
import '../../core/models/episode.dart';
import '../../core/models/video_source.dart';
import '../../core/playback/resume_store.dart';
import '../../core/torrent/torrent_download_service.dart';
import '../../core/playback/watch_history.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/states.dart';
import '../../core/ui/poster_card.dart' show posterGridColumns;
import '../../l10n/l10n.dart';
import '../settings/download_location_screen.dart';
import '../settings/download_settings_screen.dart';
import '../player/episode_player_route.dart';
import '../player/player_screen.dart';
import '../player/tv_playback_launch.dart';
import '../sources/sources_ui.dart' show SourcesTabReveal;
import 'downloaded_episode_playback.dart';
import 'chapter_downloads_screen.dart';
import 'downloads_screen_tv.dart';
import 'download_library_widgets.dart';
import 'download_row.dart';
import 'local_list_ui.dart';
import 'choose_download_folder.dart';
import 'local_tab.dart';

/// Poster library for saved shows, opening the existing episode controls.
class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key, this.showBack = true});

  /// False when shown as a dock tab — see [settingsAppBar].
  final bool showBack;

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _searching = false;
  int _tab = 0;

  /// The phone's own videos. Only Android phones have the tab.
  final bool _hasLocal = sl.isRegistered<LocalVideoLibrary>();
  late final TabController _tabs;
  final ValueNotifier<double> _scrollOffset = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: _hasLocal ? 4 : 3, vsync: this)
      ..addListener(_onTabChanged);
    WidgetsBinding.instance.addObserver(this);
    _prune();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabs.removeListener(_onTabChanged);
    _tabs.dispose();
    _searchCtrl.dispose();
    _scrollOffset.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from a file manager (where a file may have been deleted) →
    // reconcile the list with disk. This is the case initState alone missed.
    // Also pick up HLS jobs the background service finished while away, so a
    // download that hit 100% off-screen finalizes now instead of stalling.
    if (state == AppLifecycleState.resumed) {
      _prune();
      unawaited(sl<DownloadManager>().reconcileBackgroundResults());
    }
  }

  /// Drop downloads whose file was deleted outside the app. Non-blocking.
  void _prune() {
    unawaited(sl<DownloadManager>().pruneMissing());
    if (sl.isRegistered<ChapterDownloadStore>()) {
      unawaited(sl<ChapterDownloadStore>().pruneMissing());
    }
  }

  void _toggleSearch() => setState(() {
    _searching = !_searching;
    if (!_searching) {
      _searchCtrl.clear();
      _query = '';
    }
  });

  Widget _header() {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: ValueListenableBuilder<double>(
        valueListenable: _scrollOffset,
        builder: (context, offset, _) {
          final progress = (offset / 48.0).clamp(0.0, 1.0);
          return FloatingGlassMotion(
            scrollProgress: progress,
            child: FloatingGlassPill(
              height: null,
              borderRadius: 26,
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              scrollProgress: progress,
              child: Row(
                children: [
                  if (widget.showBack)
                    IconButton(
                      style: IconButton.styleFrom(
                        fixedSize: const Size.square(36),
                        minimumSize: const Size.square(36),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).backButtonTooltip,
                      icon: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        size: 18,
                      ),
                      onPressed: _searching
                          ? _toggleSearch
                          : () => Navigator.of(context).maybePop(),
                    )
                  else
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12),
                      child: Icon(Icons.download_rounded, size: 22),
                    ),
                  Expanded(
                    child: _searching
                        ? _searchField()
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                l10n.downloads,
                                style: AppText.headline.copyWith(
                                  fontSize: 15.5,
                                ),
                              ),
                              Text(
                                l10n.downloadsSubtitleTv,
                                style: AppText.caption.copyWith(fontSize: 11),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                  ),
                  _headerButton(
                    icon: _searching
                        ? Icons.close_rounded
                        : Icons.search_rounded,
                    tooltip: l10n.search,
                    onTap: _toggleSearch,
                  ),
                  const SizedBox(width: 8),
                  _headerButton(
                    icon: Icons.tune_rounded,
                    tooltip: l10n.downloadSettings,
                    onTap: _openDownloadSettings,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _headerButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    icon: Icon(icon, size: 18),
    color: AppColors.accent,
    style: IconButton.styleFrom(
      backgroundColor: AppColors.surface2,
      fixedSize: const Size.square(36),
      minimumSize: const Size.square(36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );

  /// "Saving to: `folder` · Change" — surfaces the download location right here
  /// (opens the existing picker) instead of only burying it in Settings.
  Widget _locationHeader() {
    final l10n = context.l10n;
    final prefs = sl<DownloadPrefs>();
    final label = downloadDestinationLabel(
      keepPrivate: prefs.keepPrivate,
      locationLabel: prefs.locationLabel,
      publicFallback: defaultDownloadFolder(l10n),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
      child: Row(
        children: [
          const Icon(
            Icons.folder_outlined,
            size: 18,
            color: AppColors.textSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: AppText.caption.copyWith(fontSize: 11),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const DownloadLocationScreen(),
                ),
              );
              if (mounted) setState(() {}); // refresh the shown folder
            },
            child: Text(
              l10n.change,
              style: AppText.body.copyWith(
                color: AppColors.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _openDownloadSettings() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (_) => const DownloadSettingsScreen(asSheet: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (sl<AppMode>().isTv) {
      return DownloadsScreenTv(resume: sl<ResumeStore>());
    }
    final manager = sl<DownloadManager>();
    final store = sl<ChapterDownloadStore>();
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: ListenableBuilder(
        listenable: manager,
        builder: (context, _) {
          final groups = manager.byShow;
          return SafeArea(
            bottom: false,
            child: Column(
              children: [
                _header(),
                _chapterLinks(store),
                // Local files aren't saved there.
                SourcesTabReveal(
                  controller: _tabs,
                  tabs: const {0, 1, 2},
                  slide: true,
                  // Changes when a folder is chosen from the empty page too.
                  child: ValueListenableBuilder<bool>(
                    valueListenable: readingDownloadFolder,
                    builder: (_, _, _) => _locationHeader(),
                  ),
                ),
                Expanded(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      if (notification.metrics.axis == Axis.vertical) {
                        final next = notification.metrics.pixels.clamp(
                          0.0,
                          120.0,
                        );
                        if (next != _scrollOffset.value) {
                          _scrollOffset.value = next;
                        }
                      }
                      return false;
                    },
                    child: Stack(
                      children: [
                        TabBarView(
                          controller: _tabs,
                          children: [
                            DownloadEntrance(
                              child: groups.isEmpty
                                  ? EmptyDownloads(
                                      icon: Icons.download_outlined,
                                      message: context
                                          .l10n
                                          .episodesYouDownloadAppearHere,
                                    )
                                  : _list(groups, manager),
                            ),
                            for (final mode in const [
                              ContentMode.manga,
                              ContentMode.novel,
                            ])
                              DownloadEntrance(
                                key: ValueKey(mode),
                                child: ChapterDownloadsScreen(
                                  key: PageStorageKey(mode),
                                  mode: mode,
                                  embedded: true,
                                  query: _query,
                                ),
                              ),
                            if (_hasLocal)
                              DownloadEntrance(
                                child: LocalTab(query: _query),
                              ),
                          ],
                        ),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: ValueListenableBuilder<double>(
                            valueListenable: _scrollOffset,
                            builder: (context, offset, _) =>
                                FloatingGlassTopScrim(
                                  scrollProgress: (offset / 48.0).clamp(
                                    0.0,
                                    1.0,
                                  ),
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
        },
      ),
    );
  }

  // Chapter counts update independently of the video library.
  Widget _chapterLinks(ChapterDownloadStore store) {
    return ValueListenableBuilder<Box<Map>>(
      valueListenable: store.listenable(),
      builder: (context, box, _) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: TabBar(
          controller: _tabs,
          labelColor: AppColors.accent,
          unselectedLabelColor: AppColors.textSecondary,
          labelStyle: AppText.body.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
          unselectedLabelStyle: AppText.body.copyWith(fontSize: 13),
          labelPadding: const EdgeInsets.symmetric(horizontal: 4),
          indicatorColor: AppColors.accent,
          indicatorWeight: 2,
          indicatorSize: TabBarIndicatorSize.label,
          dividerColor: AppColors.hairline,
          tabs: [
            Tab(height: 34, text: context.l10n.episodes),
            for (final mode in const [ContentMode.manga, ContentMode.novel])
              Tab(
                height: 34,
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: mode == ContentMode.novel
                            ? context.l10n.novels
                            : context.l10n.modeManga,
                      ),
                      if (store.countDone(mode) > 0)
                        TextSpan(
                          text: '  ${store.countDone(mode)}',
                          style: const TextStyle(fontSize: 10),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (_hasLocal) Tab(height: 34, text: context.l10n.localTab),
          ],
        ),
      ),
    );
  }

  void _onTabChanged() {
    if (_tab == _tabs.index) return;
    setState(() {
      _tab = _tabs.index;
      _query = '';
      _searchCtrl.clear();
    });
  }

  Widget _searchField() => TextField(
    controller: _searchCtrl,
    autofocus: true,
    onChanged: (value) => setState(() => _query = value),
    style: AppText.body.copyWith(fontSize: 13, color: AppColors.textPrimary),
    decoration: InputDecoration(
      isDense: true,
      hintText: context.l10n.searchDownloads,
      hintStyle: AppText.body.copyWith(
        fontSize: 13,
        color: AppColors.textTertiary,
      ),
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      contentPadding: const EdgeInsets.symmetric(vertical: 8),
    ),
  );

  Widget _list(
    Map<String, List<DownloadRecord>> groups,
    DownloadManager manager,
  ) {
    final q = _query.trim().toLowerCase();
    final done = manager.all.where((r) => r.status == DownloadStatus.done);
    final totalBytes = done.fold<int>(0, (s, r) => s + r.bytesTotal);
    final shown =
        <
          ({
            String id,
            List<DownloadRecord> records,
            List<DownloadRecord> episodes,
          })
        >[];
    for (final entry in groups.entries) {
      if (entry.value.isEmpty) continue;
      final records = [
        ...entry.value,
      ]..sort((a, b) => (a.episodeNumber ?? 0).compareTo(b.episodeNumber ?? 0));
      final showMatch = records.first.showTitle.toLowerCase().contains(q);
      final episodes = q.isEmpty || showMatch
          ? records
          : records.where((r) => _episodeSearchText(r).contains(q)).toList();
      if (episodes.isNotEmpty) {
        shown.add((id: entry.key, records: records, episodes: episodes));
      }
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = posterGridColumns(context);
        final cellWidth =
            (constraints.maxWidth - 32 - 12 * (columns - 1)) / columns;
        final textHeight = MediaQuery.textScalerOf(context).scale(12);
        return CustomScrollView(
          key: const PageStorageKey('downloads-grid'),
          slivers: [
            SliverToBoxAdapter(
              child: _summaryStrip(count: done.length, bytes: totalBytes),
            ),
            if (shown.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  icon: Icons.search_off_rounded,
                  message: context.l10n.noDownloadsMatchYourSearch,
                ),
              )
            else ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 16,
                    mainAxisExtent: cellWidth * 1.5 + textHeight * 6.5,
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final group = shown[index];
                    return _DownloadPoster(
                      records: group.records,
                      onOpen: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => _DownloadedShowScreen(
                            showId: group.id,
                            query: _query,
                          ),
                        ),
                      ),
                      onDelete: () =>
                          _confirmDeleteShow(context, group.records, manager),
                    );
                  }, childCount: shown.length),
                ),
              ),
            ],
            SliverToBoxAdapter(
              child: SizedBox(
                height: MediaQuery.paddingOf(context).bottom + 16,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _summaryStrip({required int count, required int bytes}) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
    child: Text(
      context.l10n.downloadedSummary(count, fmtDownloadSize(bytes)),
      style: AppText.caption.copyWith(fontSize: 11),
    ),
  );
}

/// Lowercased text a download is matched against when searching.
String _episodeSearchText(DownloadRecord r) {
  final n = r.episodeNumber?.toInt();
  return 'e${n ?? ''} ${r.episodeTitle}'.toLowerCase();
}

class _DownloadPoster extends StatelessWidget {
  const _DownloadPoster({
    required this.records,
    required this.onOpen,
    required this.onDelete,
  });

  final List<DownloadRecord> records;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final head = records.first;
    final done = records.where((r) => r.status == DownloadStatus.done);
    final bytes = done.fold<int>(0, (sum, r) => sum + r.bytesTotal);
    final pending = records.where((r) => r.status != DownloadStatus.done);
    final active = pending.where((r) => r.status == DownloadStatus.downloading);
    final current = active.isNotEmpty
        ? active.first
        : (pending.isEmpty ? null : pending.first);
    final status = switch (current?.status) {
      DownloadStatus.downloading => l10n.downloadProgressPercent(
        (current!.progress * 100).round(),
      ),
      DownloadStatus.paused => l10n.downloadPausedProgress(
        (current!.progress * 100).round(),
      ),
      DownloadStatus.finalizing => l10n.downloadFinalizing,
      DownloadStatus.queued => l10n.downloadQueued,
      DownloadStatus.waitingForNetwork => l10n.offlineTitle,
      DownloadStatus.retrying => l10n.downloadPreparing,
      DownloadStatus.resolving => l10n.downloadPreparing,
      DownloadStatus.failed => l10n.downloadFailedStatus,
      DownloadStatus.unsupported => l10n.notAvailableOfflineYet,
      DownloadStatus.canceled => l10n.downloadCanceled,
      _ => null,
    };
    return DownloadLibraryPoster(
      title: head.showTitle,
      heroTag: ('download-video', head.showId),
      cover: head.cover,
      coverHeaders: head.coverHeaders,
      countLabel: '${done.length}/${records.length}',
      sizeLabel: fmtDownloadSize(bytes),
      status: status,
      progress:
          current?.status == DownloadStatus.downloading ||
              current?.status == DownloadStatus.paused
          ? current!.progress
          : null,
      isDownloading: active.isNotEmpty,
      onOpen: onOpen,
      onDelete: onDelete,
      deleteTooltip: l10n.deleteAllEpisodesTooltip,
    );
  }
}

Future<void> _confirmDeleteShow(
  BuildContext context,
  List<DownloadRecord> records,
  DownloadManager manager,
) async {
  final l10n = context.l10n;
  final ok = await AppDialog.confirm(
    context,
    title: l10n.deleteAllDownloads,
    message: l10n.removeAllEpisodesOfShow(
      records.length,
      records.first.showTitle,
    ),
    confirmLabel: l10n.deleteAll,
    destructive: true,
  );
  if (ok == true) await manager.deleteAll(records);
}

class _DownloadedShowScreen extends StatefulWidget {
  const _DownloadedShowScreen({required this.showId, required this.query});
  final String showId;
  final String query;

  @override
  State<_DownloadedShowScreen> createState() => _DownloadedShowScreenState();
}

class _DownloadedShowScreenState extends State<_DownloadedShowScreen> {
  final Set<String> _selected = {};
  bool _selecting = false;
  bool _busy = false;

  void _clearSelection() {
    if (_busy) return;
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggleSelection(String id) {
    if (_busy) return;
    setState(() {
      _selecting = true;
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  Future<void> _deleteSelected(List<DownloadRecord> selected, int total) async {
    if (_busy || selected.isEmpty) return;
    final l10n = context.l10n;
    try {
      final confirmed = await AppDialog.confirm(
        context,
        title: l10n.delete,
        message:
            '${l10n.selectedEpisodesOfTotal(selected.length, total)}\n${selected.first.showTitle}',
        confirmLabel: l10n.delete,
        destructive: true,
      );
      if (!confirmed || !mounted || _busy) return;
      setState(() => _busy = true);
      final manager = sl<DownloadManager>();
      final ids = selected.map((r) => r.id).toSet();
      // Refresh records after the dialog: active downloads may have finished.
      await manager.deleteAll(
        manager.all.where((r) => ids.contains(r.id)).toList(),
      );
      if (mounted) {
        setState(() {
          _selected.clear();
          _selecting = false;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _rows(List<DownloadRecord> records, DownloadManager manager) =>
      SliverList.builder(
        itemCount: records.length,
        itemBuilder: (context, index) {
          final record = records[index];
          return DownloadTile(
            key: ValueKey(record.id),
            record: record,
            manager: manager,
            resume: sl<ResumeStore>(),
            compact: true,
            index: index,
            count: records.length,
            selected: _selected.contains(record.id),
            onSelect: _selecting ? () => _toggleSelection(record.id) : null,
            onLongPress: () => _toggleSelection(record.id),
          );
        },
      );

  /// The speed of everything here, and one button for the lot.
  Widget _pendingHeading(
    List<DownloadRecord> pending,
    DownloadManager manager,
  ) {
    final l10n = context.l10n;
    final running = pending
        .where(
          (r) =>
              r.isActive &&
              r.status != DownloadStatus.paused &&
              r.status != DownloadStatus.finalizing,
        )
        .toList();
    final paused = pending
        .where((r) => r.status == DownloadStatus.paused)
        .toList();
    final speed = running
        .where((r) => r.status == DownloadStatus.downloading)
        .fold<double>(0, (sum, r) => sum + _speedOf(manager, r));
    return DownloadGroupHeading(
      pending.any((r) => r.isActive)
          ? l10n.downloadingSection
          : l10n.downloadFailedStatus,
      detail: speed > 0 ? _speedLabel(l10n, speed) : null,
      action: _selecting
          ? null
          : running.isNotEmpty
          ? l10n.downloadPauseAll
          : paused.isNotEmpty
          ? l10n.downloadResumeAll
          : null,
      onAction: () => unawaited(
        running.isNotEmpty
            ? _pauseAll(running, manager)
            : _resumeAll(paused, manager),
      ),
    );
  }

  Future<void> _pauseAll(
    List<DownloadRecord> running,
    DownloadManager manager,
  ) async {
    // Waiting ones first, or pausing a running one lets the next start.
    bool waiting(DownloadRecord r) => r.status != DownloadStatus.downloading;
    for (final r in [
      ...running.where(waiting),
      ...running.where((r) => !waiting(r)),
    ]) {
      await manager.pause(r);
    }
  }

  Future<void> _resumeAll(
    List<DownloadRecord> paused,
    DownloadManager manager,
  ) async {
    for (final id in paused.map((r) => r.id).toList()) {
      // Look again each time: it may have been deleted or finished meanwhile,
      // and resuming an old copy would bring it back.
      final now = manager.all.where((r) => r.id == id).firstOrNull;
      if (now?.status == DownloadStatus.paused) await manager.resume(now!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = sl<DownloadManager>();
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) {
        final records = [...?manager.byShow[widget.showId]]
          ..sort(
            (a, b) => (a.episodeNumber ?? 0).compareTo(b.episodeNumber ?? 0),
          );
        final q = widget.query.trim().toLowerCase();
        final episodes = records.isEmpty
            ? <DownloadRecord>[]
            : q.isEmpty || records.first.showTitle.toLowerCase().contains(q)
            ? records
            : records.where((r) => _episodeSearchText(r).contains(q)).toList();
        if (episodes.isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.of(context).pop();
            }
          });
          return const SizedBox.shrink();
        }
        final head = records.first;
        final chosen = episodes.where((r) => _selected.contains(r.id)).toList();
        final allSelected = chosen.length == episodes.length;
        final done = records.where((r) => r.status == DownloadStatus.done);
        final bytes = done.fold<int>(0, (sum, r) => sum + r.bytesTotal);
        final pending = <DownloadRecord>[];
        final saved = <DownloadRecord>[];
        for (final r in episodes) {
          (r.status == DownloadStatus.done ? saved : pending).add(r);
        }
        return PopScope<Object?>(
          canPop: !_selecting && !_busy,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !shellTookBack) _clearSelection();
          },
          child: Scaffold(
            backgroundColor: AppColors.bg,
            appBar: floatingGlassPageAppBar(
              AppBar(
                backgroundColor: AppColors.bg,
                surfaceTintColor: Colors.transparent,
                title: Text(
                  _selecting
                      ? l10n.selectedEpisodesOfTotal(
                          chosen.length,
                          episodes.length,
                        )
                      : l10n.downloads,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.headline,
                ),
                // Not an IconButton: the glass header would draw that as Back even
                // while it's the ✕ of select mode.
                leading: FloatingGlassCircleButton(
                  buttonKey: const ValueKey('downloads-back-to-grid'),
                  tooltip: _selecting
                      ? l10n.cancel
                      : MaterialLocalizations.of(context).backButtonTooltip,
                  icon: _selecting
                      ? Icons.close_rounded
                      : Icons.arrow_back_ios_new_rounded,
                  iconSize: 19,
                  onPressed: _busy
                      ? null
                      : _selecting
                      ? _clearSelection
                      : () => Navigator.of(context).pop(),
                ),
                actions: [
                  if (_selecting) ...[
                    IconButton(
                      tooltip: allSelected ? l10n.clear : l10n.selectAll,
                      icon: Icon(
                        allSelected
                            ? Icons.deselect_rounded
                            : Icons.select_all_rounded,
                      ),
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              if (allSelected) {
                                _selected.clear();
                              } else {
                                _selected.addAll(episodes.map((r) => r.id));
                              }
                            }),
                    ),
                    IconButton(
                      tooltip: l10n.delete,
                      icon: _busy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.delete_outline_rounded),
                      onPressed: _busy || chosen.isEmpty
                          ? null
                          : () => _deleteSelected(chosen, episodes.length),
                    ),
                  ] else ...[
                    IconButton(
                      tooltip: l10n.selectEpisodes,
                      icon: const Icon(Icons.checklist_rounded),
                      onPressed: () => setState(() => _selecting = true),
                    ),
                    IconButton(
                      tooltip: l10n.deleteAllEpisodesTooltip,
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed: () =>
                          _confirmDeleteShow(context, records, manager),
                    ),
                  ],
                ],
              ),
            ),
            body: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: DownloadTitleSummary(
                    title: head.showTitle,
                    heroTag: ('download-video', widget.showId),
                    cover: head.cover,
                    coverHeaders: head.coverHeaders,
                    subtitle:
                        '${l10n.episodesDownloadedOfTotal(done.length, records.length)} · ${fmtDownloadSize(bytes)}',
                  ),
                ),
                if (pending.isNotEmpty) ...[
                  SliverToBoxAdapter(child: _pendingHeading(pending, manager)),
                  _rows(pending, manager),
                ],
                if (saved.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: DownloadGroupHeading(l10n.downloaded),
                  ),
                  _rows(saved, manager),
                ],
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: MediaQuery.paddingOf(context).bottom + 24,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Launches playback of a completed [DownloadRecord].
/// Called by both [DownloadTile] (phone touch path) and [DownloadsScreenTv]
/// (TV D-pad OK path) so the play logic lives in one place.
///
/// Phone plays through [PlayerScreen] (media_kit); TV routes to the same two
/// ExoPlayer paths streaming already uses, so nothing on TV touches media_kit.
Future<void> launchDownloadedEpisode(
  BuildContext context,
  DownloadRecord record, {
  List<Episode>? episodes,
  int startIndex = 0,
  Future<List<VideoSource>> Function(String episodeUrl)? fallbackResolveSources,
  Future<({List<VideoSource> sources, bool done})> Function(String episodeUrl)?
  pollSources,
  String? playerOverride,
}) async {
  final path = record.filePath;
  if (path == null) return;
  // A record whose file was removed outside the app must say so — not play.
  // Without this, the player treats the dead file as a dead mirror and
  // hunts online links for a download the viewer asked to play offline.
  final manager = sl<DownloadManager>();
  if (!await manager.filePresent(record)) {
    if (context.mounted) {
      showAppToast(context, context.l10n.downloadFileGone);
    }
    return;
  }
  if (!context.mounted) return;
  final queue = downloadedEpisodePlaybackQueue(
    record: record,
    episodes: episodes,
    startIndex: startIndex,
  );
  final selectedEpisodeUrl = queue.episodes[queue.startIndex].url;

  Future<List<VideoSource>?> resolveDownloadedSources(String episodeUrl) async {
    Episode? episode;
    for (final candidate in queue.episodes) {
      if (candidate.url == episodeUrl) {
        episode = candidate;
        break;
      }
    }
    if (episode == null) return null;

    // Keep the selected saved record authoritative even when today's provider
    // has regenerated its opaque episode id or URL. Other queue entries are
    // matched against their source/show keys and stable episode metadata.
    DownloadRecord? downloaded;
    if (episodeUrl == selectedEpisodeUrl) {
      downloaded = record;
    } else {
      downloaded = await manager.finishedForEpisode(
        sourceId: record.sourceId,
        showId: record.showId,
        episodeId: episode.id,
        episodeUrl: episode.url,
        malId: record.malId,
        episodeNumber: episode.number,
      );
    }
    if (downloaded == null || !await manager.filePresent(downloaded)) {
      return null;
    }
    return [downloadedVideoSource(downloaded)];
  }

  // External players and TV call this resolver directly. The in-app phone
  // player checks the dedicated local callback before any progressive sweep.
  // Downloads itself intentionally has no network fallback.
  Future<List<VideoSource>> resolveSources(String episodeUrl) async {
    final local = await resolveDownloadedSources(episodeUrl);
    if (local != null) return local;
    return await fallbackResolveSources?.call(episodeUrl) ?? const [];
  }

  final scrobbleTitle = record.malId != null ? record.showTitle : null;

  if (sl<AppMode>().isTv) {
    await launchTvPlayback(
      context: context,
      sourceId: record.sourceId,
      episodes: queue.episodes,
      startIndex: queue.startIndex,
      resume: sl<ResumeStore>(),
      resolveSources: resolveSources,
      showUrl: record.showUrl,
      showTitle: record.showTitle,
      cover: record.cover,
      coverHeaders: record.coverHeaders,
      category: record.category,
      malId: record.malId,
      scrobbleTitle: scrobbleTitle,
    );
    return;
  }

  await Navigator.of(context).push(
    episodePlayerRoute(
      builder: (_) => PlayerScreen(
        sourceId: record.sourceId,
        episodes: queue.episodes,
        startIndex: queue.startIndex,
        resume: sl<ResumeStore>(),
        resolveSources: resolveSources,
        resolveDownloadedSources: resolveDownloadedSources,
        localOnly: fallbackResolveSources == null,
        pollSources: pollSources,
        history: sl<WatchHistory>(),
        showTitle: record.showTitle,
        cover: record.cover,
        coverHeaders: record.coverHeaders,
        showUrl: record.showUrl,
        downloadShowId: record.showId,
        category: record.category,
        malId: record.malId,
        scrobbleTitle: scrobbleTitle,
        playerOverride: playerOverride,
      ),
    ),
  );
}

double _speedOf(DownloadManager manager, DownloadRecord r) => r.isTorrent
    ? (manager.torrentProgress[r.id]?.downSpeedBps ?? 0).toDouble()
    : manager.liveStats[r.id]?.speed ?? 0;

String _speedLabel(AppLocalizations l10n, double bytesPerSecond) {
  final mb = bytesPerSecond / (1024 * 1024);
  return mb >= 1
      ? l10n.downloadSpeedMbps(mb.toStringAsFixed(1))
      : l10n.downloadSpeedKbps((bytesPerSecond / 1024).round());
}

/// One episode. [compact] is the phone's grouped row; without it, the card TV
/// uses.
class DownloadTile extends StatelessWidget {
  const DownloadTile({
    super.key,
    required this.record,
    required this.manager,
    this.resume,
    this.compact = false,
    this.index = 0,
    this.count = 1,
    this.selected = false,
    this.onSelect,
    this.onLongPress,
  });
  final bool compact;

  /// Place in its group, for the rounded ends. [compact] only.
  final int index;
  final int count;
  final bool selected;
  final VoidCallback? onSelect;
  final VoidCallback? onLongPress;
  final DownloadRecord record;
  final DownloadManager manager;

  /// Per-episode watched position, shown under finished downloads so the user
  /// can tell where they left off. Optional only so widget tests can build the
  /// tile without Hive/GetIt; the real screens always pass it.
  final ResumeStore? resume;

  String _epLabel(AppLocalizations l10n) {
    final n = record.episodeNumber?.toInt();
    final t = record.episodeTitle.trim();
    if (n != null) {
      final short = l10n.episodeNumberShort(n);
      if (t.isEmpty || t == short || t == l10n.episodeLabel(n)) return short;
      return l10n.episodeWithTitleDot(n, t);
    }
    final generic = l10n
        .episodeSemantic(1)
        .replaceFirst(' 1', '')
        .replaceFirst('1', '');
    return (t.isEmpty || t == generic) ? generic : '$generic · $t';
  }

  String _subtitle(AppLocalizations l10n) {
    // A finished torrent is streamed into the user's folder — surface that phase.
    if (record.isTorrent &&
        manager.torrentProgress[record.id]?.status == 'copying') {
      return l10n.savingToYourFolder;
    }
    final pct = (record.progress * 100).round();
    return switch (record.status) {
      DownloadStatus.done =>
        record.bytesTotal > 0
            ? fmtDownloadSize(record.bytesTotal)
            : l10n.downloaded,
      DownloadStatus.downloading =>
        record.bytesTotal > 0
            ? l10n.downloadProgressPercentOfSize(
                    pct,
                    fmtDownloadSize(record.bytesTotal),
                  ) +
                  _torrentSuffix(l10n)
            : l10n.downloadProgressPercent(pct) + _torrentSuffix(l10n),
      DownloadStatus.paused => l10n.downloadPausedProgress(pct),
      DownloadStatus.finalizing => l10n.downloadFinalizing,
      DownloadStatus.queued => l10n.downloadQueued,
      DownloadStatus.waitingForNetwork => l10n.offlineTitle,
      DownloadStatus.retrying => l10n.downloadPreparing,
      DownloadStatus.resolving => l10n.downloadPreparing,
      DownloadStatus.unsupported => record.error ?? l10n.notAvailableOfflineYet,
      DownloadStatus.failed => record.error ?? l10n.downloadFailedStatus,
      DownloadStatus.canceled => l10n.downloadCanceled,
    };
  }

  /// " · N peers · X MB/s" for an active torrent download (empty otherwise).
  String _torrentSuffix(AppLocalizations l10n) {
    if (!record.isTorrent) return '';
    final TorrentDownloadProgress? p = manager.torrentProgress[record.id];
    if (p == null) return '';
    final parts = <String>[];
    if (p.peers > 0) parts.add(l10n.peerCount(p.peers));
    if (p.downSpeedBps > 0) {
      parts.add(_speedLabel(l10n, p.downSpeedBps.toDouble()));
    }
    return parts.isEmpty ? '' : ' · ${parts.join(' · ')}';
  }

  Future<void> _play(BuildContext context) async {
    // The whole downloaded season, not just this row — otherwise Next has
    // nowhere to go and the user is bounced back out to pick manually.
    final queue = await downloadedSiblingQueue(
      showRecords: manager.byShow[record.showId] ?? const [],
      record: record,
      filePresent: manager.filePresent,
    );
    if (!context.mounted) return;
    await launchDownloadedEpisode(
      context,
      record,
      episodes: queue.episodes,
      startIndex: queue.startIndex,
    );
  }

  bool get _copying =>
      record.isTorrent &&
      manager.torrentProgress[record.id]?.status == 'copying';

  String _phoneSubtitle(AppLocalizations l10n) {
    if (_copying) return l10n.savingToYourFolder;
    final quality = record.quality.trim();
    return switch (record.status) {
      DownloadStatus.done => [
        record.bytesTotal > 0
            ? fmtDownloadSize(record.bytesTotal)
            : l10n.downloaded,
        if (quality.isNotEmpty)
          quality.toLowerCase() == 'best' ? l10n.best : quality,
      ].join(' · '),
      DownloadStatus.downloading => _sizeSoFar(l10n),
      DownloadStatus.paused => l10n.statusPaused,
      DownloadStatus.waitingForNetwork => l10n.downloadNoInternet,
      _ => _subtitle(l10n),
    };
  }

  /// "135 of 300 MB", or just "88 MB" while the full size isn't known.
  String _sizeSoFar(AppLocalizations l10n) {
    final total = record.bytesTotal;
    if (total > 0) {
      final all = fmtDownloadSize(total);
      final unit = all.substring(all.lastIndexOf(' '));
      final got = fmtDownloadSize((total * record.progress).round());
      return l10n.downloadSizeOf(
        got.endsWith(unit) ? got.substring(0, got.length - unit.length) : got,
        all,
      );
    }
    final got = record.isTorrent ? 0 : manager.liveStats[record.id]?.bytes ?? 0;
    return got > 0 ? fmtDownloadSize(got) : l10n.downloadingSection;
  }

  Widget _phoneRow(BuildContext context, String? thumb) {
    final l10n = context.l10n;
    final status = record.status;
    final isDone = status == DownloadStatus.done;
    final selecting = onSelect != null;
    // Work with no measurable end: joining the parts, copying to the folder.
    final finishing = status == DownloadStatus.finalizing || _copying;
    final moving = finishing || status == DownloadStatus.downloading;
    final peers = status == DownloadStatus.downloading && record.isTorrent
        ? manager.torrentProgress[record.id]?.peers ?? 0
        : 0;
    final button = switch (status) {
      _ when selecting || _copying => null,
      DownloadStatus.downloading => DownloadRowButton(
        icon: Icons.pause_rounded,
        tooltip: l10n.pause,
        onPressed: () => unawaited(manager.pause(record)),
      ),
      DownloadStatus.paused => DownloadRowButton(
        icon: Icons.play_arrow_rounded,
        tooltip: l10n.resume,
        round: true,
        onPressed: () => unawaited(manager.resume(record)),
      ),
      DownloadStatus.failed when !record.isTorrent => DownloadRowButton(
        icon: Icons.refresh_rounded,
        tooltip: l10n.retry,
        onPressed: () => unawaited(manager.retry(record)),
      ),
      _ => null,
    };
    return LocalPiece(
      index: index,
      count: count,
      title: _epLabel(l10n),
      subtitle: _phoneSubtitle(l10n),
      subtitleColor: status == DownloadStatus.failed ? Colors.redAccent : null,
      leading: _TileThumb(
        url: thumb,
        headers: record.coverHeaders,
        record: record,
        resume: resume,
        wide: true,
        selecting: selecting,
        selected: selected,
        onSelect: onSelect,
      ),
      below: isDone
          ? _WatchMeta(record: record, resume: resume, brief: true)
          : peers > 0
          ? Text(l10n.peerCount(peers), style: AppText.caption)
          : null,
      badge: selecting
          ? Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: Icon(
                selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                color: selected ? AppColors.accent : AppColors.textTertiary,
                size: 22,
              ),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (button != null) ...[const SizedBox(width: 8), button],
                _TileMenu(record: record, manager: manager, small: true),
              ],
            ),
      bottom: moving || (record.isActive && record.progress > 0)
          ? DownloadWave(
              value: finishing ? null : record.progress,
              moving: moving,
            )
          : null,
      onTap: onSelect ?? (isDone ? () => _play(context) : null),
      onLongPress: onLongPress,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isDone = record.status == DownloadStatus.done;
    final active =
        record.status == DownloadStatus.downloading ||
        record.status == DownloadStatus.paused;
    final selecting = onSelect != null;
    final thumb = (record.episodeThumbnail?.trim().isNotEmpty ?? false)
        ? record.episodeThumbnail!
        : record.cover;
    if (compact) return _phoneRow(context, thumb);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onSelect ?? (isDone ? () => _play(context) : null),
        onLongPress: onLongPress,
        splashColor: AppColors.accentSoft,
        highlightColor: AppColors.surface,
        child: Container(
          decoration: BoxDecoration(
            color: selected && selecting
                ? AppColors.accentSoft
                : AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected && selecting
                  ? AppColors.accent
                  : AppColors.hairline,
            ),
          ),
          padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
          child: Row(
            children: [
              _TileThumb(
                url: thumb,
                headers: record.coverHeaders,
                record: record,
                resume: resume,
                selecting: selecting,
                selected: selected,
                onSelect: onSelect,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      _epLabel(l10n),
                      style: AppText.body.copyWith(
                        color: AppColors.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _subtitle(l10n),
                      style: AppText.caption.copyWith(
                        color: isDone
                            ? AppColors.textSecondary
                            : AppColors.accent,
                        fontWeight: isDone ? null : FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (isDone) ...[
                      const SizedBox(height: 4),
                      _WatchMeta(record: record, resume: resume),
                    ],
                    if (active) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: record.progress > 0 ? record.progress : null,
                          minHeight: 3,
                          color: AppColors.accent,
                          backgroundColor: AppColors.surface2,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (selecting)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.circle_outlined,
                    color: selected ? AppColors.accent : AppColors.textTertiary,
                    size: 22,
                  ),
                )
              else
                _TileMenu(record: record, manager: manager),
            ],
          ),
        ),
      ),
    );
  }
}

/// Episode still, square or [wide], with quality and progress pills plus a status veil.
/// Falls back to the show cover for records saved before stills were
/// captured; dims when selected.
class _TileThumb extends StatelessWidget {
  const _TileThumb({
    required this.url,
    required this.headers,
    required this.record,
    required this.resume,
    this.wide = false,
    required this.selecting,
    required this.selected,
    required this.onSelect,
  });

  final String? url;
  final Map<String, String>? headers;
  final DownloadRecord record;
  final ResumeStore? resume;
  final bool wide;
  final bool selecting;
  final bool selected;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final done = record.status == DownloadStatus.done;
    // Small phones give some of the picture back to the text.
    final narrow = MediaQuery.sizeOf(context).width < 380;
    return SizedBox(
      width: !wide ? 68 : (narrow ? 88 : 112),
      height: !wide ? 68 : (narrow ? 52 : 66),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(wide ? 10 : 12),
        child: ColoredBox(
          color: AppColors.surface2,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (url != null && url!.isNotEmpty)
                CachedNetworkImage(
                  imageUrl: url!,
                  cacheManager: AppImageCache.cacheManagerOrDefault,
                  httpHeaders: headers,
                  fit: BoxFit.cover,
                  memCacheWidth: wide ? 336 : 260,
                  placeholder: (c, u) => ColoredBox(color: AppColors.surface2),
                  errorWidget: (c, u, e) =>
                      ColoredBox(color: AppColors.surface2),
                ),
              if (selected)
                const DecoratedBox(
                  decoration: BoxDecoration(color: Color(0x8C000000)),
                ),
              // ponytail: thumbnail owns the status glyph only — the row
              // owns "% + bar". Showing "%" in both doubled every progress.
              if (!done && !selecting && !wide) Center(child: _veil()),
              if (done && !selecting)
                _ThumbWatchBadge(record: record, resume: resume, bar: wide),
              if (done && !selecting)
                _ThumbDuration(record: record, resume: resume),
              if (selecting)
                Center(
                  child: Checkbox(
                    value: selected,
                    activeColor: AppColors.accent,
                    checkColor: Colors.white,
                    side: const BorderSide(color: Colors.white, width: 2),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: (_) => onSelect?.call(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Center badge while the row still carries state: the status glyph.
  /// The row owns "% + bar" — this veil never shows "%" so progress
  /// appears exactly once. Finished episodes show nothing here — the
  /// watch badge owns that corner.
  Widget _veil() {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Color(0x99000000),
        shape: BoxShape.circle,
      ),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: SizedBox(
          width: 14,
          height: 14,
          child: FittedBox(
            fit: BoxFit.contain,
            child: _StatusGlyph(record: record),
          ),
        ),
      ),
    );
  }
}

/// Watch state on a finished thumbnail: red check when done, white play ring
/// when resumed mid-episode. Reads the same resume box [_WatchMeta] does.
class _ThumbWatchBadge extends StatelessWidget {
  const _ThumbWatchBadge({
    required this.record,
    required this.resume,
    this.bar = false,
  });

  final DownloadRecord record;
  final ResumeStore? resume;

  /// Show how far along as a line at the bottom instead of the play ring.
  final bool bar;

  @override
  Widget build(BuildContext context) {
    final resume = this.resume;
    if (resume == null) return const SizedBox.shrink();
    return ValueListenableBuilder<Box<Map>>(
      valueListenable: Hive.box<Map>(ResumeStore.boxName).listenable(),
      builder: (context, _, __) {
        final mark = resume.get(
          record.sourceId,
          record.showUrl,
          record.episodeId,
        );
        if (mark?.finished ?? false) {
          return Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  shape: BoxShape.circle,
                ),
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(
                    Icons.check_rounded,
                    color: Colors.white,
                    size: 10,
                  ),
                ),
              ),
            ),
          );
        }
        final hasPos = (mark?.duration.inMilliseconds ?? 0) > 0;
        if (!hasPos) return const SizedBox.shrink();
        if (bar) {
          return Align(
            alignment: Alignment.bottomCenter,
            child: LinearProgressIndicator(
              value:
                  (mark!.position.inMilliseconds / mark.duration.inMilliseconds)
                      .clamp(0.0, 1.0),
              minHeight: 3,
              color: AppColors.accent,
              backgroundColor: Colors.white24,
            ),
          );
        }
        return const Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color(0x99000000),
              shape: BoxShape.circle,
            ),
            child: Padding(
              padding: EdgeInsets.all(9),
              child: Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 12,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Total runtime chip on a finished thumbnail, bottom-right. Only there when
/// the resume box actually knows the duration — never guessed.
class _ThumbDuration extends StatelessWidget {
  const _ThumbDuration({required this.record, required this.resume});

  final DownloadRecord record;
  final ResumeStore? resume;

  @override
  Widget build(BuildContext context) {
    final resume = this.resume;
    if (resume == null) return const SizedBox.shrink();
    return ValueListenableBuilder<Box<Map>>(
      valueListenable: Hive.box<Map>(ResumeStore.boxName).listenable(),
      builder: (context, _, __) {
        final total = resume
            .get(record.sourceId, record.showUrl, record.episodeId)
            ?.duration;
        if (total == null || total.inMilliseconds <= 0) {
          return const SizedBox.shrink();
        }
        return Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xD2000000),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                child: Text(
                  _clock(total),
                  style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// "quality · CC langs · watched / total" under a finished download, so the
/// offline list answers "which episode was I on?" without opening one.
///
/// Reads only — no download/playback logic lives here. The box listenable
/// refreshes the line as soon as the player saves a position.
class _WatchMeta extends StatelessWidget {
  const _WatchMeta({
    required this.record,
    required this.resume,
    this.brief = false,
  });
  final DownloadRecord record;
  final ResumeStore? resume;

  /// Only what the row and its picture don't already say.
  final bool brief;

  @override
  Widget build(BuildContext context) {
    final resume = this.resume;
    if (resume == null) return _line(context, null);
    return ValueListenableBuilder<Box<Map>>(
      valueListenable: Hive.box<Map>(ResumeStore.boxName).listenable(),
      builder: (context, _, _) => _line(
        context,
        resume.get(record.sourceId, record.showUrl, record.episodeId),
      ),
    );
  }

  Widget _line(BuildContext context, ResumeMark? mark) {
    final l10n = context.l10n;
    final quality = record.quality.trim();
    final finished = mark?.finished ?? false;
    final hasDuration = (mark?.duration.inMilliseconds ?? 0) > 0;
    String? watched;
    if (brief) {
      final left = hasDuration && !finished && mark!.position > Duration.zero
          ? (mark.duration - mark.position).inMinutes
          : 0;
      if (left > 0) watched = l10n.remainingMinutesLeft(left);
    } else if (mark != null && mark.finished) {
      watched = hasDuration ? '${_clock(mark.duration)} ✓' : '✓';
    } else if (mark != null && hasDuration) {
      watched = '${_clock(mark.position)} / ${_clock(mark.duration)}';
    }
    final parts = <String>[
      if (quality.isNotEmpty && !brief)
        quality.toLowerCase() == 'best' ? l10n.best : quality,
      if (record.subtitles.isNotEmpty) _ccLabel(),
      ?watched,
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    final showBar =
        !brief &&
        !finished &&
        mark != null &&
        hasDuration &&
        mark.position.inMilliseconds > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          parts.join(' · '),
          style: AppText.caption,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (showBar) ...[
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value:
                  (mark.position.inMilliseconds / mark.duration.inMilliseconds)
                      .clamp(0.0, 1.0),
              minHeight: 2.5,
              color: AppColors.accent,
              backgroundColor: AppColors.surface2,
            ),
          ),
        ],
      ],
    );
  }

  String _ccLabel() {
    final langs = <String>{};
    for (final sub in record.subtitles) {
      final lang = sub.lang.trim();
      if (lang.isEmpty) continue;
      langs.add((lang.length > 3 ? lang.substring(0, 3) : lang).toUpperCase());
    }
    if (langs.isEmpty) return 'CC';
    final shown = langs.take(2).join(' ');
    return 'CC $shown${langs.length > 2 ? ' +${langs.length - 2}' : ''}';
  }
}

/// `m:ss` under an hour, `h:mm:ss` from then on — language-neutral.
String _clock(Duration d) {
  final m = d.inMinutes % 60;
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return d.inHours > 0
      ? '${d.inHours}:${m.toString().padLeft(2, '0')}:$s'
      : '$m:$s';
}

class _StatusGlyph extends StatelessWidget {
  const _StatusGlyph({required this.record});
  final DownloadRecord record;

  @override
  Widget build(BuildContext context) {
    return switch (record.status) {
      DownloadStatus.done => Icon(
        Icons.play_circle_fill_rounded,
        color: AppColors.accent,
        size: 32,
      ),
      DownloadStatus.downloading => SizedBox(
        width: 26,
        height: 26,
        child: CircularProgressIndicator(
          value: record.progress > 0 ? record.progress : null,
          strokeWidth: 2.4,
          color: AppColors.accent,
          backgroundColor: AppColors.surface2,
        ),
      ),
      // Indeterminate on purpose: joining and remuxing report nothing, so a
      // bar frozen at 100% is exactly the lie this state exists to stop.
      DownloadStatus.finalizing => SizedBox(
        width: 26,
        height: 26,
        child: CircularProgressIndicator(
          strokeWidth: 2.4,
          color: AppColors.accent,
        ),
      ),
      DownloadStatus.paused => const Icon(
        Icons.pause_circle_outline_rounded,
        color: AppColors.textSecondary,
        size: 30,
      ),
      DownloadStatus.unsupported => const Icon(
        Icons.cloud_off_outlined,
        color: AppColors.textTertiary,
        size: 26,
      ),
      DownloadStatus.failed => Icon(
        Icons.error_outline_rounded,
        color: AppColors.accent,
        size: 28,
      ),
      DownloadStatus.canceled => const Icon(
        Icons.cancel_outlined,
        color: AppColors.textTertiary,
        size: 26,
      ),
      // queued / resolving — genuinely loading.
      _ => const SizedBox(
        width: 26,
        height: 26,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ),
    };
  }
}

class _TileMenu extends StatelessWidget {
  const _TileMenu({
    required this.record,
    required this.manager,
    this.small = false,
  });
  final DownloadRecord record;
  final DownloadManager manager;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final r = record;
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert_rounded, color: AppColors.textSecondary),
      color: AppColors.surface2,
      padding: small ? EdgeInsets.zero : const EdgeInsets.all(8),
      style: small
          ? IconButton.styleFrom(
              fixedSize: const Size.square(40),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            )
          : null,
      onSelected: (v) {
        switch (v) {
          case 'pause':
            unawaited(manager.pause(r));
          case 'resume':
            unawaited(manager.resume(r));
          case 'retry':
            unawaited(manager.retry(r));
          // Cancel an in-flight download = stop it AND remove it from the list
          // (delete cancels the task, drops the record, and clears fallbacks).
          case 'cancel':
          case 'delete':
            unawaited(manager.delete(r));
        }
      },
      itemBuilder: (context) => [
        if (r.status == DownloadStatus.downloading)
          _item('pause', Icons.pause_rounded, l10n.pause),
        if (r.status == DownloadStatus.paused)
          _item('resume', Icons.play_arrow_rounded, l10n.resume),
        if (r.status == DownloadStatus.failed && !r.isTorrent)
          _item('retry', Icons.refresh_rounded, l10n.retry),
        if (r.isActive) _item('cancel', Icons.close_rounded, l10n.cancel),
        _item('delete', Icons.delete_outline_rounded, l10n.delete),
      ],
    );
  }

  PopupMenuItem<String> _item(String value, IconData icon, String label) =>
      PopupMenuItem<String>(
        value: value,
        child: Row(
          children: [
            Icon(icon, size: 20, color: AppColors.textPrimary),
            const SizedBox(width: 12),
            Text(
              label,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
            ),
          ],
        ),
      );
}
