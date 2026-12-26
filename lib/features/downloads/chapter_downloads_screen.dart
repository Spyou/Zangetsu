import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:hive/hive.dart';

import '../../core/di/injector.dart';
import '../../core/download/chapter_download.dart';
import '../../core/download/chapter_download_store.dart';
import '../../core/download/chapter_downloader.dart';
import '../../core/models/episode.dart';
import '../../core/reading/read_store.dart';
import '../../core/mode/content_mode.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/states.dart';
import '../../l10n/l10n.dart';
import '../reader/manga_reader_screen.dart';
import '../reader/novel_reader_screen.dart';
import '../../core/ui/poster_card.dart' show posterGridColumns;
import 'download_library_widgets.dart';
import 'download_row.dart';
import 'local_list_ui.dart';
import 'choose_download_folder.dart';

/// Saved chapters for one reading mode.
///
/// One screen per mode rather than a shared list: manga is pages and novels
/// are text, they're browsed in different places, and mixing them under the
/// episode downloads made the video screen read like a dumping ground.
class ChapterDownloadsScreen extends StatefulWidget {
  const ChapterDownloadsScreen({
    super.key,
    required this.mode,
    this.embedded = false,
    this.query,
  });

  final ContentMode mode;
  final bool embedded;
  final String? query;

  @override
  State<ChapterDownloadsScreen> createState() => _ChapterDownloadsScreenState();
}

