import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../platform/app_paths.dart';

/// Persists downloaded Nuvio plugin `.js` files on disk separately from
/// lightweight Hive metadata.
class NuvioScriptStore {
  NuvioScriptStore({Future<Directory> Function()? directoryProvider})
    : _dirProvider = directoryProvider ?? (() => writableAppSubdir('nuvio'));

  final Future<Directory> Function() _dirProvider;

  Future<File> _fileFor(String uid) async {
    final dir = await _dirProvider();
    final safePrefix = uid
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final shortHash = sha256
        .convert(utf8.encode(uid))
        .toString()
        .substring(0, 12);
    final truncated = safePrefix.length > 48
        ? safePrefix.substring(0, 48)
        : safePrefix;
    final name = truncated.isEmpty ? shortHash : '${truncated}_$shortHash';
    return File('${dir.path}${Platform.pathSeparator}$name.js');
  }

  Future<void> writeScript(String uid, String code) async {
    final file = await _fileFor(uid);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    final staging = await file.parent.createTemp('.nuvio-');
    try {
      final stagedFile = File('${staging.path}${Platform.pathSeparator}script.js');
      await stagedFile.writeAsString(code);
      await stagedFile.rename(file.path);
    } finally {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // A cleanup failure must not turn a successful install into a failure.
      }
    }
  }

  Future<String?> readScript(String uid) async {
    final file = await _fileFor(uid);
    if (!await file.exists()) return null;
    try {
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  Future<bool> hasScript(String uid) async {
    final file = await _fileFor(uid);
    return file.exists();
  }

  Future<void> deleteScript(String uid) async {
    try {
      final file = await _fileFor(uid);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<void> deleteScripts(Iterable<String> uids) async {
    for (final uid in uids) {
      await deleteScript(uid);
    }
  }
}
