import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../cache/app_image_cache.dart';
import '../logging/app_logger.dart';
import '../mode/content_mode.dart';
import 'chapter_download.dart';
import 'chapter_download_store.dart';
import 'document_cache.dart';
import 'download_info.dart';
import 'download_manager.dart';
import 'download_record.dart';

typedef ScannedFile = ({String uri, String path, int size, int modified});

/// What a chosen folder held. [other] is media this app has no info for.
typedef ImportResult = ({int episodes, int chapters, int other});

const _device = MethodChannel('com.spyou.watch_app/device');

/// Every file under a picked folder, with paths relative to it.
Future<List<ScannedFile>> scanDocumentTree(String treeUri) async {
  final raw = await _device.invokeListMethod<Map>('scanTree', {
    'treeUri': treeUri,
  });
  return [
    for (final m in raw ?? const <Map>[])
      (
        uri: m['uri'] as String,
        path: m['path'] as String,
        size: (m['size'] as num?)?.toInt() ?? 0,
        modified: (m['modified'] as num?)?.toInt() ?? 0,
      ),
  ];
}

/// Finds downloads from an earlier install in a folder and puts them back in
/// the library, using the info files saved beside them.
class DownloadFolderImporter {
  DownloadFolderImporter({
    required this.videos,
    required this.chapters,
    required this.markWritten,
    this.scan = scanDocumentTree,
    this.copy = copyDocument,
    this.cacheArt = _cacheArt,
    this.documents = getApplicationDocumentsDirectory,
    this.staging = getTemporaryDirectory,
  });

  final DownloadManager videos;
  final ChapterDownloadStore chapters;
  final Future<void> Function(String id) markWritten;
  final Future<List<ScannedFile>> Function(String treeUri) scan;
  final Future<bool> Function(String uri, String destPath) copy;
  final Future<void> Function(String url, Uint8List bytes) cacheArt;
  final Future<Directory> Function() documents;
  final Future<Directory> Function() staging;

  static final _media = RegExp(
    r'\.(mp4|mkv|webm|mov|m4v|ts|avi|cbz|epub)$',
    caseSensitive: false,
  );

  static Future<void> _cacheArt(String url, Uint8List bytes) =>
      AppImageCache.manager.putFile(url, bytes, fileExtension: 'jpg');

  Future<ImportResult> importFrom(String treeUri) async {
    final files = {for (final f in await scan(treeUri)) f.path: f};
    final work = await (await staging()).createTemp('import_');
    try {
      return await _import(files, work);
    } finally {
      try {
        await work.delete(recursive: true);
      } catch (_) {}
    }
  }

  Future<ImportResult> _import(
    Map<String, ScannedFile> files,
    Directory work,
  ) async {
    // Newest info per download, with the show folder it was found in.
    final found = <String, ({DownloadInfo info, String show})>{};
    final owned = <String>{};
    for (final f in files.values) {
      final show = _showOf(f.path);
      if (show == null || !f.path.endsWith('.json')) continue;
      final local = File('${work.path}/info.json');
      if (!await copy(f.uri, local.path)) continue;
      DownloadInfo? info;
      try {
        info = DownloadInfo.tryParse(await local.readAsString());
      } catch (_) {
        // Not text. Treated like any other broken info file.
      }
      if (info == null) {
        AppLogger.instance.log('[download.import] unreadable info', level: 'W');
        continue;
      }
      if (!files.containsKey('$show${info.mediaPath}')) continue;
      owned.add('$show${info.mediaPath}');
      final key = '${info.kind.name}|${info.id}';
      final before = found[key];
      if (before == null || info.savedAt > before.info.savedAt) {
        found[key] = (info: info, show: show);
      }
    }

    final restoredVideos = <DownloadRecord>[];
    final restoredChapters = <ChapterDownload>[];
    final cached = <String>{};
    for (final (:info, :show) in found.values) {
      try {
        final media = files['$show${info.mediaPath}']!;
        final isVideo = info.kind == DownloadInfoKind.video;
        if (!await (isVideo
            ? videos.wantsRestored(info.id)
            : chapters.wantsRestored(info.id))) {
          continue;
        }
        if (isVideo) {
          restoredVideos.add(await _video(info, show, media, files));
        } else {
          restoredChapters.add(_chapter(info, show, media, files));
        }
        for (final key in const ['cover', 'episodeThumbnail', 'thumbnail']) {
          final url = info.record[key];
          if (url is! String || !cached.add(url)) continue;
          await _restoreArt(url, show, files, work);
        }
      } catch (e) {
        AppLogger.instance.log('[download.import] $e', level: 'W');
      }
    }

    // Added together, after the artwork, so the library appears complete.
    videos.addRestored(restoredVideos);
    if (restoredChapters.isNotEmpty) await chapters.putAll(restoredChapters);
    for (final r in restoredVideos) {
      await markWritten(r.id);
    }
    for (final c in restoredChapters) {
      await markWritten(c.id);
    }

    final episodes = found.values
        .where((f) => f.info.kind == DownloadInfoKind.video)
        .length;
    return (
      episodes: episodes,
      chapters: found.length - episodes,
      other: files.keys
          .where((p) => _media.hasMatch(p) && !owned.contains(p))
          .length,
    );
  }