class _ChapterDownloadsScreenState extends State<ChapterDownloadsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  String get _effectiveQuery => widget.query ?? _query;

  /// Show keys the user has expanded. Empty = all collapsed.
  final Set<String> _expanded = <String>{};

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toggle(String key) => setState(() {
    if (!_expanded.remove(key)) _expanded.add(key);
  });

  bool _matchesQuery(ChapterDownload c) {
    final q = _effectiveQuery.trim().toLowerCase();
    return q.isEmpty ||
        c.showTitle.toLowerCase().contains(q) ||
        c.chapterTitle.toLowerCase().contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final store = sl<ChapterDownloadStore>();
    final isNovel = widget.mode == ContentMode.novel;
    final l10n = context.l10n;
    // Only the box is watched here. The downloader fires per page, and
    // rebuilding a few thousand rows twice a second for a progress bar on one
    // of them is what made this screen crawl — the progress tiles subscribe
    // to it themselves instead.
    final content = ValueListenableBuilder<Box<Map>>(
      valueListenable: store.listenable(),
      builder: (context, box, _) {
        final all = store.all();
        if (!all.any((c) => c.mode == widget.mode)) {
          return EmptyDownloads(
            icon: isNovel ? Icons.article_outlined : Icons.menu_book_outlined,
            message: isNovel
                ? l10n.novelChaptersYouDownloadAppearHere
                : l10n.mangaChaptersYouDownloadAppearHere,
          );
        }
        if (widget.embedded) return _embeddedLibrary(all, l10n);
        final sections = _sections(all, l10n);
        return Column(
          children: [
            _searchField(),
            Expanded(
              // Lazily — a saved series can be thousands of rows, and the
              // eager ListView built every one of them before the first
              // frame.
              child: ListView.builder(
                itemCount: sections.length,
                itemBuilder: (context, i) => sections[i](),
              ),
            ),
          ],
        );
      },
    );
    return widget.embedded
        ? content
        : Scaffold(
            backgroundColor: AppColors.bg,
            appBar: floatingGlassPageAppBar(
              settingsAppBar(
                isNovel ? l10n.novelDownloads : l10n.mangaDownloads,
              ),
              keepBottom: false,
            ),
            body: content,
          );
  }

  /// What's running (plus anything that failed, so it can be cleared), then
  /// what's saved grouped by show. [ChapterDownloadStore.all] is already
  /// newest-first, so filling the map in that order puts the newest show's
  /// group first for free.
  List<Widget Function()> _sections(
    List<ChapterDownload> all,
    AppLocalizations l10n, {
    bool activeOnly = false,
  }) {
    final downloader = sl<ChapterDownloader>();
    final live = Map<String, ChapterDownload>.fromEntries(
      downloader.inFlight.entries.where((e) => e.value.mode == widget.mode),
    );
    final saved = all
        .where((c) => c.mode == widget.mode)
        .where(_matchesQuery)
        .toList();

    final active = <ChapterDownload>[
      ...live.values.where(_matchesQuery),
      // Not running and not done = a run that died or errored; the box reports
      // both as failed (see ChapterDownload.fromJson).
      ...saved.where(
        (c) =>
            !live.containsKey(c.id) && c.status == ChapterDownloadStatus.failed,
      ),
    ];

    final byShow = <String, List<ChapterDownload>>{};
    for (final c in saved) {
      if (c.status != ChapterDownloadStatus.done) continue;
      (byShow['${c.sourceId}|${c.showId}'] ??= <ChapterDownload>[]).add(c);
    }

    final running = active.where((c) => live.containsKey(c.id)).length;
    final failed = active.length - running;

    return [
      if (active.isNotEmpty) ...[
        () => _sectionHeader(
          l10n.downloadingSection,
          // Cancelling a big queue an X at a time isn't realistic, so the stop
          // lives up here where it covers the lot.
          action: running > 0 ? l10n.stopAllCount(running) : null,
          onAction: running > 0 ? () => _confirmStopAll(running, l10n) : null,
          extra: failed > 0 ? l10n.clearFailedCount(failed) : null,
          onExtra: failed > 0 ? () => _clearFailed(l10n) : null,
        ),
        for (final c in active)
          () => _ChapterProgressTile(
            id: c.id,
            fallback: c,
            compact: widget.embedded,
          ),
      ],
      if (!activeOnly && byShow.isNotEmpty) ...[
        () => _sectionHeader(l10n.downloaded),
        for (final e in byShow.entries)
          () => _ChapterGroup(
            chapters: e.value,
            // Searching reveals the matches instead of making the user expand
            // every group.
            expanded:
                _effectiveQuery.trim().isNotEmpty || _expanded.contains(e.key),
            onToggle: () => _toggle(e.key),
          ),
      ],
    ];
  }

  Widget _embeddedLibrary(List<ChapterDownload> all, AppLocalizations l10n) {
    final active = _sections(all, l10n, activeOnly: true);
    final byShow = <String, List<ChapterDownload>>{};
    for (final chapter in all) {
      if (chapter.mode != widget.mode ||
          chapter.status != ChapterDownloadStatus.done ||
          !_matchesQuery(chapter)) {
        continue;
      }
      (byShow['${chapter.sourceId}|${chapter.showId}'] ??= []).add(chapter);
    }
    final groups = byShow.values.toList();
    if (active.isEmpty && groups.isEmpty) {
      return EmptyState(
        icon: Icons.search_off_rounded,
        message: l10n.noDownloadsMatchYourSearch,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = posterGridColumns(context);
        final cellWidth =
            (constraints.maxWidth - 32 - 12 * (columns - 1)) / columns;
        return CustomScrollView(
          key: PageStorageKey('chapter-downloads-${widget.mode.name}'),
          slivers: [
            SliverList.builder(
              itemCount: active.length,
              itemBuilder: (context, index) => active[index](),
            ),
            if (groups.isNotEmpty) ...[
              SliverToBoxAdapter(child: _sectionHeader(l10n.downloaded)),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 16,
                    mainAxisExtent:
                        cellWidth * 1.5 +
                        MediaQuery.textScalerOf(context).scale(12) * 6.5,
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final chapters = groups[index];
                    final head = chapters.first;
                    final bytes = chapters.fold<int>(
                      0,
                      (sum, chapter) => sum + chapter.bytes,
                    );
                    return DownloadLibraryPoster(
                      title: head.showTitle,
                      heroTag: (
                        'download-chapter',
                        widget.mode,
                        head.sourceId,
                        head.showId,
                      ),
                      cover: head.cover,
                      countLabel: '${chapters.length}',
                      sizeLabel: fmtDownloadSize(bytes),
                      deleteTooltip: l10n.deleteAllChaptersTooltip,
                      onDelete: () => _confirmDeleteChapters(context, chapters),
                      onOpen: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => _DownloadedChaptersScreen(
                            sourceId: head.sourceId,
                            showId: head.showId,
                            mode: widget.mode,
                            query: _effectiveQuery,
                          ),
                        ),
                      ),
                    );
                  }, childCount: groups.length),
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

  Widget _sectionHeader(
    String text, {
    String? action,
    VoidCallback? onAction,
    String? extra,
    VoidCallback? onExtra,
  }) => Padding(
    padding: EdgeInsets.fromLTRB(16, 18, 8, action == null ? 4 : 0),
    child: Row(
      children: [
        Expanded(child: Text(text.toUpperCase(), style: AppText.overline)),
        if (extra != null)
          TextButton(
            onPressed: onExtra,
            child: Text(
              extra,
              style: AppText.caption.copyWith(color: AppColors.textSecondary),
            ),
          ),
        if (action != null)
          TextButton(
            onPressed: onAction,
            child: Text(
              action,
              style: AppText.caption.copyWith(
                color: AppColors.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    ),
  );

  Future<void> _confirmStopAll(int n, AppLocalizations l10n) async {
    final ok = await AppDialog.confirm(
      context,
      title: l10n.stopDownloading,
      message: l10n.stopDownloadingBody(n),
      cancelLabel: l10n.keepGoing,
      confirmLabel: l10n.stopAll,
      destructive: true,
    );
    if (ok != true) return;
    await sl<ChapterDownloader>().cancelAll();
  }

  Future<void> _clearFailed(AppLocalizations l10n) async {
    final n = await sl<ChapterDownloader>().clearFailed();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(l10n.clearedFailedCount(n))));
  }

  Widget _searchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: TextField(
        controller: _searchCtrl,
        onChanged: (v) => setState(() => _query = v),
        style: AppText.body.copyWith(color: AppColors.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          hintText: context.l10n.searchDownloads,
          hintStyle: AppText.body.copyWith(color: AppColors.textTertiary),
          prefixIcon: const Icon(
            Icons.search_rounded,
            color: AppColors.textTertiary,
          ),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(
                    Icons.close_rounded,
                    color: AppColors.textTertiary,
                  ),
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _query = '');
                  },
                ),
          filled: true,
          fillColor: AppColors.surface,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }
}

/// Small glyph that tells a manga chapter from a novel one at a glance.
IconData chapterIcon(ContentMode mode) =>
    mode == ContentMode.novel ? Icons.article_rounded : Icons.menu_book_rounded;

/// One chapter that's running, queued, or dead. The X cancels a live one and
/// clears a failed one — both end up dropping the record and its files.
class _ChapterProgressTile extends StatelessWidget {
  const _ChapterProgressTile({
    required this.id,
    required this.fallback,
    this.compact = false,
  });
  final bool compact;

  final String id;

  /// Shown once the chapter is no longer running — a failed one, which is the
  /// only other thing that can sit in this section.
  final ChapterDownload fallback;

  @override
  Widget build(BuildContext context) {
    // Subscribing here rather than around the whole list: the downloader ticks
    // per page, and only this row cares.
    return ListenableBuilder(
      listenable: sl<ChapterDownloader>(),
      builder: (context, _) {
        final running = sl<ChapterDownloader>().inFlight[id];
        return _tile(context, running ?? fallback, running != null);
      },
    );
  }

  static String _titleOf(AppLocalizations l10n, ChapterDownload chapter) =>
      chapter.chapterTitle.trim().isEmpty ? l10n.chapter : chapter.chapterTitle;

  static String _subtitleOf(
    AppLocalizations l10n,
    ChapterDownload chapter,
    bool live,
  ) {
    if (!live) {
      return l10n.showTitleWithError(
        chapter.showTitle,
        chapter.error ?? l10n.downloadFailedStatus,
      );
    }
    if (chapter.status == ChapterDownloadStatus.queued) {
      return l10n.showTitleQueued(chapter.showTitle);
    }
    if (chapter.pageCount > 0) {
      return '${chapter.showTitle} · '
          '${l10n.chapterPagesProgress(chapter.pagesDone, chapter.pageCount)}';
    }
    return l10n.showTitleDownloading(chapter.showTitle);
  }

  Widget _tile(BuildContext context, ChapterDownload chapter, bool live) {
    final l10n = context.l10n;
    return ListTile(
      dense: compact,
      minLeadingWidth: compact ? 28 : null,
      contentPadding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      leading: Icon(
        live ? chapterIcon(chapter.mode) : Icons.error_outline_rounded,
        color: AppColors.accent,
        size: compact ? 21 : 26,
      ),
      title: Text(
        _titleOf(l10n, chapter),
        style: AppText.body.copyWith(
          color: AppColors.textPrimary,
          fontSize: compact ? 13 : null,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _subtitleOf(l10n, chapter, live),
            style: AppText.caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (live) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: chapter.progress > 0 ? chapter.progress : null,
                minHeight: 3,
                color: AppColors.accent,
                backgroundColor: AppColors.surface2,
              ),
            ),
          ],
        ],
      ),
      trailing: IconButton(
        visualDensity: VisualDensity.compact,
        tooltip: live ? l10n.cancelDownloadTooltip : l10n.removeDownloadTooltip,
        icon: const Icon(Icons.close_rounded, color: AppColors.textSecondary),
        onPressed: () => unawaited(
          live
              ? sl<ChapterDownloader>().cancel(chapter.id)
              : sl<ChapterDownloadStore>().remove(chapter.id),
        ),
      ),
    );
  }
}

