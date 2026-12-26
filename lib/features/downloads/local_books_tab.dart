import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../core/di/injector.dart';
import '../../core/download/download_prefs.dart';
import '../../core/download/local_books.dart';
import '../../core/logging/app_logger.dart';
import '../../core/mode/content_mode.dart';
import '../../core/models/episode.dart';
import '../../core/reading/read_store.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/states.dart';
import '../../l10n/l10n.dart';
import '../reader/manga_reader_screen.dart';
import '../reader/novel_reader_screen.dart';
import '../settings/download_location_screen.dart' show folderLabelFromUri;
import '../sources/sources_ui.dart';
import 'chapter_downloads_screen.dart' show fmtDownloadSize;
import 'local_list_ui.dart';

IconData _iconOf(ContentMode mode) => mode == ContentMode.novel
    ? Icons.menu_book_outlined
    : Icons.auto_stories_outlined;

/// The user's own manga or novels, from the folder they picked.
class LocalBooksTab extends StatefulWidget {
  const LocalBooksTab({super.key, required this.mode, this.query = ''});

  final ContentMode mode;
  final String query;

  @override
  State<LocalBooksTab> createState() => _LocalBooksTabState();
}

class _LocalBooksTabState extends State<LocalBooksTab> {
  List<LocalBook>? _books;
  bool _loading = true;
  bool _failed = false;

  LocalBookLibrary get _library => sl<LocalBookLibrary>();
  bool get _novels => widget.mode == ContentMode.novel;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    List<LocalBook>? books;
    var failed = false;
    try {
      books = await _library.books(widget.mode);
    } catch (e) {
      // The folder is gone, or the phone took the access back.
      AppLogger.instance.log('[local.books] ${e.runtimeType}', level: 'W');
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _books = books;
      _failed = failed;
      _loading = false;
    });
  }

  Future<void> _choose() async {
    if (!await _library.chooseFolder(widget.mode) || !mounted) return;
    setState(() => _loading = true);
    await _load();
  }

  Future<void> _open(LocalBook book) async {
    if (_novels || book.parts.length > 1) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => LocalBookScreen(book: book)),
      );
      await _load();
    } else {
      final chapters = await _library.chapters(book);
      if (mounted) await openLocalBook(context, book, chapters, 0);
    }
  }

  Future<void> _menu(LocalBook book) => showSourceMenu(
    context,
    name: book.name,
    detail: _detail(book),
    about: MaterialLocalizations.of(
      context,
    ).formatShortDate(DateTime.fromMillisecondsSinceEpoch(book.modified)),
    items: [
      SourceMenuItem(
        icon: Icons.delete_outline_rounded,
        label: context.l10n.delete,
        destructive: true,
        onTap: () async {
          if (await deleteLocalBook(context, book, book.parts)) {
            await _load();
          }
        },
      ),
    ],
  );

  String _detail(LocalBook book) => [
    _novels ? 'EPUB' : context.l10n.chapterCount(book.parts.length),
    fmtDownloadSize(book.size),
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_loading) return const Center(child: CircularProgressIndicator());
    final folder = sl<DownloadPrefs>().bookFolder(widget.mode.name);
    if (folder == null || _failed) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: EmptyState(
          icon: _iconOf(widget.mode),
          message: _failed
              ? l10n.couldNotReadFolder
              : _novels
              ? l10n.localNovelsBody
              : l10n.localMangaBody,
          actionLabel: l10n.chooseFolder,
          onAction: _choose,
        ),
      );
    }

    final all = _books ?? const <LocalBook>[];
    final q = widget.query.trim().toLowerCase();
    final books = sortLocal(
      all.where((b) => b.name.toLowerCase().contains(q)),
      name: (b) => b.name,
      modified: (b) => b.modified,
      size: (b) => b.size,
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 12, 4),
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
                  folderLabelFromUri(Uri.parse(folder)).split(' › ').last,
                  style: AppText.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: _choose,
                child: Text(
                  l10n.changeFolder,
                  style: AppText.body.copyWith(color: AppColors.accent),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: books.isEmpty
              ? EmptyState(
                  icon: all.isEmpty
                      ? _iconOf(widget.mode)
                      : Icons.search_off_rounded,
                  message: all.isNotEmpty
                      ? l10n.noDownloadsMatchYourSearch
                      : _novels
                      ? l10n.noNovelsInFolder
                      : l10n.noMangaInFolder,
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.only(
                      bottom: MediaQuery.paddingOf(context).bottom + 16,
                    ),
                    itemCount: books.length,
                    itemBuilder: (context, i) => _tile(books, i),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _tile(List<LocalBook> books, int i) {
    final book = books[i];
    return LocalPiece(
      key: ValueKey(book.id),
      index: i,
      count: books.length,
      onTap: () => _open(book),
      onMenu: () => _menu(book),
      title: book.name,
      subtitle: _detail(book),
      leading: _Cover(book: book, width: 48),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.book, required this.width});

  final LocalBook book;
  final double width;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(10),
    child: SizedBox(
      width: width,
      height: width * 1.45,
      child: LocalPicture(
        load: () => sl<LocalBookLibrary>().cover(book),
        icon: _iconOf(book.mode),
      ),
    ),
  );
}

/// Opens the reader on chapter [index] of [book].
Future<void> openLocalBook(
  BuildContext context,
  LocalBook book,
  List<Episode> chapters,
  int index,
) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => book.mode == ContentMode.novel
        ? NovelReaderScreen(
            sourceId: book.sourceId,
            showId: book.id,
            showTitle: book.name,
            cover: null,
            chapters: chapters,
            startIndex: index,
          )
        : MangaReaderScreen(
            sourceId: book.sourceId,
            showId: book.id,
            showTitle: book.name,
            cover: null,
            chapters: chapters,
            startIndex: index,
          ),
  ),
);

