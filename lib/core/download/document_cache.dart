import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';

import 'download_info.dart';

/// Copies a `content://` document to a plain file.
Future<bool> copyDocument(String uri, String destPath) async {
  try {
    return await const MethodChannel(
          'com.spyou.watch_app/device',
        ).invokeMethod<bool>('copyDocument', {
          'uri': uri,
          'destPath': destPath,
        }) ??
        false;
  } catch (_) {
    return false;
  }
}

/// Plain-file copies of restored chapters, which live behind `content://` and
/// so can't be opened as a zip or listed as a folder.
// ponytail: copies the whole chapter, read through a file descriptor if big
// archives open slowly.
class DocumentCache {
  DocumentCache({
    required Future<Directory> Function() root,
    required Future<bool> Function(String uri, String destPath) copy,
    this.keep = 10,
  }) : _root = root,
       _copy = copy;

  final Future<Directory> Function() _root;
  final Future<bool> Function(String uri, String destPath) _copy;

  /// Chapters held at once. The webtoon reader keeps earlier chapters on
  /// screen, so this has to comfortably cover scrolling back.
  final int keep;

  final Map<String, Future<File?>> _running = {};

  Future<Directory> folder(String group) async => Directory(
    '${(await _root()).path}/${crypto.sha1.convert(utf8.encode(group))}',
  );

  /// [uri] as a file, or null when it can't be read. Files of one [group]
  /// (a chapter) share a folder and are dropped together.
  Future<File?> file(String uri, {required String group}) =>
      _running[uri] ??= _file(uri, group).whenComplete(() {
        // A block, not an arrow: returning the removed future would make it
        // wait for itself.
        _running.remove(uri);
      });

  Future<File?> _file(String uri, String group) async {
    final dir = await (await folder(group)).create(recursive: true);
    await File('${dir.path}/.used').writeAsString('');
    final out = File('${dir.path}/${DownloadInfo.nameOf(uri)}');
    if (await out.exists()) return out;
    final part = File('${out.path}.part');
    if (!await _copy(uri, part.path)) {
      if (await part.exists()) await part.delete();
      return null;
    }
    await part.rename(out.path);
    await _trim(dir.path);
    return out;
  }

  Future<void> remove(String group) async {
    final dir = await folder(group);
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Future<void> _trim(String current) async {
    final used = <(Directory, DateTime)>[];
    await for (final d in (await _root()).list()) {
      if (d is! Directory || d.path == current) continue;
      final stat = await File('${d.path}/.used').stat();
      used.add((d, stat.modified));
    }
    if (used.length < keep) return;
    used.sort((a, b) => b.$2.compareTo(a.$2));
    for (final (dir, _) in used.skip(keep - 1)) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }
}
