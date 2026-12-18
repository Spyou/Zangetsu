// Episodes tab: list and grid rows, season sheet, range chips, jump dialog.
part of 'detail_screen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Episodes tab — season selector (multi-season) + rich episode rows. PRESERVES
// season filtering and _openPlayer.
// ─────────────────────────────────────────────────────────────────────────────

class _EpisodesTab extends StatefulWidget {
  const _EpisodesTab({
    required this.loading,
    this.versionPicker,
    required this.eps,
    required this.seasonEps,
    required this.fillerEps,
    required this.hasMultipleSeasons,
    required this.seasonSet,
    required this.currentSeason,
    required this.onSelectSeason,
    required this.coverUrl,
    required this.coverHeaders,
    required this.sourceId,
    required this.downloadSourceId,
    required this.showId,
    required this.showUrl,
    required this.resumeIndex,
    required this.hasAnyMark,
    this.trackerProgress,
    this.nextAiringEpisode,
    this.nextAiringAt,
    required this.onOpen,
    this.onEpisodeMenu,
    this.onRefresh,
    required this.onDownload,
    this.commentCounts,
    this.commentKeyOf,
    this.onDownloadMany,
    this.resumeChapter,
    this.onSwitchSource,
    this.isReading = false,
    this.canBookmarkChapters = false,
    this.filmMeta,
    this.filmTitle,
    this.hasScheduledVideos = false,
  });

  /// The catalogue knows episodes exist but none are released yet — the empty
  /// state says "not yet aired" instead of "no episodes". Defaults off so
  /// every existing caller is unchanged.
  final bool hasScheduledVideos;

  /// Opens the source picker for this title. Set only for catalogue titles,
  /// which are the ones that HAVE another source to try: when the one they
  /// are on returns nothing, the empty state below is otherwise a dead end
  /// and the way out (tapping the source name) is not obvious.
  final VoidCallback? onSwitchSource;

  /// The matched source's list is still being fetched — show the skeleton
  /// rather than the "no episodes" empty state (see
  /// [DetailState.episodesLoading]).
  final bool loading;
  final Widget? versionPicker;

  final List<Episode> eps;
  final List<Episode> seasonEps;
  final Set<int> fillerEps; // episode numbers that are filler
  final bool hasMultipleSeasons;
  final Set<int> seasonSet;
  final int currentSeason;
  final ValueChanged<int> onSelectSeason;
  final String coverUrl;
  final Map<String, String>? coverHeaders;
  final String sourceId;

  /// The source that owns the chapter FILES, which for a metadata title is
  /// the matched extension rather than the `zm` pseudo-source in [sourceId].
  ///
  /// Kept apart on purpose: reading progress is keyed to the canonical id and
  /// must stay there, while downloads have to name the source that can
  /// actually fetch the pages.
  final String downloadSourceId;
  final String showId;
  final String showUrl;
  final int Function(List<Episode>) resumeIndex;
  final bool hasAnyMark;

  /// The connected tracker's watched-episode count, or null. Episodes at or
  /// below it render as watched (grey-out), merged with local playback marks.
  final int? trackerProgress;

  /// Next episode to air and when. Both null unless the title matched a
  /// tracker and is still airing, which is what keeps the row off finished
  /// shows and movies instead of showing an empty countdown.
  final int? nextAiringEpisode;
  final DateTime? nextAiringAt;
  final void Function(int fullIndex) onOpen;

  /// Long-press an episode → pick which player opens it, this once. Null on
  /// the reading path: a chapter opens the reader, so there's nothing to pick.
  final void Function(int fullIndex)? onEpisodeMenu;

  /// Force-refresh the list past the 10-min source cache. Null hides the menu item.
  final Future<void> Function()? onRefresh;

  /// Per-row download icon → the download sheet for an episode, or a straight
  /// enqueue for a chapter.
  final void Function(Episode ep) onDownload;

  /// Comments per thread key, and which key an episode has. Both optional.
  final ValueListenable<Map<String, int>>? commentCounts;
  final String? Function(Episode ep)? commentKeyOf;

  /// Queue a run of chapters in one go. Null for video, where downloading is
  /// per-episode through the source picker.
  final Future<void> Function(List<Episode> eps)? onDownloadMany;

  /// Reading resume target from ReadStore / ReadHistory. Batch download starts
  /// here instead of at chapter one; an unfinished chapter is included.
  final Episode? resumeChapter;

  /// True for reading types — the section header reads "Chapters" instead
  /// of "Episodes" (single-season case only; multi-season keeps the season
  /// pill either way).
  final bool isReading;
  final bool canBookmarkChapters;

  /// Non-null when this title is a film: the episodes tab becomes a single
  /// "Movie · 1h 52m" line. Null keeps the normal episode/chapter list.
  final String? filmMeta;
  final String? filmTitle;

  @override
  State<_EpisodesTab> createState() => _EpisodesTabState();
}

class _EpisodesTabState extends State<_EpisodesTab> {
  bool _grid = false;

  /// Starts from the Behaviour setting — newest-first on every detail screen
  /// when on. The list button still flips it; that only lasts this visit.
  bool _reverseList = DetailPrefs.reverseEpisodesDefault;

  /// Selected scanlation group, or null for "All". Several groups release the
  /// same chapter number, so an unfiltered list legitimately reads 1, 1, 2, 2
  /// — picking a group is what makes it a single readable run.
  String? _scanlator;
  bool _bookmarkedOnly = false;
  int _rangeIndex = 0;
  String? _highlightEpId; // outlines a grid tile right after a jump

  @override
  void initState() {
    super.initState();
    _rangeIndex = _initialRange();
  }

  @override
  void didUpdateWidget(covariant _EpisodesTab old) {
    super.didUpdateWidget(old);
    if (!widget.canBookmarkChapters) _bookmarkedOnly = false;
    // Season switched (or the episode set changed) → reset to the resume chunk.
    if (old.currentSeason != widget.currentSeason ||
        old.seasonEps.length != widget.seasonEps.length) {
      _rangeIndex = _initialRange();
      _highlightEpId = null;
    }
  }

  /// The chunk holding the resume episode, so the tab opens where the user left
  /// off instead of always at episode 1.
  int _initialRange() {
    if (!widget.hasAnyMark || widget.seasonEps.isEmpty) return 0;
    final resumeEp = widget.eps[widget.resumeIndex(widget.eps)];
    // Against the filtered display order so reversed lists open at the range
    // containing the saved resume episode.
    final local = _displayEps.indexOf(resumeEp);
    return episodeRangeIndex(
      local,
      total: _displayEps.length,
      reversed: _reverseList,
    );
  }

