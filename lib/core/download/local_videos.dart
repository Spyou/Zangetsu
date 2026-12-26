import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'download_prefs.dart';

/// A video already on the phone, not one downloaded here.
class LocalVideo {
  const LocalVideo({
    required this.uri,
    required this.path,
    this.size = 0,
    this.duration = Duration.zero,
    this.modified = 0,
  });

  static LocalVideo? fromMap(Map<Object?, Object?> m) {
    final uri = m['uri'], path = m['path'];
    if (uri is! String || path is! String || !path.contains('/')) return null;
    return LocalVideo(
      uri: uri,
      path: path,
      size: (m['size'] as num?)?.toInt() ?? 0,
      duration: Duration(milliseconds: (m['durationMs'] as num?)?.toInt() ?? 0),
      modified: (m['modified'] as num?)?.toInt() ?? 0,
    );
  }

  final String uri;
  final String path;
  final int size;
  final Duration duration;
  final int modified;

  String get name => path.substring(path.lastIndexOf('/') + 1);
  String get folder => path.substring(0, path.lastIndexOf('/'));
}

/// The videos sharing one folder.
class LocalVideoFolder {
  const LocalVideoFolder(this.path, this.videos);

  final String path;
  final List<LocalVideo> videos;

  /// Loose files at the top of a drive would otherwise be in "0" or "1A2B-3C4D".
  String get name {
    if (RegExp(r'^/storage/emulated/\d+$').hasMatch(path)) {
      return 'Internal storage';
    }
    if (RegExp(r'^/storage/[^/]+$').hasMatch(path)) return 'SD card';
    return path.substring(path.lastIndexOf('/') + 1);
  }

  int get size => videos.fold(0, (sum, v) => sum + v.size);
  int get modified =>
      videos.fold(0, (last, v) => v.modified > last ? v.modified : last);
}

enum LocalVideoAccess { none, some, all }

/// Every video the phone knows about, as any video player lists them.
class LocalVideoLibrary {
  LocalVideoLibrary({
    required Iterable<String> Function() downloaded,
    Future<List<Object?>?> Function()? query,
    Future<LocalVideoAccess> Function({required bool ask})? access,
  }) : _downloaded = downloaded,
       _query = query ?? (() => _device.invokeMethod('localVideos')),
       access = access ?? _deviceAccess;

  static const _device = MethodChannel('com.spyou.watch_app/device');

  /// Paths of the videos in Episodes, which aren't listed twice.
  final Iterable<String> Function() _downloaded;
  final Future<List<Object?>?> Function() _query;

  /// What the user allows, asking them first if `ask` is set.
  final Future<LocalVideoAccess> Function({required bool ask}) access;

  /// Whether videos also come from a folder the user picks, and which one.
  bool get picksFolder => false;
  String? get folder => null;

  /// Asks for that folder. False when the user backed out.
  Future<bool> chooseFolder() async => false;

  Future<List<LocalVideoFolder>> folders() async {
    final own = {for (final p in _downloaded()) diskPathOf(p)};
    final groups = <String, List<LocalVideo>>{};
    for (final raw in await _query() ?? const []) {
      final video = raw is Map ? LocalVideo.fromMap(raw) : null;
      if (video == null || own.contains(video.path)) continue;
      (groups[video.folder] ??= []).add(video);
    }
    return [for (final e in groups.entries) LocalVideoFolder(e.key, e.value)];
  }

  /// Deletes [videos] from the phone and says whether they went. Null means
  /// this phone won't ask the user itself: ask, then call with [confirmed].
  Future<bool?> delete(List<LocalVideo> videos, {required bool confirmed}) =>
      _device.invokeMethod<bool>('deleteVideos', {
        'uris': [for (final v in videos) v.uri],
        'confirmed': confirmed,
      });

  /// Path of a small picture for [video], or null when there isn't one.
  Future<String?> thumbnail(LocalVideo video) async {
    try {
      return await _device.invokeMethod<String>('localVideoThumbnail', {
        'uri': video.uri,
        'modified': video.modified,
      });
    } catch (_) {
      return null;
    }
  }

  /// The plain path behind a download's saved path. A chosen folder gives
  /// `content://…/document/primary%3AMovies%2Fa.mp4` for the same file the
  /// phone lists as `/storage/emulated/0/Movies/a.mp4`.
  static String diskPathOf(String path) {
    if (!isUriPath(path)) return path;
    final segments = Uri.parse(path).pathSegments;
    final doc = segments.isEmpty ? '' : segments.last;
    final colon = doc.indexOf(':');
    if (colon < 0) return path;
    final volume = doc.substring(0, colon);
    final rest = doc.substring(colon + 1);
    return switch (volume) {
      'raw' => rest,
      'primary' => '/storage/emulated/0/$rest',
      _ => '/storage/$volume/$rest',
    };
  }

  static Future<LocalVideoAccess> _deviceAccess({required bool ask}) async {
    // Android 13 split videos out of storage; whichever one this phone doesn't
    // have just comes back denied, without a second question.
    const wanted = [Permission.videos, Permission.storage];
    final status = ask
        ? await wanted.request()
        : {for (final p in wanted) p: await p.status};
    if (status.values.any((s) => s.isGranted)) return LocalVideoAccess.all;
    if (status[Permission.videos]!.isLimited) return LocalVideoAccess.some;
    // Refused for good: Android won't show its question again.
    if (ask && status.values.any((s) => s.isPermanentlyDenied)) {
      await openAppSettings();
    }
    return LocalVideoAccess.none;
  }
}
