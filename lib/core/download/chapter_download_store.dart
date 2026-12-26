import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:watch_app/core/hive/safe_box.dart';

import '../di/injector.dart';
import '../logging/app_logger.dart';
import '../mode/content_mode.dart';
import 'cbz_image.dart';
import 'chapter_download.dart';
import 'document_cache.dart';
import 'download_info_writer.dart';
import 'download_prefs.dart';
import 'local_files_ios.dart';

/// Hive-backed index of saved manga/novel chapters, plus the on-disk layout
/// they live in.
///
/// Deliberately separate from the `downloads` box: video records carry
/// quality/sub/dub/torrent fields, and nothing about a chapter fits them.
///
/// A chapter is fetched into an app-private staging folder and only published
/// once every page is on disk, so a run that dies can't leave a half chapter
/// reading as complete. Publishing puts it where the "Saving to" line on the
/// Downloads screen says it goes:
///   `Zangetsu/<Show>/<Chapter>.cbz` (manga — a zip of the pages)
///   `Zangetsu/<Show>/<Chapter>/text.html` (novel)
///
/// Manga is packed into a `.cbz` rather than left as loose images for two
/// reasons: the gallery scanner picks up loose pages and floods the user's
/// photos with them, and any comic reader can open a cbz.
/// under the shared Downloads folder, or without the `Zangetsu/` part under the
/// folder or drive the user chose. From Android 10 the app can't write to
/// shared storage directly, so files go in through the system and the resulting
/// paths (or `content://` documents) are recorded on the chapter.
class ChapterDownloadStore {
  ChapterDownloadStore({
    DocumentCache? documents,
    Future<void> Function(String uri)? deleteDocument,
    Future<Directory> Function()? appStorage,
    Future<bool> Function(String path)? isGone,
    Future<String?> Function(File file, String tree, List<String> folders)?
    putInTree,
  }) : _documents =
           documents ??
           DocumentCache(
             root: () async => Directory(
               '${(await getTemporaryDirectory()).path}/restored_chapters',
             ),
             copy: copyDocument,
           ),
       _deleteDocument =
           deleteDocument ??
           ((uri) => FileDownloader().uri.deleteFile(Uri.parse(uri))),
       _appStorage = appStorage ?? getApplicationSupportDirectory,
       _isGone = isGone ?? _deletedOutside,
       _putInTree = putInTree ?? _moveIntoTree;

  /// Chapters restored from an earlier install are `content://` documents.
  final DocumentCache _documents;
  final Future<void> Function(String uri) _deleteDocument;
  final Future<Directory> Function() _appStorage;
  final Future<bool> Function(String path) _isGone;
  final Future<String?> Function(File file, String tree, List<String> folders)
  _putInTree;

  static const String boxName = 'chapter_downloads';

  /// Sibling of the real chapter folder that a download writes into. It's
  /// renamed into place once the whole chapter is on disk, so an app killed
  /// mid-run can never leave a half chapter that reads as complete.
  static const String partSuffix = '.part';

