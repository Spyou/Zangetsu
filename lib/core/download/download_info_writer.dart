import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../cache/app_image_cache.dart';
import '../logging/app_logger.dart';
import '../mode/content_mode.dart';
import 'chapter_download.dart';
import 'download_info.dart';
import 'download_prefs.dart';
import 'download_record.dart';

typedef PutInfoFile =
    Future<bool> Function(
      File staged,
      String target, {
      required String mediaPath,
      required bool nested,
      required String mime,
    });

/// Saves a [DownloadInfo] and its artwork next to each finished download.
///
/// Best-effort throughout: the download is already safe on disk, so nothing
/// here may fail it.
class DownloadInfoWriter {
  DownloadInfoWriter({
    required bool Function(String id) isWritten,
    required Future<void> Function(String id, bool value) setWritten,
    required Future<Directory> Function() staging,
    required Future<bool> Function(String path) exists,
    required Future<void> Function(String path) delete,
    required PutInfoFile put,
    required Future<File?> Function(String url, Map<String, String>? headers)
    fetchArt,
  }) : _isWritten = isWritten,
       _setWritten = setWritten,
       _staging = staging,
       _exists = exists,
       _delete = delete,
       _put = put,
       _fetchArt = fetchArt;

  /// The real thing, for phones.
  factory DownloadInfoWriter.device(DownloadPrefs prefs) => DownloadInfoWriter(
    isWritten: prefs.isInfoWritten,
    setWritten: prefs.setInfoWritten,
    staging: getTemporaryDirectory,
    exists: _deviceExists,
    delete: _deviceDelete,
    put: _devicePut,
    fetchArt: (url, headers) =>
        AppImageCache.manager.getSingleFile(url, headers: headers ?? const {}),
  );

  final bool Function(String id) _isWritten;
  final Future<void> Function(String id, bool value) _setWritten;
  final Future<Directory> Function() _staging;
  final Future<bool> Function(String path) _exists;
  final Future<void> Function(String path) _delete;
  final PutInfoFile _put;
  final Future<File?> Function(String url, Map<String, String>? headers)
  _fetchArt;

  /// One write at a time, so two episodes finishing together can't both add
  /// the same poster, or stage over each other.
  Future<void> _queue = Future.value();

  Future<void> _serial(Future<void> Function() job) =>
      _queue = _queue.then((_) => job()).catchError((Object e) {
        AppLogger.instance.log('[download.info] $e', level: 'W');
      });

  static bool _survivesUninstall(String path) =>
      path.startsWith('content://') ||
      (path.contains('/Zangetsu/') &&
          !path.startsWith('/data/') &&
          !path.contains('/Containers/Data/') && // the app's own, on iPhone
          !path.contains('/Android/data/'));

  Future<void> writeVideo(DownloadRecord r) {
    final path = r.filePath;
    if (path == null || r.status != DownloadStatus.done) return Future.value();
    return _write(
      r.id,
      path,
      nested: false,
      headers: r.coverHeaders,
      art: [r.cover, r.episodeThumbnail],
      build: (media, now) =>
          DownloadInfo.video(r, mediaPath: media, savedAt: now),
    );
  }

  Future<void> writeChapter(ChapterDownload c) {
    final path = c.archivePath ?? c.textPath;
    if (path == null || c.status != ChapterDownloadStatus.done) {
      return Future.value();
    }
    return _write(
      c.id,
      path,
      nested: c.mode == ContentMode.novel,
      art: [c.cover, c.thumbnail],
      build: (media, now) =>
          DownloadInfo.chapter(c, mediaPath: media, savedAt: now),
    );
  }