  /// Scanlation groups on offer, first-seen order (which is the source's own
  /// ordering, so the group a reader is following tends to come first).
  List<String> get _scanlators {
    final seen = <String>[];
    for (final e in widget.seasonEps) {
      final s = e.scanlator?.trim();
      if (s != null && s.isNotEmpty && !seen.contains(s)) seen.add(s);
    }
    return seen;
  }

  List<Episode> get _groupEps {
    final want = _scanlator;
    if (want == null) return widget.seasonEps;
    return [
      for (final e in widget.seasonEps)
        if (e.scanlator?.trim() == want) e,
    ];
  }

  List<Episode> get _filteredEps => _applyBookmarkFilter(_groupEps);

  List<Episode> _applyBookmarkFilter(List<Episode> chapters) =>
      _bookmarkedOnly ? chapters.where(_isBookmarked).toList() : chapters;

  int _chapterPosition(Episode chapter) => widget.eps.indexOf(chapter) + 1;

  List<Episode> get _displayEps {
    final episodes = _filteredEps;
    return _reverseList ? episodes.reversed.toList(growable: false) : episodes;
  }

  String get _readingSource => widget.downloadSourceId.isNotEmpty
      ? widget.downloadSourceId
      : widget.sourceId;

  bool _isBookmarked(Episode chapter) =>
      sl<ReadStore>().isBookmarked(_readingSource, widget.showId, chapter.id);

  Future<void> _toggleBookmark(Episode chapter) async {
    await sl<ReadStore>().setBookmarked(
      _readingSource,
      widget.showId,
      chapter.id,
      bookmarked: !_isBookmarked(chapter),
    );
    if (mounted) setState(() {});
  }

  /// Reading progress lives in [ReadStore] (page index / scroll permille),
  /// keyed by showId — the video [ResumeStore] never holds a mark for a
  /// chapter, so without this a read chapter could never dim. Also OR's in
  /// the connected tracker's chapter progress ([_EpisodesTab.trackerProgress]),
  /// same idea as [_stateFor]'s watched calc for video — a chapter you've
  /// only read on AniList/MAL should dim too. No seasons in reading, so no
  /// hasMultipleSeasons guard is needed here.
  ({bool watched, bool inProgress, bool resume, double fraction}) _readStateFor(
    Episode ep,
  ) {
    final store = sl<ReadStore>();
    // Read marks are keyed by the SOURCE that owns the chapters, which is
    // [downloadSourceId] (`detail.sourceId`) — not [sourceId], which for a
    // metadata title is the `zm` pseudo-source. The reader writes under the
    // real source for the same reason it fetches pages with it, so looking
    // them up under `zm` found nothing and a finished chapter never dimmed.
    final mark = store.get(_readingSource, widget.showId, ep.id);
    final done = store.finished(_readingSource, widget.showId, ep.id);
    final inProgress = mark != null && !done && mark.total > 0;
    final watched =
        done ||
        (widget.trackerProgress != null &&
            ep.number != null &&
            ep.number! <= widget.trackerProgress!);
    return (
      watched: watched,
      inProgress: inProgress,
      // No CONTINUE badge in the reading row, and the resume index we're
      // handed is the video one — so never claim a resume here.
      resume: false,
      fraction: inProgress ? (mark.pos / mark.total).clamp(0.0, 1.0) : 0.0,
    );
  }

  ({bool watched, bool inProgress, bool resume, double fraction}) _stateFor(
    ResumeStore store,
    Episode ep,
    int fullIndex,
  ) {
    if (widget.isReading) return _readStateFor(ep);
    final mark = store.get(widget.sourceId, widget.showUrl, ep.id);
    final inProgress =
        mark != null && !mark.finished && mark.duration > Duration.zero;
    // Watched = finished locally, OR at/below the tracker's watched count.
    // Only applied to single-season shows, where episode numbers map cleanly
    // to the tracker's per-entry progress (avoids mis-greying across seasons).
    final epNum = ep.number?.toInt();
    final watched =
        (mark != null && mark.finished) ||
        (widget.trackerProgress != null &&
            !widget.hasMultipleSeasons &&
            epNum != null &&
            epNum <= widget.trackerProgress!);
    final resume =
        widget.hasAnyMark && fullIndex == widget.resumeIndex(widget.eps);
    final fraction = inProgress
        ? (mark.position.inMilliseconds / mark.duration.inMilliseconds).clamp(
            0.0,
            1.0,
          )
        : 0.0;
    return (
      watched: watched,
      inProgress: inProgress,
      resume: resume,
      fraction: fraction,
    );
  }