/// Saved chapters of one show — "Title · 3 chapters · 142 MB", collapsed by
/// default.
class _ChapterGroup extends StatelessWidget {
  const _ChapterGroup({
    required this.chapters,
    required this.expanded,
    required this.onToggle,
  });

  final List<ChapterDownload> chapters;
  final bool expanded;
  final VoidCallback onToggle;

  /// Reading order, not download order. Sources that give a chapter number get
  /// sorted by it; the rest fall back to the order they were saved in, oldest
  /// first, which is the closest thing to reading order we have.
  List<ChapterDownload> get ordered => _orderedChapters(chapters);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final head = chapters.first;
    final bytes = chapters.fold<int>(0, (s, c) => s + c.bytes);
    final n = chapters.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 44,
                    height: 62,
                    // No cover headers on a chapter record, so a Referer-locked
                    // cover just falls through to the placeholder.
                    child: (head.cover != null && head.cover!.isNotEmpty)
                        ? CachedNetworkImage(
                            imageUrl: head.cover!,
                            fit: BoxFit.cover,
                            // 44x62 thumb: decode small, not full poster.
                            memCacheWidth: 132,
                            errorWidget: (c, u, e) =>
                                ColoredBox(color: AppColors.surface2),
                          )
                        : ColoredBox(color: AppColors.surface2),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        head.showTitle,
                        style: AppText.headline,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        l10n.chaptersWithSize(n, fmtDownloadSize(bytes)),
                        style: AppText.caption,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    color: AppColors.textTertiary,
                    size: 22,
                  ),
                  tooltip: l10n.deleteAllChaptersTooltip,
                  onPressed: () => _confirmDeleteChapters(context, chapters),
                ),
                AnimatedRotation(
                  turns: expanded ? 0.25 : 0.0,
                  duration: const Duration(milliseconds: 180),
                  child: const Icon(
                    Icons.chevron_right_rounded,
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          for (final c in ordered)
            _SavedChapterTile(
              chapter: c,
              onTap: () => _openReader(context, ordered, c),
            ),
        const SizedBox(height: 6),
      ],
    );
  }
}