  /// The show folder (with its slash) an info file belongs to, or null when
  /// [path] isn't inside an info folder. Empty when the show folder itself was
  /// picked.
  static String? _showOf(String path) {
    final parts = path.split('/');
    if (parts.length < 2 || parts[parts.length - 2] != DownloadInfo.folder) {
      return null;
    }
    return parts.take(parts.length - 2).map((p) => '$p/').join();
  }

  Future<DownloadRecord> _video(
    DownloadInfo info,
    String show,
    ScannedFile media,
    Map<String, ScannedFile> files,
  ) async {
    final subtitles = <OfflineSubtitle>[];
    for (final s in info.subtitles) {
      // Older downloads could leave the video one folder above its subtitles.
      final file =
          files['$show${s.file}'] ??
          files.values.where((f) => f.path.endsWith('/${s.file}')).firstOrNull;
      if (file == null) continue;
      final record = DownloadRecord.fromMap(info.record);
      final dir = await Directory(
        '${(await documents()).path}/Zangetsu/'
        '${ChapterDownloadStore.safeName(record.showTitle)}/subs',
      ).create(recursive: true);
      final to = '${dir.path}/${s.file.split('/').last}';
      if (!await copy(file.uri, to)) continue;
      subtitles.add(
        OfflineSubtitle(
          lang: s.lang,
          label: s.label,
          path: to,
          publicPath: file.uri,
          isDefault: s.isDefault,
        ),
      );
    }
    return DownloadRecord.fromMap(info.record).copyWith(
      status: DownloadStatus.done,
      progress: 1,
      bytesTotal: media.size,
      filePath: () => media.uri,
      subtitles: subtitles,
    );
  }

  ChapterDownload _chapter(
    DownloadInfo info,
    String show,
    ScannedFile media,
    Map<String, ScannedFile> files,
  ) {
    final chapter = ChapterDownload.fromJson(info.record)!;
    final done = chapter.copyWith(
      status: ChapterDownloadStatus.done,
      bytes: media.size,
    );
    if (chapter.mode != ContentMode.novel) {
      return done.copyWith(archivePath: media.uri);
    }
    final folder = media.path.substring(0, media.path.lastIndexOf('/') + 1);
    return done.copyWith(
      textPath: media.uri,
      // A novel has no pages, so this carries the pictures beside its text.
      pagePaths: [
        for (final f in files.values)
          if (f.path.startsWith(folder) && f.path != media.path) f.uri,
      ],
    );
  }

  Future<void> _restoreArt(
    String url,
    String show,
    Map<String, ScannedFile> files,
    Directory work,
  ) async {
    final art =
        files['$show${DownloadInfo.folder}/${DownloadInfo.artNameFor(url)}'];
    if (art == null) return;
    try {
      final local = File('${work.path}/art');
      if (!await copy(art.uri, local.path)) return;
      await cacheArt(url, await local.readAsBytes());
    } catch (e) {
      AppLogger.instance.log('[download.import] artwork: $e', level: 'W');
    }
  }
}