  Future<void> _jump() async {
    final n = await showDialog<int>(
      context: context,
      builder: (_) => const _JumpDialog(),
    );
    if (n == null || !mounted) return;
    // Match by episode number; fall back to a 1-based position. Searched in
    // the FILTERED list, so jumping while a scanlator is picked lands on that
    // group's chapter rather than a position in the unfiltered run.
    final eps = _displayEps;
    var local = eps.indexWhere((e) => e.number?.toInt() == n);
    if (local < 0) {
      if (_bookmarkedOnly) {
        if (n >= 1 &&
            n <= widget.eps.length &&
            widget.eps[n - 1].number == null) {
          local = eps.indexOf(widget.eps[n - 1]);
        }
      } else if (n >= 1 && n <= eps.length) {
        local = episodePositionForNumber(n, eps.length, reversed: _reverseList);
      }
    }
    if (local < 0) return;
    setState(() {
      _rangeIndex = episodeRangeIndex(
        local,
        total: eps.length,
        reversed: _reverseList,
      );
      _grid = true; // the grid makes the jumped-to episode easy to spot
      _highlightEpId = eps[local].id;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.seasonEps.isEmpty) {
      if (widget.loading) return const _EpisodeListSkeleton();
      return EmptyState(
        icon: Icons.video_library_outlined,
        message: widget.hasScheduledVideos
            ? context.l10n.episodesNotYetAired
            : context.l10n.noEpisodesAvailableFromThisSource,
        actionLabel: widget.onSwitchSource == null
            ? null
            : context.l10n.switchSource,
        onAction: widget.onSwitchSource,
      );
    }
    final store = sl<ResumeStore>();
    final groupEps = _groupEps;
    final eps = _applyBookmarkFilter(groupEps);
    final displayEps = _reverseList
        ? eps.reversed.toList(growable: false)
        : eps;
    final total = eps.length;
    // A group with fewer chapters than the one before it can leave the range
    // index past the end, so clamp before slicing.
    final rangeCount = episodeRangeCount(total);
    final maxRange = rangeCount == 0 ? 0 : rangeCount - 1;
    final rangeIndex = _rangeIndex.clamp(0, maxRange);
    final slice = episodeRangeSlice(rangeIndex, total, reversed: _reverseList);
    final visible = displayEps.sublist(slice.start, slice.end);
    final showRanges = rangeCount > 1;
    final groups = _scanlators;

    // One scrollable (slivers): the header + chips scroll with the list so the
    // tab can never overflow when the NestedScrollView hands it a tiny height
    // during a layout pass (the Column+Expanded version did).
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: _EpisodesHeader(
            movieLabel: widget.filmMeta,
            versionPicker: widget.versionPicker,
            hasMultipleSeasons:
                widget.hasMultipleSeasons && widget.filmMeta == null,
            seasons: widget.seasonSet.toList()..sort(),
            currentSeason: widget.currentSeason,
            onSelectSeason: widget.onSelectSeason,
            onRefresh: widget.onRefresh,
            reverseList: _reverseList,
            onToggleReverseList: () => setState(() {
              _reverseList = !_reverseList;
              if (rangeCount > 0) {
                _rangeIndex = rangeCount - 1 - rangeIndex;
              }
              _highlightEpId = null;
            }),
            bookmarkedOnly: _bookmarkedOnly,
            onToggleBookmarkFilter: widget.canBookmarkChapters
                ? () => setState(() {
                    _bookmarkedOnly = !_bookmarkedOnly;
                    _rangeIndex = 0;
                    _highlightEpId = null;
                  })
                : null,
            grid: _grid,
            onToggleView: () => setState(() => _grid = !_grid),
            onJump: showRanges ? _jump : null,
            isReading: widget.isReading,
            onBulkDownload: widget.onDownloadMany != null && !sl<AppMode>().isTv
                ? () => _openBulkDownload(groupEps)
                : null,
          ),
        ),
        // Only when the tracker says the show is still airing. Sits under the
        // header so it reads as part of the episode list rather than another
        // thing competing with the hero.
        if (widget.nextAiringEpisode != null && widget.nextAiringAt != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: RichText(
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                text: TextSpan(
                  style: AppText.body.copyWith(color: AppColors.textSecondary),
                  children: [
                    TextSpan(
                      text: context.l10n.episodeLabel(
                        widget.nextAiringEpisode!,
                      ),
                    ),
                    TextSpan(text: context.l10n.airsIn),
                    // The countdown carries the weight — it's the part worth
                    // glancing at; the rest is scaffolding around it.
                    TextSpan(
                      text: airsIn(widget.nextAiringAt!, long: true),
                      style: AppText.body.copyWith(
                        color: AppColors.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        // Only when a title actually has more than one group — a single
        // scanlator needs no picker, and most titles have exactly one.
        if (groups.length > 1)
          SliverToBoxAdapter(
            child: _RangeChips(
              count: groups.length + 1,
              selected: _scanlator == null
                  ? 0
                  : groups.indexOf(_scanlator!) + 1,
              labelFor: (i) => i == 0 ? context.l10n.all : groups[i - 1],
              onSelect: (i) => setState(() {
                _scanlator = i == 0 ? null : groups[i - 1];
                _rangeIndex = 0;
                _highlightEpId = null;
              }),
            ),
          ),
        if (showRanges)
          SliverToBoxAdapter(
            child: _RangeChips(
              count: rangeCount,
              episodeRanges: true,
              selected: rangeIndex,
              labelFor: (i) => episodeRangeLabel(
                displayEps,
                i,
                reversed: _reverseList,
                fallbackNumber: _bookmarkedOnly ? _chapterPosition : null,
              ),
              onSelect: (i) => setState(() {
                _rangeIndex = i;
                _highlightEpId = null;
              }),
            ),
          ),
        if (_bookmarkedOnly && eps.isEmpty)
          SliverToBoxAdapter(
            child: EmptyState(
              icon: Icons.bookmark_border_rounded,
              message: context.l10n.noBookmarkedChapters,
            ),
          )
        else if (_grid && widget.filmMeta == null)
          _buildGrid(store, visible, slice.start, total)
        else
          _buildList(store, visible, slice.start, total),
        const SliverToBoxAdapter(child: SizedBox(height: 48)),
      ],
    );
  }

  /// Opens the chapter batch sheet. "Next N" follows the reader's saved
  /// resume target, while "All" retains its original whole-list behavior.
  void _openBulkDownload(List<Episode> eps) {
    final store = sl<ChapterDownloadStore>();
    final downloader = sl<ChapterDownloader>();
    final unavailableUrls = <String>{};
    for (final chapter in eps) {
      final id = ChapterDownload.idFor(widget.downloadSourceId, chapter.url);
      if (store.isDownloaded(widget.downloadSourceId, chapter.url) ||
          downloader.isBusy(id)) {
        unavailableUrls.add(chapter.url);
      }
    }
    final pending = selectChapterDownloadRange(
      chapters: eps,
      fromIndex: 0,
      toIndex: eps.length - 1,
      unavailableUrls: unavailableUrls,
    );

    if (pending.isEmpty) {
      showAppToast(context, context.l10n.everyChapterIsAlreadyDownloaded);
      return;
    }

    final resume = widget.resumeChapter;
    final startIndex = resolveChapterDownloadStartIndex(
      chapters: eps,
      resumeChapterId: resume?.id,
      resumeChapterUrl: resume?.url,
      resumeChapterNumber: resume?.number,
    );
    // We only need to know whether each offered preset can be filled. Capping
    // this probe at the largest preset avoids allocating the entire tail of a
    // very long chapter list merely to build the sheet.
    final fromResume = selectNextChapterDownloads(
      chapters: eps,
      startIndex: startIndex,
      count: 50,
      unavailableUrls: unavailableUrls,
    );
    final counts = [
      for (final n in [10, 25, 50])
        if (fromResume.length >= n && !(startIndex == 0 && pending.length == n))
          n,
    ];

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      barrierColor: Colors.black54,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12, bottom: 8),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.textTertiary.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.downloadChapters,
                      style: AppText.headline,
                    ),
                  ),
                  Text(
                    context.l10n.notSavedCount(pending.length),
                    style: AppText.caption,
                  ),
                ],
              ),
            ),
            for (final n in counts)
              Builder(
                builder: (context) {
                  final chapters = selectNextChapterDownloads(
                    chapters: eps,
                    startIndex: startIndex,
                    count: n,
                    unavailableUrls: unavailableUrls,
                  );
                  final first = eps.indexOf(chapters.first);
                  final last = eps.indexOf(chapters.last);
                  return ListTile(
                    leading: Icon(
                      Icons.file_download_outlined,
                      color: AppColors.accent,
                    ),
                    title: Text(
                      context.l10n.nextCount(n),
                      style: AppText.body.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      '${chapterNumberLabel(eps, first)} – '
                      '${chapterNumberLabel(eps, last)}',
                      style: AppText.caption.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _enqueueAll(chapters);
                    },
                  );
                },
              ),
            ListTile(
              leading: Icon(Icons.tune_rounded, color: AppColors.accent),
              title: Text(
                context.l10n.custom,
                style: AppText.body.copyWith(color: AppColors.textPrimary),
              ),
              onTap: () async {
                Navigator.pop(sheetContext);
                final range = await showModalBottomSheet<({int from, int to})>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: AppColors.surface,
                  barrierColor: Colors.black54,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(20),
                    ),
                  ),
                  builder: (_) => ChapterDownloadRangeSheet(
                    chapters: eps,
                    initialFromIndex: startIndex,
                    initialToIndex: (startIndex + 9).clamp(0, eps.length - 1),
                    unavailableUrls: unavailableUrls,
                  ),
                );
                if (range == null || !mounted) return;
                final chapters = selectChapterDownloadRange(
                  chapters: eps,
                  fromIndex: range.from,
                  toIndex: range.to,
                  unavailableUrls: unavailableUrls,
                );
                if (chapters.isNotEmpty) _enqueueAll(chapters);
              },
            ),
            ListTile(
              leading: Icon(
                Icons.download_for_offline_outlined,
                color: AppColors.accent,
              ),
              title: Text(
                context.l10n.allCount(pending.length),
                style: AppText.body.copyWith(color: AppColors.textPrimary),
              ),
              subtitle: pending.length > 50
                  ? Text(
                      context.l10n.thisWillTakeAWhileAndUseALotOfStorage,
                      style: AppText.caption,
                    )
                  : null,
              onTap: () {
                Navigator.pop(sheetContext);
                _enqueueAll(pending);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _enqueueAll(List<Episode> chapters) async {
    // A long series can be thousands of chapters, and one tap shouldn't commit
    // to that much storage and traffic without saying so out loud.
    if (chapters.length > 50) {
      final ok = await AppDialog.confirm(
        context,
        title: context.l10n.downloadChaptersQuestion(chapters.length),
        message: context.l10n.chapterOneAtATimeWarning,
        confirmLabel: context.l10n.download,
      );
      if (ok != true) return;
      if (!mounted) return;
    }
    await widget.onDownloadMany!(chapters);
    if (!mounted) return;
    showAppToast(context, context.l10n.queuedChapters(chapters.length));
  }

  Widget _buildList(
    ResumeStore store,
    List<Episode> visible,
    int offset,
    int total,
  ) {
    return SliverList.builder(
      itemCount: visible.length,
      itemBuilder: (context, i) {
        final ep = visible[i];
        final fullIndex = widget.eps.indexOf(ep);
        final st = _stateFor(store, ep, fullIndex);
        final fallbackNumber = _reverseList
            ? total - offset - i
            : offset + i + 1;
        final epNum =
            ep.number?.toInt() ??
            (_bookmarkedOnly ? fullIndex + 1 : fallbackNumber);
        final singleMovie = widget.filmMeta != null && widget.eps.length == 1;
        final displayTitle =
            singleMovie && (widget.filmTitle?.isNotEmpty ?? false)
            ? widget.filmTitle!
            : widget.hasMultipleSeasons
            ? cleanTitle(ep.title)
            : ep.title;
        if (widget.isReading) {
          return RepaintBoundary(
            child: _ChapterRow(
              ep: ep,
              number: epNum,
              displayTitle: displayTitle,
              coverUrl: widget.coverUrl,
              coverHeaders: widget.coverHeaders,
              isRead: st.watched,
              isInProgress: st.inProgress,
              fraction: st.fraction,
              onTap: () => widget.onOpen(fullIndex),
              onLongPress: widget.onEpisodeMenu == null
                  ? null
                  : () => widget.onEpisodeMenu!(fullIndex),
              onDownload: () => widget.onDownload(ep),
              bookmarked: widget.canBookmarkChapters && _isBookmarked(ep),
              onToggleBookmark: widget.canBookmarkChapters
                  ? () => _toggleBookmark(ep)
                  : null,
              sourceId: widget.sourceId,
              downloadSourceId: widget.downloadSourceId,
            ),
          );
        }
        final countKey = widget.commentKeyOf?.call(ep);
        return RepaintBoundary(
          child: ValueListenableBuilder<Map<String, int>>(
            valueListenable:
                widget.commentCounts ?? ValueNotifier(const <String, int>{}),
            builder: (context, counts, _) => _EpisodeRow(
            commentCount: countKey == null ? 0 : (counts[countKey] ?? 0),
            ep: ep,
            epNum: epNum,
            isMovie: singleMovie,
            displayTitle: displayTitle,
            filler: isFillerEpisode(
              ep,
              widget.fillerEps,
              fallbackNumber: epNum,
            ),
            coverUrl: widget.coverUrl,
            coverHeaders: widget.coverHeaders,
            isWatched: st.watched,
            isInProgress: st.inProgress,
            isResume: st.resume,
            fraction: st.fraction,
            onTap: () => widget.onOpen(fullIndex),
            onLongPress: widget.onEpisodeMenu == null
                ? null
                : () => widget.onEpisodeMenu!(fullIndex),
            onDownload: () => widget.onDownload(ep),
            sourceId: widget.sourceId,
            showId: widget.showId,
            ),
          ),
        );
      },
    );
  }

  Widget _buildGrid(
    ResumeStore store,
    List<Episode> visible,
    int offset,
    int total,
  ) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      sliver: SliverGrid.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 5,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          childAspectRatio: 1.15,
        ),
        itemCount: visible.length,
        itemBuilder: (context, i) {
          final ep = visible[i];
          final fullIndex = widget.eps.indexOf(ep);
          final st = _stateFor(store, ep, fullIndex);
          final fallbackNumber = _reverseList
              ? total - offset - i
              : offset + i + 1;
          final epNum =
              ep.number?.toInt() ??
              (_bookmarkedOnly ? fullIndex + 1 : fallbackNumber);
          return _EpisodeGridTile(
            number: epNum,
            isWatched: st.watched,
            isInProgress: st.inProgress,
            isResume: st.resume,
            isFiller: ep.filler,
            bookmarked: widget.canBookmarkChapters && _isBookmarked(ep),
            highlight: _highlightEpId == ep.id,
            fraction: st.fraction,
            available: ep.available,
            onTap: () => widget.onOpen(fullIndex),
            onLongPress: widget.onEpisodeMenu == null
                ? null
                : () => widget.onEpisodeMenu!(fullIndex),
          );
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Episodes header with a season picker for multi-season titles.
// ─────────────────────────────────────────────────────────────────────────────

class _EpisodesHeader extends StatelessWidget {
  const _EpisodesHeader({
    this.movieLabel,
    this.versionPicker,
    required this.hasMultipleSeasons,
    required this.seasons,
    required this.currentSeason,
    required this.onSelectSeason,
    this.onRefresh,
    required this.reverseList,
    required this.onToggleReverseList,
    required this.bookmarkedOnly,
    this.onToggleBookmarkFilter,
    required this.grid,
    required this.onToggleView,
    this.onJump,
    this.isReading = false,
    this.onBulkDownload,
  });

  final String? movieLabel;
  final Widget? versionPicker;
  final bool hasMultipleSeasons;
  final List<int> seasons;
  final int currentSeason;
  final ValueChanged<int> onSelectSeason;

  /// Force-refresh the list past the source cache; null hides the menu item.
  final Future<void> Function()? onRefresh;
  final bool reverseList;
  final VoidCallback onToggleReverseList;
  final bool bookmarkedOnly;
  final VoidCallback? onToggleBookmarkFilter;

  /// Whether the grid view is active (toggles the view icon).
  final bool grid;
  final VoidCallback onToggleView;

  /// Jump-to-episode; null hides the button (short seasons don't need it).
  final VoidCallback? onJump;

  /// True for reading types — the single-season label reads "Chapters".
  final bool isReading;

  /// Download a run of chapters at once; null hides the button. Reading only —
  /// a 200-chapter manga one tap at a time isn't a feature.
  final VoidCallback? onBulkDownload;

  Widget _circle(IconData icon, VoidCallback onTap, {String? semanticLabel}) =>
      Semantics(
        button: true,
        label: semanticLabel,
        child: Material(
          color: AppColors.surface2,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(icon, color: AppColors.textPrimary, size: 20),
            ),
          ),
        ),
      );

  Widget _toggleMenuLabel(IconData icon, String label, bool checked) =>
      Semantics(
        checked: checked,
        child: Row(
          children: [
            Icon(icon, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 20,
              height: 20,
              child: checked ? const Icon(Icons.check_rounded, size: 18) : null,
            ),
          ],
        ),
      );

  Future<void> _openSheet(BuildContext context) async {
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.surface,
      barrierColor: Colors.black54,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) =>
          _SeasonSheet(seasons: seasons, currentSeason: currentSeason),
    );
    if (picked != null) onSelectSeason(picked);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      child: Row(
        children: [
          // Left: season dropdown pill (multi-season) or a plain label.
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: hasMultipleSeasons
                  ? Material(
                      color: AppColors.surface2,
                      borderRadius: BorderRadius.circular(10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _openSheet(context),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  context.l10n.seasonNumber(currentSeason),
                                  style: AppText.headline,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 6),
                              const Icon(
                                Icons.keyboard_arrow_down_rounded,
                                color: AppColors.textPrimary,
                                size: 22,
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : Text(
                      movieLabel ??
                          (isReading
                              ? context.l10n.chapters
                              : context.l10n.episodes),
                      style: AppText.headline,
                    ),
            ),
          ),
          if (versionPicker case final picker?) ...[
            const SizedBox(width: 8),
            picker,
            const SizedBox(width: 8),
          ],
          // Right: episode actions.
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (onBulkDownload != null) ...[
                _circle(
                  Icons.download_rounded,
                  onBulkDownload!,
                  semanticLabel: context.l10n.downloadChapters,
                ),
                const SizedBox(width: 8),
              ],
              if (onJump != null) ...[
                _circle(
                  Icons.search_rounded,
                  onJump!,
                  semanticLabel: context.l10n.findEpisode,
                ),
                const SizedBox(width: 8),
              ],
              if (movieLabel == null) ...[
                _circle(
                  grid ? Icons.view_list_rounded : Icons.grid_view_rounded,
                  onToggleView,
                  semanticLabel: grid
                      ? context.l10n.listView
                      : context.l10n.gridView,
                ),
                const SizedBox(width: 8),
              ],
              PopupMenuButton<_EpisodesHeaderAction>(
                tooltip: context.l10n.more,
                icon: const Icon(Icons.more_vert_rounded, size: 20),
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.surface2,
                  fixedSize: const Size.square(36),
                  minimumSize: const Size.square(36),
                  maximumSize: const Size.square(36),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: const CircleBorder(),
                ),
                color: AppColors.surface,
                surfaceTintColor: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                onSelected: (action) {
                  switch (action) {
                    case _EpisodesHeaderAction.reverseList:
                      onToggleReverseList();
                    case _EpisodesHeaderAction.bookmarked:
                      onToggleBookmarkFilter?.call();
                    case _EpisodesHeaderAction.refresh:
                      onRefresh?.call();
                      showAppToast(
                        context,
                        isReading
                            ? context.l10n.refreshingChapters
                            : context.l10n.refreshingEpisodes,
                      );
                  }
                },
                itemBuilder: (context) => [
                  if (onRefresh != null)
                    PopupMenuItem(
                      value: _EpisodesHeaderAction.refresh,
                      child: Row(
                        children: [
                          const Icon(Icons.refresh_rounded, size: 20),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              isReading
                                  ? context.l10n.refreshChapters
                                  : context.l10n.refreshEpisodes,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  PopupMenuItem(
                    value: _EpisodesHeaderAction.reverseList,
                    child: _toggleMenuLabel(
                      Icons.swap_vert_rounded,
                      context.l10n.reverseList,
                      reverseList,
                    ),
                  ),
                  if (onToggleBookmarkFilter != null)
                    PopupMenuItem(
                      value: _EpisodesHeaderAction.bookmarked,
                      child: _toggleMenuLabel(
                        Icons.bookmark_border_rounded,
                        context.l10n.bookmarked,
                        bookmarkedOnly,
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 8),
              // The ⓘ that used to sit here jumped to the Details tab — which
              // is a tap away in the tab bar directly above it. Two controls,
              // same destination, inches apart.
            ],
          ),
        ],
      ),
    );
  }
}

