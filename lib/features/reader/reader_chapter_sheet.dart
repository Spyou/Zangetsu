import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/models/episode.dart';
import '../../core/reading/chapter_nav.dart';
import '../../core/reading/read_store.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import 'reader_chrome.dart';

/// The chapter list and this title's bookmarks, opened from the title pill.
/// Opens scrolled to the current chapter: these lists run to hundreds.
Future<void> showReaderChapterSheet(
  BuildContext context, {
  required String title,
  required String sourceId,
  required String showId,
  required List<Episode> chapters,
  required int index,
  required ValueChanged<int> onChapter,
  required void Function(int chapter, PageMark mark) onMark,
  required VoidCallback onMarksChanged,
}) => showModalBottomSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  isScrollControlled: true,
  builder: (_) => _ChapterSheet(
    title: title,
    sourceId: sourceId,
    showId: showId,
    chapters: chapters,
    index: index,
    onChapter: onChapter,
    onMark: onMark,
    onMarksChanged: onMarksChanged,
  ),
);

class _ChapterSheet extends StatefulWidget {
  const _ChapterSheet({
    required this.title,
    required this.sourceId,
    required this.showId,
    required this.chapters,
    required this.index,
    required this.onChapter,
    required this.onMark,
    required this.onMarksChanged,
  });

  final String title;
  final String sourceId;
  final String showId;
  final List<Episode> chapters;
  final int index;
  final ValueChanged<int> onChapter;
  final void Function(int chapter, PageMark mark) onMark;
  final VoidCallback onMarksChanged;

  @override
  State<_ChapterSheet> createState() => _ChapterSheetState();
}

class _ChapterSheetState extends State<_ChapterSheet> {
  static const _rowHeight = 52.0;

  bool _bookmarks = false;
  late List<({int chapter, PageMark mark})> _marks = _load();
  ScrollController? _scroll;

  /// In reading order. A mark whose chapter the source no longer lists has
  /// nowhere to go, so it is left out (but kept, in case it comes back).
  List<({int chapter, PageMark mark})> _load() {
    final at = {for (final (i, c) in widget.chapters.indexed) c.id: i};
    return [
      for (final m in sl<ReadStore>().pageMarks(widget.sourceId, widget.showId))
        if (at[m.chapterId] case final i?) (chapter: i, mark: m),
    ]..sort((a, b) {
      final byChapter = a.chapter.compareTo(b.chapter);
      return byChapter != 0 ? byChapter : a.mark.at.compareTo(b.mark.at);
    });
  }

  void _remove(PageMark mark) {
    // The store has it in memory at once; no need to wait for the disk.
    unawaited(sl<ReadStore>().removePageMark(mark));
    widget.onMarksChanged();
    setState(() => _marks = _load());
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final height = MediaQuery.sizeOf(context).height * 0.5;
    return ReaderSheetShell(
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            readerSheetHandle(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.headline.copyWith(fontSize: 18),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: ReaderSegmentedControl(
                options: [
                  (value: 'chapters', label: l.chapters),
                  (
                    value: 'bookmarks',
                    label: _marks.isEmpty
                        ? l.readerBookmarks
                        : '${l.readerBookmarks} · ${_marks.length}',
                  ),
                ],
                selected: _bookmarks ? 'bookmarks' : 'chapters',
                onSelect: (v) => setState(() => _bookmarks = v == 'bookmarks'),
              ),
            ),
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height),
                child: _bookmarks ? _markList(context) : _chapterList(height),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _chapterList(double height) {
    final content = widget.chapters.length * _rowHeight;
    _scroll ??= ScrollController(
      // Centre-ish, so the chapters either side are visible too.
      initialScrollOffset: ((widget.index - 2) * _rowHeight).clamp(
        0.0,
        (content - height).clamp(0.0, double.infinity),
      ),
    );
    return SizedBox(
      height: content.clamp(0.0, height),
      child: ListView.builder(
        key: const PageStorageKey('reader-chapters'),
        controller: _scroll,
        padding: EdgeInsets.zero,
        itemCount: widget.chapters.length,
        itemExtent: _rowHeight,
        itemBuilder: (context, i) {
          final current = i == widget.index;
          final number = chapterNumberLabel(widget.chapters, i);
          final title = widget.chapters[i].title.trim();
          return InkWell(
            onTap: () {
              Navigator.of(context).pop();
              if (!current) widget.onChapter(i);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  SizedBox(
                    width: 46,
                    child: Text(
                      number,
                      style: AppText.caption.copyWith(
                        color: current
                            ? AppColors.accent
                            : AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      title.isNotEmpty ? title : 'Chapter $number',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.body.copyWith(
                        color: current
                            ? AppColors.accent
                            : AppColors.textPrimary,
                        fontWeight: current ? FontWeight.w700 : FontWeight.w400,
                      ),
                    ),
                  ),
                  if (current)
                    Icon(
                      Icons.play_arrow_rounded,
                      size: 18,
                      color: AppColors.accent,
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _markList(BuildContext context) {
    final l = context.l10n;
    if (_marks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 28, 20, 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.readerNoBookmarks, style: AppText.body),
            const SizedBox(height: 4),
            Text(
              l.readerNoBookmarksHint,
              textAlign: TextAlign.center,
              style: AppText.caption.copyWith(color: AppColors.textSecondary),
            ),
          ],
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      itemCount: _marks.length,
      itemBuilder: (context, i) {
        final (:chapter, :mark) = _marks[i];
        final number = chapterNumberLabel(widget.chapters, chapter);
        final spot = mark.of == 1000
            ? '${(mark.at / 10).round()}%'
            : 'pg ${mark.at + 1}/${mark.of}';
        final line = mark.text.isNotEmpty
            ? mark.text
            : chapterNameOnly(widget.chapters, chapter);
        return ListTile(
          key: ValueKey(mark.key),
          contentPadding: const EdgeInsetsDirectional.only(start: 20, end: 8),
          title: Text(
            'Chapter $number · $spot',
            style: AppText.body.copyWith(color: AppColors.textPrimary),
          ),
          subtitle: line == null
              ? null
              : Text(
                  line,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
          trailing: IconButton(
            tooltip: l.readerRemoveBookmark,
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: () => _remove(mark),
          ),
          onTap: () {
            Navigator.of(context).pop();
            widget.onMark(chapter, mark);
          },
        );
      },
    );
  }
}