/// Asks, then deletes [parts] from the phone. True when files were removed.
Future<bool> deleteLocalBook(
  BuildContext context,
  LocalBook book,
  List<LocalBookFile> parts,
) async {
  final whole = parts.length == book.parts.length;
  final name = whole ? book.name : parts.map((p) => p.name).join(', ');
  final files = LocalBookLibrary.filesOf(book, parts);
  if (!await confirmLocalDelete(context, name, files.length)) return false;
  final done = await sl<LocalBookLibrary>().delete(files);
  if (!done && context.mounted) {
    showAppToast(context, context.l10n.couldNotDelete);
  }
  return true;
}

/// The chapters of one local manga or novel.
class LocalBookScreen extends StatefulWidget {
  const LocalBookScreen({super.key, required this.book});

  final LocalBook book;

  @override
  State<LocalBookScreen> createState() => _LocalBookScreenState();
}

class _LocalBookScreenState extends State<LocalBookScreen> {
  late LocalBook _book = widget.book;
  late Future<List<Episode>> _chapters = _load();

  Future<List<Episode>> _load() => sl<LocalBookLibrary>().chapters(_book);

  ReadStore get _marks => sl<ReadStore>();

  bool _isRead(Episode c) => _marks.finished(_book.sourceId, _book.id, c.id);

  /// Where to go on: after the last chapter that was opened, or in it.
  int? _next(List<Episode> chapters) {
    for (var i = chapters.length - 1; i >= 0; i--) {
      if (_isRead(chapters[i])) {
        return i + 1 < chapters.length ? i + 1 : i;
      }
      final mark = _marks.get(_book.sourceId, _book.id, chapters[i].id);
      if (mark != null && mark.pos > 0) return i;
    }
    return null;
  }

  Future<void> _delete(List<LocalBookFile> parts) async {
    if (!await deleteLocalBook(context, _book, parts) || !mounted) return;
    // Looked up again rather than assumed: a file may have refused to go.
    List<LocalBook> books;
    try {
      books = await sl<LocalBookLibrary>().books(_book.mode) ?? const [];
    } catch (_) {
      books = const [];
    }
    if (!mounted) return;
    final left = books.where((b) => b.id == _book.id).firstOrNull;
    if (left == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _book = left;
      _chapters = _load();
    });
  }

  Future<void> _menu(Episode chapter) {
    final l10n = context.l10n;
    final read = _isRead(chapter);
    final part = _book.parts.where((p) => p.id == chapter.id).firstOrNull;
    return showSourceMenu(
      context,
      name: chapter.title,
      detail: part == null ? _book.name : fmtDownloadSize(part.size),
      items: [
        SourceMenuItem(
          icon: read
              ? Icons.remove_done_rounded
              : Icons.check_circle_outline_rounded,
          label: read ? l10n.markedUnread : l10n.markAsRead,
          onTap: () =>
              _marks.setRead(_book.sourceId, _book.id, chapter.id, read: !read),
        ),
        if (part != null)
          SourceMenuItem(
            icon: Icons.delete_outline_rounded,
            label: l10n.delete,
            destructive: true,
            onTap: () => _delete([part]),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.bg,
    appBar: settingsAppBar(
      _book.name,
      actions: [
        IconButton(
          tooltip: context.l10n.delete,
          icon: const Icon(Icons.delete_outline_rounded),
          onPressed: () => _delete(_book.parts),
        ),
      ],
    ),
    body: FutureBuilder<List<Episode>>(
      future: _chapters,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return EmptyState(
            icon: Icons.error_outline_rounded,
            message: context.l10n.couldntOpenTitle(_book.name),
          );
        }
        final chapters = snapshot.data;
        if (chapters == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return ValueListenableBuilder(
          valueListenable: Hive.box<Map>(ReadStore.boxName).listenable(),
          builder: (context, _, _) => ListView.builder(
            padding: EdgeInsets.only(
              bottom: MediaQuery.paddingOf(context).bottom + 16,
            ),
            itemCount: chapters.length + 1,
            itemBuilder: (context, i) =>
                i == 0 ? _header(chapters) : _tile(chapters, i - 1),
          ),
        );
      },
    ),
  );

  Widget _header(List<Episode> chapters) {
    final l10n = context.l10n;
    final next = _next(chapters);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Row(
        children: [
          _Cover(book: _book, width: 92),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${l10n.chapterCount(chapters.length)} · '
                  '${fmtDownloadSize(_book.size)}',
                  style: AppText.caption,
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: onAccent,
                  ),
                  onPressed: () =>
                      openLocalBook(context, _book, chapters, next ?? 0),
                  icon: const Icon(Icons.menu_book_rounded, size: 18),
                  label: Text(next == null ? l10n.read : l10n.continueLabel),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(List<Episode> chapters, int i) {
    final chapter = chapters[i];
    final read = _isRead(chapter);
    final mark = _marks.get(_book.sourceId, _book.id, chapter.id);
    final started = !read && mark != null && mark.pos > 0 && mark.total > 0;
    return LocalPiece(
      index: i,
      count: chapters.length,
      onTap: () => openLocalBook(context, _book, chapters, i),
      onMenu: () => _menu(chapter),
      title: chapter.title,
      dimmed: read,
      badge: read
          ? Icon(
              Icons.check_rounded,
              size: 18,
              color: SettingsPresentation.subtitleColor(context),
            )
          : null,
      below: started
          ? Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(
                value: (mark.pos / mark.total).clamp(0.0, 1.0),
                minHeight: 3,
                borderRadius: BorderRadius.circular(2),
                color: AppColors.accent,
                backgroundColor: AppColors.surface2,
              ),
            )
          : null,
    );
  }
}