enum _EpisodesHeaderAction { refresh, reverseList, bookmarked }

// Dark, rounded-top bottom sheet listing the available seasons with a coral
// check on the current one. Returns the picked season via Navigator.pop.
class _SeasonSheet extends StatelessWidget {
  const _SeasonSheet({required this.seasons, required this.currentSeason});

  final List<int> seasons;
  final int currentSeason;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Grab handle.
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 6),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.textTertiary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(context.l10n.seasons, style: AppText.title),
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 8),
              itemCount: seasons.length,
              itemBuilder: (context0, i) {
                final s = seasons[i];
                final selected = s == currentSeason;
                return InkWell(
                  onTap: () => Navigator.of(context0).pop(s),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 14,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.l10n.seasonNumber(s),
                            style: AppText.body.copyWith(
                              color: selected
                                  ? AppColors.textPrimary
                                  : AppColors.textSecondary,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        if (selected)
                          Icon(
                            Icons.check_rounded,
                            color: AppColors.accent,
                            size: 22,
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Range chips — horizontal "1–50 / 51–100 / …" selector for long seasons so
// big anime stay navigable without endless scrolling. Selected chip is coral.
// ─────────────────────────────────────────────────────────────────────────────

class _RangeChips extends StatelessWidget {
  const _RangeChips({
    required this.count,
    required this.selected,
    required this.labelFor,
    required this.onSelect,
    this.episodeRanges = false,
  });

  final int count;
  final int selected;
  final String Function(int) labelFor;
  final ValueChanged<int> onSelect;
  final bool episodeRanges;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: episodeRanges ? 40 : 42,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        itemCount: count,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final sel = i == selected;
          return Material(
            color: sel ? AppColors.accent : AppColors.surface2,
            borderRadius: BorderRadius.circular(episodeRanges ? 999 : 9),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => onSelect(i),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: episodeRanges ? 12 : 14,
                ),
                child: Center(
                  child: Text(
                    labelFor(i),
                    style: AppText.caption.copyWith(
                      color: sel ? Colors.white : AppColors.textSecondary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Compact episode-number tile for the grid view — coral when it's the resume
// target, dimmed + ✓ when watched, a filler dot, and a resume bar when partly
// watched. Outlined briefly after a jump.
// ─────────────────────────────────────────────────────────────────────────────

class _EpisodeGridTile extends StatelessWidget {
  const _EpisodeGridTile({
    required this.number,
    required this.isWatched,
    required this.isInProgress,
    required this.isResume,
    required this.isFiller,
    required this.highlight,
    required this.fraction,
    required this.onTap,
    this.onLongPress,
    this.available = true,
    this.bookmarked = false,
  });

  final int number;
  final bool isWatched;
  final bool isInProgress;
  final bool isResume;
  final bool isFiller;
  final bool highlight;
  final bool bookmarked;
  final double fraction;

  /// False when no matched source has this episode — see [Episode.available].
  final bool available;
  final VoidCallback onTap;

  /// Long-press opens the "play this episode with" sheet. Optional so the
  /// reading path can leave it off — a chapter opens the reader, where a
  /// player picker has nothing to say.
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final bg = isResume
        ? AppColors.accent
        : (isWatched ? AppColors.surface : AppColors.surface2);
    // Nothing has this one yet — same dimming the list row uses, so the two
    // views agree about which numbers will actually open.
    final fg = !available
        ? AppColors.textTertiary
        : isResume
        ? Colors.white
        : (isWatched ? AppColors.textTertiary : AppColors.textPrimary);
    final side = highlight
        ? BorderSide(color: AppColors.accent, width: 2)
        : (isResume
              ? BorderSide.none
              : const BorderSide(color: AppColors.hairline, width: 0.5));

    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: side,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Stack(
          children: [
            Center(
              child: Text(
                '$number',
                style: AppText.body.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (isWatched && !isResume)
              const Positioned(
                top: 4,
                right: 4,
                child: Icon(
                  Icons.check_rounded,
                  size: 13,
                  color: AppColors.textTertiary,
                ),
              ),
            if (bookmarked)
              PositionedDirectional(
                top: 4,
                start: 4,
                child: Icon(
                  Icons.bookmark_rounded,
                  size: 13,
                  color: AppColors.accent,
                  semanticLabel: context.l10n.bookmarked,
                ),
              )
            else if (isFiller)
              const Positioned(
                top: 6,
                left: 6,
                child: SizedBox(
                  width: 6,
                  height: 6,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.textTertiary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            if (isInProgress)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _ThumbnailProgressBar(fraction: fraction),
              ),
          ],
        ),
      ),
    );
  }
}

// Small number-input dialog for "jump to episode".
class _JumpDialog extends StatefulWidget {
  const _JumpDialog();

  @override
  State<_JumpDialog> createState() => _JumpDialogState();
}

class _JumpDialogState extends State<_JumpDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(int.tryParse(_ctrl.text.trim()));

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(context.l10n.goToEpisode, style: AppText.headline),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        style: AppText.body.copyWith(color: AppColors.textPrimary),
        decoration: InputDecoration(
          hintText: context.l10n.episodeNumber,
          hintStyle: AppText.body.copyWith(color: AppColors.textTertiary),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.cancel, style: AppText.body),
        ),
        TextButton(
          onPressed: _submit,
          child: Text(
            'Go',
            style: AppText.body.copyWith(color: AppColors.accent),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Reading (manga/novel) chapter row — the minimal counterpart to _EpisodeRow.
// A 44×62 portrait cover (the series art, dimmed once read), the chapter title
// with no "14." prefix (sources put the number in the title already), a muted
// meta line, and a hairline accent bar while a chapter is part-read. No play
// glyph, no tick, no badges — none of that means anything for a chapter.
//
// Deliberately a separate widget rather than a flag inside _EpisodeRow: it
// needs a third of _EpisodeRow's inputs, and this way the streaming row's code
// is untouched.
// ─────────────────────────────────────────────────────────────────────────────

class _ChapterRow extends StatelessWidget {
  const _ChapterRow({
    required this.ep,
    required this.number,
    required this.displayTitle,
    required this.coverUrl,
    required this.coverHeaders,
    required this.isRead,
    required this.isInProgress,
    required this.fraction,
    required this.onTap,
    this.onLongPress,
    required this.onDownload,
    required this.sourceId,
    required this.downloadSourceId,
    this.bookmarked = false,
    this.onToggleBookmark,
  });

  /// Key on the portrait cover — the one structural marker that tells a
  /// chapter row apart from an episode row (see chapter row tests).
  static const coverKey = Key('chapterCover');

  final Episode ep;
  final int number;
  final String displayTitle;
  final String coverUrl;
  final Map<String, String>? coverHeaders;
  final bool isRead;
  final bool isInProgress;
  final double fraction;
  final VoidCallback onTap;

  /// The chapter actions menu — mark read, mark this and all above. A chapter
  /// row is NOT an episode row (that's the point of this class), so it needs
  /// its own: wiring the menu up to [_EpisodeRow] alone left reading with no
  /// long-press at all.
  final VoidCallback? onLongPress;
  final VoidCallback onDownload;
  final bool bookmarked;
  final VoidCallback? onToggleBookmark;
  final String sourceId;

  /// The source holding the chapter files — the matched extension for a
  /// metadata title, where [sourceId] is the pseudo-source.
  final String downloadSourceId;

  @override
  Widget build(BuildContext context) {
    final title = displayTitle.trim().isNotEmpty
        ? displayTitle.trim()
        : context.l10n.chapterLabel(number);
    final meta = chapterMetaLine(context.l10n, ep);
    final art = (ep.thumbnail != null && ep.thumbnail!.isNotEmpty)
        ? ep.thumbnail!
        : coverUrl;

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      splashColor: AppColors.accentSoft,
      highlightColor: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: [
            SizedBox(
              key: coverKey,
              width: 44,
              height: 62,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Opacity(
                  opacity: isRead ? 0.45 : 1,
                  child: art.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: art,
                          cacheManager: AppImageCache.cacheManagerOrDefault,
                          httpHeaders: coverHeaders,
                          fit: BoxFit.cover,
                          memCacheWidth: 140,
                          placeholder: (c, u) =>
                              ColoredBox(color: AppColors.surface2),
                          errorWidget: (c, u, e) =>
                              ColoredBox(color: AppColors.surface2),
                        )
                      : ColoredBox(color: AppColors.surface2),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: AppText.body.copyWith(
                      color: isRead
                          ? AppColors.textTertiary
                          : AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  // Dropped entirely when the source gives us nothing to put
                  // here, so the row shrinks instead of holding blank space.
                  if (meta != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      meta,
                      style: AppText.caption.copyWith(
                        color: isRead
                            ? AppColors.textTertiary
                            : AppColors.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (isInProgress && fraction > 0) ...[
                    const SizedBox(height: 6),
                    FractionallySizedBox(
                      widthFactor: fraction.clamp(0.0, 1.0),
                      alignment: AlignmentDirectional.centerStart,
                      child: Container(
                        height: 2,
                        decoration: BoxDecoration(
                          color: AppColors.accent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (onToggleBookmark != null)
              IconButton(
                tooltip: bookmarked
                    ? context.l10n.removeChapterBookmark
                    : context.l10n.bookmarkChapter,
                icon: Icon(
                  bookmarked
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_border_rounded,
                  color: bookmarked
                      ? AppColors.accent
                      : AppColors.textSecondary,
                  size: 20,
                ),
                onPressed: onToggleBookmark,
              ),
            // Same rule as the episode row: phone only. Reading is phone-only
            // anyway, but a TV chapter list would still reach this.
            if (!sl<AppMode>().isTv) ...[
              const SizedBox(width: 8),
              _ChapterDownloadIcon(
                sourceId: downloadSourceId,
                chapterUrl: ep.url,
                onDownload: onDownload,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Netflix episode block — a Column per episode (NO divider lines, whitespace
// instead):  Row[ rounded ~116px 16:9 thumb + centered play-circle (watched dim
// / ✓ / resume bar) | "N. Title" bold + date under + CONTINUE/FILLER badges |
// download icon ]  then, when the episode has a date, a muted line full-width
// below. Our model has no per-episode synopsis/duration, so we surface the air
// date in the below-row slot and omit it gracefully when absent (no faked data).
// ─────────────────────────────────────────────────────────────────────────────

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    this.isMovie = false,
    required this.ep,
    required this.epNum,
    required this.displayTitle,
    required this.coverUrl,
    required this.coverHeaders,
    required this.isWatched,
    required this.isInProgress,
    required this.isResume,
    required this.fraction,
    required this.onTap,
    this.onLongPress,
    required this.onDownload,
    required this.sourceId,
    required this.showId,
    this.filler = false,
    this.commentCount = 0,
  });

  final int commentCount;
  final bool isMovie;
  final Episode ep;
  final int epNum;
  final String displayTitle;
  final bool filler;
  final String coverUrl;
  final Map<String, String>? coverHeaders;
  final bool isWatched;
  final bool isInProgress;
  final bool isResume;
  final double fraction;
  final VoidCallback onTap;

  /// Long-press opens the "play this episode with" sheet. Optional so the
  /// reading path can leave it off — a chapter opens the reader, where a
  /// player picker has nothing to say.
  final VoidCallback? onLongPress;
  final VoidCallback onDownload;
  final String sourceId;
  final String showId;

  @override
  Widget build(BuildContext context) {
    // Listed by the catalogue, absent from every matched source. Kept in the
    // list — an airing show's next episode genuinely exists — but dimmed and
    // labelled, so it reads as "not yet" rather than as a row that silently
    // does nothing.
    final unavailable = !ep.available;
    final titleColor = unavailable
        ? AppColors.textTertiary
        : isResume
        ? AppColors.accent
        : (isWatched ? AppColors.textSecondary : AppColors.textPrimary);

    final thumbUrl = (ep.thumbnail != null && ep.thumbnail!.isNotEmpty)
        ? ep.thumbnail!
        : coverUrl;

    // Air date stays as a small line next to the title; the episode synopsis
    // (AniZip/TMDB, ~3 lines) spans full width below the row — under the image
    // too, CloudStream-style.
    final desc = (ep.description != null && ep.description!.trim().isNotEmpty)
        ? ep.description!.trim()
        : null;
    // Runtime · air date. The rating now rides as a chip on the thumbnail
    // (always fully visible) instead of getting clipped on this cramped line.
    final metaLine = unavailable
        // Already worded by the catalogue layer — "Airs 12 Sep" when the
        // tracker knows it isn't out, else the one source we actually asked.
        // Anything stronger would be a claim nobody verified (see
        // Episode.unavailable).
        ? ep.unavailable!
        : [
            if (ep.runtimeMinutes != null) '${ep.runtimeMinutes} min',
            if (ep.date != null && ep.date!.trim().isNotEmpty) ep.date!.trim(),
          ].join('  ·  ');

    // Prefer the real AniZip/TMDB title when the source only gave a generic
    // "Episode N" (or nothing); keep the source's own title when it has a real
    // one.
    final srcTitle = displayTitle.trim();
    final titleText =
        episodeDisplayTitle(ep, sourceTitle: srcTitle, number: epNum) ?? '';
    final heading = isMovie
        ? (srcTitle.isNotEmpty ? srcTitle : context.l10n.movie)
        : titleText.isNotEmpty
        ? '$epNum. $titleText'
        : context.l10n.episodeLabel(epNum);

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      splashColor: AppColors.accentSoft,
      highlightColor: AppColors.surface,
      child: Padding(
        // Generous vertical spacing between episodes (whitespace, no dividers).
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Rounded 16:9 thumbnail with a centered play-circle.
                SizedBox(
                  width: 116,
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          thumbUrl.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: thumbUrl,
                                  cacheManager:
                                      AppImageCache.cacheManagerOrDefault,
                                  httpHeaders: coverHeaders,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 320,
                                  placeholder: (c, u) =>
                                      ColoredBox(color: AppColors.surface2),
                                  errorWidget: (c, u, e) =>
                                      ColoredBox(color: AppColors.surface2),
                                )
                              : ColoredBox(color: AppColors.surface2),
                          if (isWatched)
                            const DecoratedBox(
                              decoration: BoxDecoration(
                                color: Color(0x73000000),
                              ),
                              child: SizedBox.expand(),
                            ),
                          // Centered play-circle (white ring like the ref).
                          Center(
                            child: DecoratedBox(
                              decoration: const BoxDecoration(
                                color: Color(0x59000000),
                                shape: BoxShape.circle,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(7),
                                child: Icon(
                                  unavailable
                                      ? Icons.hourglass_empty_rounded
                                      : Icons.play_arrow_rounded,
                                  color: unavailable
                                      ? Colors.white70
                                      : Colors.white,
                                  size: 22,
                                ),
                              ),
                            ),
                          ),
                          if (commentCount > 0)
                            Positioned(
                              bottom: 4,
                              right: 4,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: const Color(0xB3000000),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 2,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        CupertinoIcons.chat_bubble_2_fill,
                                        color: Colors.white,
                                        size: 10,
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        commentCount > 99
                                            ? '99+'
                                            : '$commentCount',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          height: 1.1,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          if (isWatched)
                            const Positioned(
                              top: 4,
                              right: 4,
                              child: Icon(
                                Icons.check_circle,
                                color: Colors.white,
                                size: 16,
                              ),
                            ),
                          // Rating chip — top-left so it never overlaps the
                          // watched check (top-right); always fully visible,
                          // unlike the old inline "★ 8.0" that got clipped.
                          if (ep.rating != null)
                            Positioned(
                              top: 4,
                              left: 4,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: const Color(0xB3000000),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 2,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.star_rounded,
                                        color: Color(0xFFFFC107),
                                        size: 11,
                                      ),
                                      const SizedBox(width: 2),
                                      Text(
                                        ep.rating!.toStringAsFixed(1),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          height: 1.1,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          if (isInProgress)
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: _ThumbnailProgressBar(fraction: fraction),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                // Title + date/duration under + badges.
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        heading,
                        style: AppText.body.copyWith(
                          color: titleColor,
                          fontWeight: isResume
                              ? FontWeight.w800
                              : FontWeight.w700,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (metaLine.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          metaLine,
                          style: AppText.caption.copyWith(
                            color: AppColors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      if (isResume || filler) ...[
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            if (isResume)
                              TagBadge(text: context.l10n.continueBadge),
                            if (isResume && filler) const SizedBox(width: 6),
                            if (filler)
                              TagBadge(text: context.l10n.fillerBadge),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                // Per-episode download icon (phone only). On TV it's redundant
                // clutter next to the main Download button + hard to focus, so
                // it's hidden — the TV path downloads via the Download action.
                if (!sl<AppMode>().isTv) ...[
                  const SizedBox(width: 8),
                  _EpisodeDownloadIcon(
                    sourceId: sourceId,
                    showId: showId,
                    episodeId: ep.id,
                    onTap: onDownload,
                  ),
                ],
              ],
            ),
            // Full-width synopsis under the whole row (under the image too).
            if (desc != null) ...[
              const SizedBox(height: 8),
              Text(
                desc,
                style: AppText.caption.copyWith(
                  color: AppColors.textSecondary,
                  fontStyle: FontStyle.italic,
                  height: 1.4,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// Per-chapter download icon (manga/novel). Watches the downloader for live
// progress and the store for what's already saved, so only this row rebuilds.
// A chapter that failed shows the plain download glyph again — enqueueing it
// again is the retry, and it picks up the pages already in the .part folder.
class _ChapterDownloadIcon extends StatelessWidget {
  const _ChapterDownloadIcon({
    required this.sourceId,
    required this.chapterUrl,
    required this.onDownload,
  });

  final String sourceId;
  final String chapterUrl;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final downloader = sl<ChapterDownloader>();
    final store = sl<ChapterDownloadStore>();
    final id = ChapterDownload.idFor(sourceId, chapterUrl);
    return ListenableBuilder(
      listenable: Listenable.merge([downloader, store.listenable()]),
      builder: (context, _) {
        final live = downloader.inFlight[id];
        if (live != null) {
          return _button(
            tooltip: context.l10n.cancelDownload,
            onPressed: () => unawaited(downloader.cancel(id)),
            icon: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                value: live.progress > 0 ? live.progress : null,
                strokeWidth: 2.4,
                color: AppColors.accent,
                backgroundColor: AppColors.surface2,
              ),
            ),
          );
        }
        if (store.isDownloaded(sourceId, chapterUrl)) {
          return _button(
            tooltip: context.l10n.downloaded,
            onPressed: () => _offerDelete(context, store, id),
            icon: Icon(
              Icons.check_circle_rounded,
              color: AppColors.accent,
              size: 24,
            ),
          );
        }
        return _button(
          tooltip: context.l10n.downloadChapter,
          onPressed: onDownload,
          icon: const Icon(
            Icons.file_download_outlined,
            color: AppColors.textPrimary,
            size: 24,
          ),
        );
      },
    );
  }

  Widget _button({
    required String tooltip,
    required VoidCallback onPressed,
    required Widget icon,
  }) => IconButton(
    onPressed: onPressed,
    visualDensity: VisualDensity.compact,
    splashRadius: 22,
    tooltip: tooltip,
    icon: icon,
  );

  void _offerDelete(
    BuildContext context,
    ChapterDownloadStore store,
    String id,
  ) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      barrierColor: Colors.black54,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                Icons.delete_outline_rounded,
                color: AppColors.accent,
              ),
              title: Text(
                context.l10n.deleteDownload,
                style: AppText.body.copyWith(color: AppColors.accent),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                unawaited(store.remove(id));
              },
            ),
          ],
        ),
      ),
    );
  }
}

// Per-episode download icon — self-updates from the DownloadManager so the
// row reflects live progress without the whole list rebuilding.
typedef _EpisodeDownloadIcon = EpisodeDownloadIcon;