List<ChapterDownload> _orderedChapters(List<ChapterDownload> chapters) {
  final out = [...chapters];
  final numbered = out.every((c) => c.number != null);
  out.sort(
    numbered
        ? (a, b) => a.number!.compareTo(b.number!)
        : (a, b) => a.createdAt.compareTo(b.createdAt),
  );
  return out;
}

Future<void> _confirmDeleteChapters(
  BuildContext context,
  List<ChapterDownload> chapters,
) async {
  final l10n = context.l10n;
  final ok = await AppDialog.confirm(
    context,
    title: l10n.deleteAllChapters2,
    message: l10n.removeAllChaptersOfShow(
      chapters.length,
      chapters.first.showTitle,
    ),
    confirmLabel: l10n.deleteAll,
    destructive: true,
  );
  if (ok != true) return;
  final store = sl<ChapterDownloadStore>();
  for (final c in chapters) {
    await store.remove(c.id);
  }
}

class _DownloadedChaptersScreen extends StatelessWidget {
  const _DownloadedChaptersScreen({
    required this.sourceId,
    required this.showId,
    required this.mode,
    required this.query,
  });
  final String sourceId;
  final String showId;
  final ContentMode mode;
  final String query;

  @override
  Widget build(BuildContext context) {
    final store = sl<ChapterDownloadStore>();
    final l10n = context.l10n;
    // The box only: a chapter is written to it when it's queued and when it
    // ends, and running rows follow the downloader themselves.
    return ValueListenableBuilder<Box<Map>>(
      valueListenable: store.listenable(),
      builder: (context, _, _) {
        final q = query.trim().toLowerCase();
        final live = sl<ChapterDownloader>().inFlight;
        final saved = <ChapterDownload>[];
        final pending = <ChapterDownload>[];
        for (final c in store.all()) {
          if (c.sourceId != sourceId || c.showId != showId || c.mode != mode) {
            continue;
          }
          if (q.isNotEmpty &&
              !c.showTitle.toLowerCase().contains(q) &&
              !c.chapterTitle.toLowerCase().contains(q)) {
            continue;
          }
          (c.status == ChapterDownloadStatus.done ? saved : pending).add(c);
        }
        if (saved.isEmpty && pending.isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.of(context).pop();
            }
          });
          return const SizedBox.shrink();
        }
        final chapters = _orderedChapters(saved);
        final waiting = _orderedChapters(pending);
        final head = chapters.firstOrNull ?? waiting.first;
        final bytes = chapters.fold<int>(0, (sum, c) => sum + c.bytes);
        return Scaffold(
          backgroundColor: AppColors.bg,
          appBar: floatingGlassPageAppBar(
            AppBar(
              backgroundColor: AppColors.bg,
              surfaceTintColor: Colors.transparent,
              title: Text(
                mode == ContentMode.novel
                    ? l10n.novelDownloads
                    : l10n.mangaDownloads,
                style: AppText.headline,
              ),
              actions: [
                if (chapters.isNotEmpty)
                  IconButton(
                    tooltip: l10n.deleteAllChaptersTooltip,
                    icon: const Icon(Icons.delete_outline_rounded),
                    onPressed: () => _confirmDeleteChapters(context, chapters),
                  ),
              ],
            ),
          ),
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: DownloadTitleSummary(
                  title: head.showTitle,
                  heroTag: ('download-chapter', mode, sourceId, showId),
                  cover: head.cover,
                  subtitle: waiting.isEmpty
                      ? l10n.chaptersWithSize(
                          chapters.length,
                          fmtDownloadSize(bytes),
                        )
                      : l10n.chaptersDownloadedCount(
                          chapters.length,
                          chapters.length + waiting.length,
                        ),
                ),
              ),
              if (waiting.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: DownloadGroupHeading(
                    waiting.any((c) => live.containsKey(c.id))
                        ? l10n.downloadingSection
                        : l10n.downloadFailedStatus,
                  ),
                ),
                SliverList.builder(
                  itemCount: waiting.length,
                  itemBuilder: (context, i) => _PendingChapterRow(
                    key: ValueKey(waiting[i].id),
                    fallback: waiting[i],
                    index: i,
                    count: waiting.length,
                  ),
                ),
              ],
              if (chapters.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: DownloadGroupHeading(l10n.downloaded),
                ),
                SliverList.builder(
                  itemCount: chapters.length,
                  itemBuilder: (context, i) => _SavedChapterRow(
                    key: ValueKey(chapters[i].id),
                    chapter: chapters[i],
                    index: i,
                    count: chapters.length,
                    onTap: () => _openReader(context, chapters, chapters[i]),
                  ),
                ),
              ],
              SliverToBoxAdapter(
                child: SizedBox(
                  height: MediaQuery.paddingOf(context).bottom + 24,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ChapterPicture extends StatelessWidget {
  const _ChapterPicture(this.chapter);
  final ChapterDownload chapter;

  @override
  Widget build(BuildContext context) {
    final own = chapter.thumbnail?.trim() ?? '';
    final url = own.isNotEmpty ? own : chapter.cover ?? '';
    final blank = ColoredBox(
      color: AppColors.surface2,
      child: Icon(chapterIcon(chapter.mode), color: AppColors.textTertiary),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: 52,
        height: 76,
        child: url.isEmpty
            ? blank
            : CachedNetworkImage(
                imageUrl: url,
                fit: BoxFit.cover,
                memCacheWidth: 156,
                placeholder: (_, _) => ColoredBox(color: AppColors.surface2),
                errorWidget: (_, _, _) => blank,
              ),
      ),
    );
  }
}

/// A chapter that's running, waiting or failed.
class _PendingChapterRow extends StatelessWidget {
  const _PendingChapterRow({
    super.key,
    required this.fallback,
    required this.index,
    required this.count,
  });

  /// Shown once the chapter is no longer running.
  final ChapterDownload fallback;
  final int index;
  final int count;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sl<ChapterDownloader>(),
    builder: (context, _) {
      final l10n = context.l10n;
      final running = sl<ChapterDownloader>().inFlight[fallback.id];
      final chapter = running ?? fallback;
      final moving = running?.status == ChapterDownloadStatus.downloading;
      return LocalPiece(
        index: index,
        count: count,
        title: _ChapterProgressTile._titleOf(l10n, chapter),
        subtitle: running == null
            ? chapter.error ?? l10n.downloadFailedStatus
            : !moving
            ? l10n.downloadQueued
            : chapter.pageCount > 0
            ? l10n.chapterPagesProgress(chapter.pagesDone, chapter.pageCount)
            : l10n.downloadingSection,
        subtitleColor: running == null ? Colors.redAccent : null,
        leading: _ChapterPicture(chapter),
        badge: Padding(
          padding: const EdgeInsetsDirectional.only(start: 8, end: 10),
          child: DownloadRowButton(
            icon: Icons.close_rounded,
            tooltip: running != null
                ? l10n.cancelDownloadTooltip
                : l10n.removeDownloadTooltip,
            onPressed: () => unawaited(
              running != null
                  ? sl<ChapterDownloader>().cancel(chapter.id)
                  : sl<ChapterDownloadStore>().remove(chapter.id),
            ),
          ),
        ),
        // Novels are one piece of text, so there's no percent to show.
        bottom: moving
            ? DownloadWave(
                value: chapter.pageCount > 0 ? chapter.progress : null,
                moving: true,
              )
            : null,
        onTap: null,
      );
    },
  );
}