  Future<void> _write(
    String id,
    String path, {
    required bool nested,
    required List<String?> art,
    required DownloadInfo Function(String media, int now) build,
    Map<String, String>? headers,
  }) {
    if (!_survivesUninstall(path)) return Future.value();
    final at = DownloadInfo.locate(path, nested: nested);
    if (at == null) return Future.value();
    return _serial(() async {
      final dir = await Directory(
        '${(await _staging()).path}/download_info',
      ).create(recursive: true);

      Future<bool> save(String name, String mime, List<int> bytes) async {
        final target = DownloadInfo.infoPath(path, name, nested: nested);
        if (target == null) return false;
        final staged = File('${dir.path}/$name');
        await staged.writeAsBytes(bytes, flush: true);
        try {
          return await _put(
            staged,
            target,
            mediaPath: path,
            nested: nested,
            mime: mime,
          );
        } finally {
          if (await staged.exists()) await staged.delete();
        }
      }

      final json = DownloadInfo.fileNameFor(id);
      final old = DownloadInfo.infoPath(path, json, nested: nested);
      if (old != null && await _exists(old)) await _delete(old);
      final info = build(at.media, DateTime.now().millisecondsSinceEpoch);
      final ok = await save(
        json,
        'application/json',
        utf8.encode(info.encode()),
      );

      for (final url in {...art.whereType<String>()}) {
        if (!url.startsWith('http')) continue;
        try {
          final name = DownloadInfo.artNameFor(url);
          final target = DownloadInfo.infoPath(path, name, nested: nested);
          if (target == null || await _exists(target)) continue;
          final file = await _fetchArt(url, headers);
          if (file == null) continue;
          await save(
            name,
            'application/octet-stream',
            await file.readAsBytes(),
          );
        } catch (e) {
          AppLogger.instance.log('[download.info] artwork: $e', level: 'W');
        }
      }
      await _setWritten(id, ok);
    });
  }

  /// Forget a deleted download. [unusedArt] is the artwork no other download
  /// of the show still needs.
  Future<void> remove(
    String id,
    String? path, {
    bool nested = false,
    Iterable<String> unusedArt = const [],
  }) => _serial(() async {
    await _setWritten(id, false);
    if (path == null || !_survivesUninstall(path)) return;
    for (final name in [
      DownloadInfo.fileNameFor(id),
      ...unusedArt.map(DownloadInfo.artNameFor),
    ]) {
      final target = DownloadInfo.infoPath(path, name, nested: nested);
      if (target != null && await _exists(target)) await _delete(target);
    }
  });

  /// Covers downloads that finished before info files existed.
  Future<void> backfill(
    Iterable<DownloadRecord> videos,
    Iterable<ChapterDownload> chapters,
  ) async {
    for (final r in videos.toList()) {
      if (!_isWritten(r.id)) await writeVideo(r);
    }
    for (final c in chapters.toList()) {
      if (!_isWritten(c.id)) await writeChapter(c);
    }
  }

  // ── Device ────────────────────────────────────────────────────────────────

  static const _device = MethodChannel('com.spyou.watch_app/device');

  static Future<bool> _deviceExists(String path) async {
    if (!isUriPath(path)) return File(path).exists();
    return await _device.invokeMethod<bool>('documentExists', {'uri': path}) ??
        false;
  }

  static Future<void> _deviceDelete(String path) async {
    final uris = FileDownloader().uri;
    if (isUriPath(path)) {
      await uris.deleteFile(Uri.parse(path));
      return;
    }
    final file = File(path);
    try {
      await file.delete();
    } catch (_) {
      await uris.deleteFile(file.uri);
    }
    // The info folder, then the show folder, once nothing is left in them.
    try {
      for (final dir in [file.parent, file.parent.parent]) {
        if (!await dir.list().isEmpty) break;
        await dir.delete();
      }
    } catch (_) {}
  }

  static Future<bool> _devicePut(
    File staged,
    String target, {
    required String mediaPath,
    required bool nested,
    required String mime,
  }) async {
    final show = DownloadInfo.locate(mediaPath, nested: nested)!.show;
    if (Platform.isIOS) {
      await File(target).parent.create(recursive: true);
      await staged.copy(target);
      return true;
    }
    if (!isUriPath(mediaPath)) {
      // The media itself can be anywhere on old Android, but only the shared
      // Downloads folder is writable for us now.
      if (!mediaPath.contains('/Zangetsu/$show/')) return false;
      final saved = await FileDownloader().moveFileToSharedStorage(
        staged.path,
        SharedStorage.downloads,
        directory: 'Zangetsu/$show/${DownloadInfo.folder}',
        mimeType: mime,
      );
      return saved != null;
    }
    // Relative to the media rather than the picked folder, which may be the
    // show folder itself.
    final slash = target.lastIndexOf('/');
    final doc = Uri.decodeComponent(target.substring(slash + 1)).split('/');
    final showDir =
        '${target.substring(0, slash + 1)}'
        '${Uri.encodeComponent(doc.take(doc.length - 2).join('/'))}';
    final saved = await _device.invokeMethod<String>('moveIntoTree', {
      'localPath': staged.path,
      'treeUri': showDir,
      'folders': [DownloadInfo.folder],
      'filename': staged.uri.pathSegments.last,
      'mimeType': mime,
    });
    return saved != null;
  }
}