  static const String textFile = 'text.html';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await openBoxSafely<Map>(boxName);
    }
  }

  Box<Map> get _box => Hive.box<Map>(boxName);

  /// Notifies the downloads screen on any add/update/delete.
  ValueListenable<Box<Map>> listenable() => _box.listenable();

  /// Parsed records, newest first.
  ///
  /// Cached, because this deserialises and sorts the whole box and the
  /// downloads screen asks for it on every rebuild — with a few thousand saved
  /// chapters that was the screen's entire frame budget. Every write below
  /// drops the cache, and writes are the only way the box changes.
  List<ChapterDownload> all() {
    final cached = _cache;
    if (cached != null) return cached;
    final out = _box.values
        .map(ChapterDownload.fromJson)
        .whereType<ChapterDownload>()
        .toList();
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return _cache = List.unmodifiable(out);
  }

  List<ChapterDownload>? _cache;

  /// Counts without building the parsed list — the Downloads screen only wants
  /// two numbers, and reading the raw maps skips a few thousand `fromJson`.
  int countDone(ContentMode mode) {
    final name = mode.name;
    var n = 0;
    for (final raw in _box.values) {
      if (raw['status'] == 'done' && raw['mode'] == name) n++;
    }
    return n;
  }

  @visibleForTesting
  void invalidateCache() => _cache = null;

  ChapterDownload? get(String id) => ChapterDownload.fromJson(_box.get(id));

  /// True only for a chapter that finished — a queued or failed one still has
  /// a record, but nothing readable behind it.
  bool isDownloaded(String sourceId, String chapterUrl) =>
      get(ChapterDownload.idFor(sourceId, chapterUrl))?.status ==
      ChapterDownloadStatus.done;

  Future<void> put(ChapterDownload d) {
    _cache = null;
    return _box.put(d.id, d.toJson());
  }

  /// One write for a whole batch. Queueing a long series chapter-by-chapter
  /// meant a box write and a listener notify each, which is what made a big
  /// "download all" lock the UI up.
  Future<void> putAll(List<ChapterDownload> ds) {
    _cache = null;
    return _box.putAll({for (final d in ds) d.id: d.toJson()});
  }

  /// Drops the record and the files. Both halves are best-effort: a record
  /// with no folder (or the reverse) is still worth clearing.
  Future<void> remove(String id) async {
    _cache = null;
    final d = get(id);
    if (d != null) {
      // The reader may still hold the archive open.
      if (d.archivePath != null) releaseCbz();
      for (final p in [...d.pagePaths, ?d.textPath, ?d.archivePath]) {
        try {
          await (isUriPath(p) ? _deleteDocument(p) : File(p).delete());
        } catch (_) {
          // Already gone, or the user deleted it themselves. Either way the
          // record still goes.
        }
      }
      if (isUriPath(d.archivePath ?? d.textPath ?? '')) {
        await _documents.remove(id);
      }
      final ownedDoc = ownedDocument(d);
      if (ownedDoc != null) {
        try {
          await _deleteDocument(ownedDoc);
        } catch (_) {
          // Best-effort: an empty folder is all that's left.
        }
      }
      if (sl.isRegistered<DownloadInfoWriter>()) {
        final siblings = all().where(
          (c) => c.id != id && c.showTitle == d.showTitle,
        );
        unawaited(
          sl<DownloadInfoWriter>().remove(
            id,
            d.archivePath ?? d.textPath,
            nested: d.mode == ContentMode.novel,
            unusedArt: {?d.cover, ?d.thumbnail}.difference({
              for (final c in siblings) ...{?c.cover, ?c.thumbnail},
            }),
          ),
        );
      }
      final owned = ownedFolder(d);
      if (owned != null) {
        try {
          await deleteDir(owned);
        } catch (_) {
          // Best-effort, like the file deletes above.
        }
      }

      final dir = await dirFor(d);
      await deleteDir(dir);
      await deleteDir(Directory('${dir.path}$partSuffix'));
    }
    // Again: anything reading the list while the files were being deleted
    // cached it with this chapter still in it.
    _cache = null;
    await _box.delete(id);
  }

  /// Drop chapters whose file was deleted outside the app, such as in a file
  /// manager. Only the record goes: nothing on disk is touched.
  Future<void> pruneMissing() async {
    final gone = <ChapterDownload>[];
    for (final d in all()) {
      final path = d.archivePath ?? d.textPath;
      if (path == null || d.status != ChapterDownloadStatus.done) continue;
      if (await _isGone(path)) gone.add(d);
    }
    // It may have been downloaded again while the files were being checked.
    final ids = [
      for (final d in gone)
        if (get(d.id) case final now?
            when now.status == ChapterDownloadStatus.done &&
                (now.archivePath ?? now.textPath) ==
                    (d.archivePath ?? d.textPath))
          d.id,
    ];
    if (ids.isEmpty) return;
    _cache = null;
    await _box.deleteAll(ids);
  }

  static Future<bool> _deletedOutside(String path) async {
    try {
      if (isUriPath(path)) {
        return await const MethodChannel(
              'com.spyou.watch_app/device',
            ).invokeMethod<bool>('documentExists', {'uri': path}) ==
            false;
      }
      if (Platform.isIOS) {
        return inPickedFolderIos(path) && await deletedFromPickedFolder(path);
      }
      // An unplugged drive isn't a deleted file.
      final volume = volumeOf(path);
      return volume != null &&
          await Directory(volume).exists() &&
          !await File(path).exists();
    } catch (_) {
      return false;
    }
  }

  /// The Android storage volume holding [path], or null anywhere else.
  @visibleForTesting
  static String? volumeOf(String path) =>
      RegExp(r'^/storage/(emulated/\d+|[^/]+)(?=/)').stringMatch(path);

  /// The published folder that belongs to this chapter ALONE, or null when it
  /// shares one with other chapters.
  ///
  /// A novel is published to `<Show>/<Chapter>/` and owns it — the html plus
  /// any images saved beside it — so deleting the chapter has to take the
  /// folder, or the pictures are orphaned in the user's Downloads with nothing
  /// left pointing at them. A manga is published as `<Show>/Chapter N.cbz`,
  /// whose parent is the SHOW folder shared with every other chapter; deleting
  /// that would take the whole series with it.
  @visibleForTesting
  static Directory? ownedFolder(ChapterDownload d) =>
      d.mode == ContentMode.novel &&
          d.textPath != null &&
          !isUriPath(d.textPath!)
      ? File(d.textPath!).parent
      : null;

  /// [ownedFolder] for a novel in a chosen folder. Null when that folder is
  /// itself the one the user chose.
  @visibleForTesting
  static String? ownedDocument(ChapterDownload d) {
    final text = d.textPath;
    if (d.mode != ContentMode.novel || text == null || !isUriPath(text)) {
      return null;
    }
    final slash = text.lastIndexOf('/');
    final doc = Uri.decodeComponent(text.substring(slash + 1));
    final end = doc.lastIndexOf('/');
    if (end < 0) return null;
    final segments = Uri.parse(text).pathSegments;
    final parent = doc.substring(0, end);
    if (segments.first == 'tree' && parent.length <= segments[1].length) {
      return null;
    }
    return '${text.substring(0, slash + 1)}${Uri.encodeComponent(parent)}';
  }

  Future<Directory> dirFor(ChapterDownload d) async {
    final root = await _root();
    return Directory(
      '${root.path}/${safeName(d.sourceId)}/${_hash(d.chapterUrl)}',
    );
  }

  /// Absolute page paths in reading order. Empty when the chapter isn't
  /// downloaded (or is a novel).
  Future<List<String>> localPages(ChapterDownload d) async {
    if (d.mode == ContentMode.novel) return const [];
    final saved = d.archivePath;
    if (saved != null) {
      final archive = isUriPath(saved)
          ? (await _documents.file(saved, group: d.id))?.path
          : saved;
      if (archive == null) return const [];
      // Trust the recorded count, but check the archive still holds that many
      // — a half-copied file would otherwise read as a chapter with holes.
      final n = await cbzPageCount(archive);
      if (n == 0) return const [];
      return [for (var i = 0; i < n; i++) cbzUrl(archive, i)];
    }
    if (d.pagePaths.isNotEmpty) {
      // Published chapter. Every page has to still be there — a user who
      // deleted a few from a file manager should get the source's pages, not a
      // chapter with holes in it.
      for (final p in d.pagePaths) {
        if (!await File(p).exists()) return const [];
      }
      return d.pagePaths;
    }
    final dir = await dirFor(d);
    if (!await dir.exists()) return const [];
    final files = (await dir.list().toList())
        .whereType<File>()
        .where((f) => !f.path.endsWith(partSuffix))
        .toList();
    // Names are zero-padded (001, 002 …) so plain string order is page order.
    files.sort((a, b) => a.path.compareTo(b.path));
    return files.map((f) => f.path).toList();
  }

  /// Saved chapter HTML, or null when it isn't downloaded.
  Future<String?> localText(ChapterDownload d) async {
    if (d.textPath != null) {
      if (isUriPath(d.textPath!)) {
        for (final image in d.pagePaths) {
          await _documents.file(image, group: d.id);
        }
        final text = await _documents.file(d.textPath!, group: d.id);
        return text?.readAsString();
      }
      final saved = File(d.textPath!);
      return await saved.exists() ? saved.readAsString() : null;
    }
    final f = File('${(await dirFor(d)).path}/$textFile');
    return await f.exists() ? f.readAsString() : null;
  }

  /// The folder a novel chapter's pictures sit in. For a restored chapter it
  /// is only filled once [localText] has run.
  Future<String> localFolder(ChapterDownload d) async {
    final text = d.textPath;
    if (text == null) return (await dirFor(d)).path;
    return isUriPath(text)
        ? (await _documents.folder(d.id)).path
        : File(text).parent.path;
  }

  /// Whether a chapter found on disk is missing here. A restored chapter is
  /// always worth taking again: its link stops working if access to the folder
  /// was lost.
  Future<bool> wantsRestored(String id) async {
    final d = get(id);
    if (d == null || d.status != ChapterDownloadStatus.done) return true;
    final path = d.archivePath ?? d.textPath;
    if (path != null) return isUriPath(path) || !await File(path).exists();
    if (d.mode == ContentMode.novel) return await localText(d) == null;
    return (await localPages(d)).isEmpty;
  }

  /// Move a finished chapter out of staging and into the user's download
  /// folder. Returns the record with the published paths recorded on it, or
  /// unchanged if publishing failed — a chapter that's readable where it
  /// already sits beats one lost to a failed move.
  Future<ChapterDownload> publish(ChapterDownload d, Directory staged) async {
    final files = (await staged.list().toList()).whereType<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    if (files.isEmpty) return d;

    final show = 'Zangetsu/${safeName(d.showTitle)}';
    final chapter = safeName(d.chapterTitle);
    // Manga leaves as one archive; a novel is a single html file already.
    final packed = d.mode == ContentMode.novel
        ? files
        : [await zipPages(files, staged, chapter)];
    final sub = d.mode == ContentMode.novel ? '$show/$chapter' : show;

    final drive = _drivePath();
    final tree = _treeUri();
    final moved = <String>[];

    Future<String?> place(File f) async {
      if (drive != null) return _moveToDrive(f, pathInFolder(drive, sub));
      if (tree != null && (moved.isEmpty || isUriPath(moved.first))) {
        final to = await _putInTree(f, tree, sub.split('/').skip(1).toList());
        if (to != null || moved.isNotEmpty) return to;
        // The chosen folder is gone or no longer ours: use the usual one.
      }
      return FileDownloader().moveFileToSharedStorage(
        f.path,
        SharedStorage.downloads,
        directory: sub,
      );
    }

    try {
      for (final f in packed) {
        final to = await place(f);
        if (to == null) throw const FileSystemException('move returned null');
        moved.add(to);
      }
    } catch (e) {
      AppLogger.instance.log(
        '[chapters] keeping ${d.chapterTitle} in app storage — $e',
        level: 'W',
      );
      // Roll back the half-move so the chapter isn't split across two places.
      for (final m in moved) {
        try {
          await (isUriPath(m) ? _deleteDocument(m) : File(m).delete());
        } catch (_) {}
      }
      return d;
    }

    await deleteDir(staged);
    if (d.mode != ContentMode.novel) {
      return d.copyWith(archivePath: moved.first, pageCount: files.length);
    }
    // A novel's chapter images (img_0.jpg, ...) sort before text.html
    // alphabetically, so `moved.first` is no longer safe once a chapter has
    // pictures — pick the actual HTML file by name instead.
    final text = moved.firstWhere(
      (p) => (isUriPath(p) ? Uri.decodeComponent(p) : p).endsWith('/$textFile'),
      orElse: () => moved.first,
    );
    return d.copyWith(
      textPath: text,
      // A document's folder can't be listed later, so its pictures are kept.
      pagePaths: isUriPath(text)
          ? [
              for (final p in moved)
                if (p != text) p,
            ]
          : null,
    );
  }

  /// Pack a chapter's pages into a `.cbz` beside the staging folder.
  ///
  /// Stored, not deflated — JPEG and WebP are already compressed, so deflating
  /// them burns CPU to save nothing, and stored entries read back as a plain
  /// seek and copy.
  @visibleForTesting
  static Future<File> zipPages(
    List<File> pages,
    Directory staged,
    String chapterName,
  ) async {
    final out = '${staged.parent.path}/$chapterName.cbz';
    final encoder = ZipFileEncoder()..create(out);
    final streams = <InputFileStream>[];
    try {
      for (final p in pages) {
        // `level` doesn't decide this — the encoder reads `compression` off
        // the entry and defaults it to deflate, so it has to be set here.
        final stream = InputFileStream(p.path);
        streams.add(stream);
        encoder.addArchiveFile(
          ArchiveFile.stream(p.uri.pathSegments.last, stream)
            ..compression = CompressionType.none,
        );
      }
    } finally {
      await encoder.close();
      for (final st in streams) {
        await st.close();
      }
    }
    return File(out);
  }

  static String? _location() {
    if (!sl.isRegistered<DownloadPrefs>()) return null;
    final loc = sl<DownloadPrefs>().locationUri;
    return loc == null || loc.isEmpty ? null : loc;
  }

  /// A picked drive (USB/SD) is a plain path we can write to directly.
  static String? _drivePath() {
    final loc = _location();
    return loc == null || isUriPath(loc) ? null : loc;
  }

  /// A folder chosen with the system picker.
  static String? _treeUri() {
    final loc = _location();
    return loc != null && isUriPath(loc) ? loc : null;
  }

  static Future<String?> _moveIntoTree(
    File file,
    String tree,
    List<String> folders,
  ) => const MethodChannel('com.spyou.watch_app/device').invokeMethod<String>(
    'moveIntoTree',
    {
      'localPath': file.path,
      'treeUri': tree,
      'folders': folders,
      'filename': file.uri.pathSegments.last,
      // Anything more exact makes Android add its own extension to a .cbz.
      'mimeType': 'application/octet-stream',
    },
  );

  static Future<String> _moveToDrive(File f, String dirPath) async {
    await Directory(dirPath).create(recursive: true);
    final to = '$dirPath/${f.uri.pathSegments.last}';
    await f.copy(to);
    await f.delete();
    return to;
  }

  static Future<void> deleteDir(Directory d) async {
    try {
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {
      // A locked or already-vanished folder isn't worth failing a delete over.
    }
  }

  Directory? _cachedRoot;

  /// Staging root, and where chapters from older builds still live.
  Future<Directory> _root() async =>
      _cachedRoot ??= Directory('${(await _appStorage()).path}/chapters');

  static String _hash(String url) =>
      crypto.sha1.convert(utf8.encode(url)).toString();

  /// Trim a title down to something a filesystem accepts, keeping it readable.
  ///
  /// Only the characters that are actually illegal go — spaces are fine, and
  /// replacing them turned `Chapter 1: Outer Court Disciple` into
  /// `Chapter_1___Outer_Court_Disciple`. Trailing dots and spaces go too
  /// (FAT/exFAT on an SD card rejects them), and the length is capped well
  /// under the 255-byte limit most filesystems have.
  static String safeName(String s) {
    final cleaned = s
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final capped = cleaned.length > 120 ? cleaned.substring(0, 120) : cleaned;
    final trimmed = capped.replaceAll(RegExp(r'[. ]+$'), '');
    return trimmed.isEmpty ? 'source' : trimmed;
  }
}