/// One saved chapter. Tapping reads it offline.
class _SavedChapterRow extends StatelessWidget {
  const _SavedChapterRow({
    super.key,
    required this.chapter,
    required this.index,
    required this.count,
    required this.onTap,
  });

  final ChapterDownload chapter;
  final int index;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: _readTick,
    builder: (context, _, _) {
      final l10n = context.l10n;
      final (:read, :mark) = _readState(chapter);
      return LocalPiece(
        index: index,
        count: count,
        title: _ChapterProgressTile._titleOf(l10n, chapter),
        subtitle: [
          if (mark != null)
            l10n.chapterPagesProgress(mark.pos.clamp(0, mark.total), mark.total)
          else if (chapter.pageCount > 0)
            l10n.downloadPageCount(chapter.pageCount),
          chapter.bytes > 0 ? fmtDownloadSize(chapter.bytes) : l10n.downloaded,
        ].join(' · '),
        dimmed: read,
        leading: _ChapterPicture(chapter),
        badge: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (read)
              Icon(
                Icons.check_circle_rounded,
                size: 18,
                color: AppColors.accent,
              ),
            PopupMenuButton<void>(
              icon: const Icon(
                Icons.more_vert_rounded,
                color: AppColors.textSecondary,
              ),
              color: AppColors.surface2,
              itemBuilder: (_) => [
                PopupMenuItem(
                  onTap: () =>
                      unawaited(sl<ChapterDownloadStore>().remove(chapter.id)),
                  child: Row(
                    children: [
                      const Icon(Icons.delete_outline_rounded, size: 20),
                      const SizedBox(width: 12),
                      Text(l10n.delete),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        onTap: onTap,
      );
    },
  );
}

/// Whether [chapter] was read, or how far in it was left (manga only).
({bool read, ({int pos, int total})? mark}) _readState(ChapterDownload chapter) {
  // Marks are keyed by the same source + show the reader is opened with.
  final reads = sl<ReadStore>();
  final read = reads.finished(
    chapter.sourceId,
    chapter.showId,
    chapter.chapterId,
  );
  final mark = read || chapter.mode != ContentMode.manga
      ? null
      : reads.get(chapter.sourceId, chapter.showId, chapter.chapterId);
  return (read: read, mark: mark != null && mark.total > 0 ? mark : null);
}

/// Opens the reader on this show's saved chapters only. Paging past the last
/// downloaded one stops there rather than hitting the network — the point of
/// opening it from here is that it works offline.
void _openReader(
  BuildContext context,
  List<ChapterDownload> ordered,
  ChapterDownload tapped,
) {
  final eps = [
    for (final c in ordered)
      Episode(
        id: c.chapterId,
        title: c.chapterTitle,
        url: c.chapterUrl,
        number: c.number,
      ),
  ];
  final index = ordered.indexWhere((c) => c.id == tapped.id);
  final head = ordered.first;
  Navigator.of(context)
      .push(
    MaterialPageRoute<void>(
      builder: (_) => tapped.mode == ContentMode.novel
          ? NovelReaderScreen(
              sourceId: head.sourceId,
              showId: head.showId,
              showTitle: head.showTitle,
              cover: head.cover,
              chapters: eps,
              startIndex: index < 0 ? 0 : index,
            )
          : MangaReaderScreen(
              sourceId: head.sourceId,
              showId: head.showId,
              showTitle: head.showTitle,
              cover: head.cover,
              chapters: eps,
              startIndex: index < 0 ? 0 : index,
            ),
    ),
      )
      // ReadStore has no change signal, so tell the rows to look again.
      .then((_) => _readTick.value++);
}

/// Bumped when a reader closes, so the downloaded rows re-read their marks.
final _readTick = ValueNotifier<int>(0);

/// One saved chapter — tapping reads it offline.
class _SavedChapterTile extends StatelessWidget {
  const _SavedChapterTile({
    required this.chapter,
    required this.onTap,
  });

  final ChapterDownload chapter;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: _readTick,
    builder: (context, _, _) => _tile(context),
  );

  Widget _tile(BuildContext context) {
    final l10n = context.l10n;
    final (:read, :mark) = _readState(chapter);
    return ListTile(
      onTap: onTap,
      contentPadding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      leading: (chapter.thumbnail?.trim().isNotEmpty ?? false)
          ? ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: SizedBox(
                width: 36,
                height: 48,
                child: CachedNetworkImage(
                  imageUrl: chapter.thumbnail!,
                  fit: BoxFit.cover,
                  memCacheWidth: 110,
                  placeholder: (c, u) => ColoredBox(color: AppColors.surface2),
                  errorWidget: (c, u, e) =>
                      ColoredBox(color: AppColors.surface2),
                ),
              ),
            )
          : Icon(
              chapterIcon(chapter.mode),
              color: AppColors.accent,
              size: 26,
            ),
      title: Text(
        chapter.chapterTitle.trim().isEmpty
            ? l10n.chapter
            : chapter.chapterTitle,
        style: AppText.body.copyWith(
          color: read ? AppColors.textTertiary : AppColors.textPrimary,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        [
          chapter.bytes > 0 ? fmtDownloadSize(chapter.bytes) : l10n.downloaded,
          if (mark != null)
            l10n.chapterPagesProgress(
              mark.pos.clamp(0, mark.total),
              mark.total,
            ),
        ].join(' · '),
        style: AppText.caption,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (read)
            Icon(
              Icons.check_circle_rounded,
              size: 18,
              color: AppColors.accent,
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: l10n.delete,
            icon: const Icon(
              Icons.delete_outline_rounded,
              color: AppColors.textTertiary,
            ),
            onPressed: () =>
                unawaited(sl<ChapterDownloadStore>().remove(chapter.id)),
          ),
        ],
      ),
    );
  }
}

String fmtDownloadSize(int bytes) {
  if (bytes >= 1 << 30) return '${(bytes / (1 << 30)).toStringAsFixed(1)} GB';
  if (bytes >= 1 << 20) return '${(bytes / (1 << 20)).toStringAsFixed(0)} MB';
  if (bytes >= 1 << 10) return '${(bytes / (1 << 10)).toStringAsFixed(0)} KB';
  return '$bytes B';
}
