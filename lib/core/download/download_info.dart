import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

import 'chapter_download.dart';
import 'download_record.dart';

enum DownloadInfoKind { video, chapter }

typedef InfoSubtitle = ({
  String lang,
  String? label,
  bool isDefault,
  String file,
});

/// The small file saved beside a public download so it can be recognised
/// again after a reinstall, when the app's own database is gone.
///
/// It sits in a folder anyone can read, so request headers and device paths
/// are left out.
class DownloadInfo {
  const DownloadInfo({
    required this.kind,
    required this.mediaPath,
    required this.savedAt,
    required this.record,
    this.subtitles = const [],
  });

  factory DownloadInfo.video(
    DownloadRecord r, {
    required String mediaPath,
    required int savedAt,
  }) => DownloadInfo(
    kind: DownloadInfoKind.video,
    mediaPath: mediaPath,
    savedAt: savedAt,
    record: _clean(r.toMap()),
    subtitles: [
      for (final s in r.subtitles)
        if (s.publicPath != null)
          (
            lang: s.lang,
            label: s.label,
            isDefault: s.isDefault,
            file: _segments(s.publicPath!).last,
          ),
    ],
  );

  factory DownloadInfo.chapter(
    ChapterDownload c, {
    required String mediaPath,
    required int savedAt,
  }) => DownloadInfo(
    kind: DownloadInfoKind.chapter,
    mediaPath: mediaPath,
    savedAt: savedAt,
    record: _clean(c.toJson()),
  );

  static const int version = 1;

  /// Folder inside the show folder that holds info files and artwork.
  static const String folder = 'info';
  static const String artExtension = '.zart';

  static const _private = {
    'coverHeaders',
    'error',
    'filePath',
    'supersededPath',
    'subtitles',
    'archivePath',
    'textPath',
    'pagePaths',
  };

  final DownloadInfoKind kind;

  /// Relative to the show folder.
  final String mediaPath;

  /// Milliseconds. The newest wins when the same id was written twice.
  final int savedAt;
  final Map<String, dynamic> record;
  final List<InfoSubtitle> subtitles;

  String get id => record['id'] as String;

  static Map<String, dynamic> _clean(Map<String, dynamic> m) => {
    for (final e in m.entries)
      if (!_private.contains(e.key) && e.value != null) e.key: e.value,
  };

  String encode() => jsonEncode({
    'version': version,
    'kind': kind.name,
    'mediaPath': mediaPath,
    'savedAt': savedAt,
    'record': record,
    'subtitles': [
      for (final s in subtitles)
        {
          'lang': s.lang,
          'label': s.label,
          'default': s.isDefault,
          'file': s.file,
        },
    ],
  });

  /// Null for anything that isn't a complete info file this build understands.
  static DownloadInfo? tryParse(String raw) {
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      if (m['version'] != version) return null;
      final kind = DownloadInfoKind.values.byName(m['kind'] as String);
      final record = _clean(m['record'] as Map<String, dynamic>);
      if ((record['id'] as String).isEmpty) return null;
      // Builds the real thing once, so a wrong field type fails here.
      switch (kind) {
        case DownloadInfoKind.video:
          DownloadRecord.fromMap(record);
        case DownloadInfoKind.chapter:
          if (ChapterDownload.fromJson(record) == null) return null;
      }
      return DownloadInfo(
        kind: kind,
        mediaPath: _relative(m['mediaPath'] as String),
        savedAt: (m['savedAt'] as num).toInt(),
        record: record,
        subtitles: [
          for (final s in (m['subtitles'] as List? ?? const []))
            (
              lang: s['lang'] as String,
              label: s['label'] as String?,
              isDefault: s['default'] == true,
              file: _relative(s['file'] as String),
            ),
        ],
      );
    } catch (_) {
      return null;
    }
  }

  static String _relative(String path) {
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.contains(r'\') ||
        path.split('/').contains('..')) {
      throw const FormatException('not a relative path');
    }
    return path;
  }

  static String _sha(String s) =>
      crypto.sha1.convert(utf8.encode(s)).toString();

  static String fileNameFor(String id) => '${_sha(id)}.json';

  static String artNameFor(String url) => '${_sha(url)}$artExtension';

  /// Path parts of a file path or a `content://` document.
  static List<String> _segments(String path) {
    var p = path;
    if (p.startsWith('content://')) {
      p = Uri.decodeComponent(p.substring(p.lastIndexOf('/') + 1));
      p = p.substring(p.indexOf(':') + 1);
    }
    return p.split('/').where((s) => s.isNotEmpty).toList();
  }

  /// Just the file name of a path or document.
  static String nameOf(String path) => _segments(path).last;

  /// Splits a saved file into its show folder and its path inside it. A novel
  /// chapter has a folder of its own, so its media is [nested] one deeper.
  static ({String show, String media})? locate(
    String path, {
    bool nested = false,
  }) {
    final s = _segments(path);
    final depth = nested ? 2 : 1;
    if (s.length <= depth) return null;
    final at = s.length - depth;
    return (show: s[at - 1], media: s.sublist(at).join('/'));
  }

  /// Where [name] sits in the info folder belonging to the media at [path].
  static String? infoPath(String path, String name, {bool nested = false}) {
    final up = nested ? 2 : 1;
    if (path.startsWith('content://')) {
      final slash = path.lastIndexOf('/');
      final doc = Uri.decodeComponent(path.substring(slash + 1)).split('/');
      if (doc.length <= up) return null;
      final to = [...doc.take(doc.length - up), folder, name].join('/');
      return '${path.substring(0, slash + 1)}${Uri.encodeComponent(to)}';
    }
    final parts = path.split('/');
    if (parts.length <= up) return null;
    return [...parts.take(parts.length - up), folder, name].join('/');
  }
}
