import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Puts a freshly downloaded extension APK at [apkPath] and loads it. When any
/// step fails the version that was there keeps working, and the error is
/// rethrown. Shared by the Aniyomi and Mihon installers.
///
/// [keepOld] false means the file at [apkPath], if any, is a leftover of an
/// uninstall and not something to go back to.
Future<List<T>> replaceApk<T>(
  String apkPath, {
  required bool keepOld,
  required Future<void> Function(String savePath) download,
  required Future<void> Function(String apkPath) load,
  required Future<List<T>> Function() sources,
}) async {
  // Beside the installed one: loading marked that read-only, and a download
  // that breaks off must not cost it.
  final part = File('$apkPath.part');
  File? old;
  try {
    await download(part.path);
    final installed = File(apkPath);
    if (await installed.exists()) {
      if (keepOld) {
        old = await installed.rename('$apkPath.old');
      } else {
        await installed.delete();
      }
    }
    await part.rename(apkPath);
    await load(apkPath);
    final found = await sources();
    if (found.isEmpty && old != null) {
      throw StateError('the new version has no sources');
    }
    try {
      await old?.delete();
    } catch (_) {}
    return found;
  } catch (_) {
    if (old != null) {
      try {
        final broken = File(apkPath);
        if (await broken.exists()) await broken.delete();
        await old.rename(apkPath);
        await load(apkPath);
      } catch (e) {
        debugPrint('[extensions] restoring $apkPath failed: $e');
      }
    }
    rethrow;
  } finally {
    if (await part.exists()) await part.delete();
  }
}

/// Runs one install per package at a time: they share a file, and every source
/// of an extension has its own Update button.
class ApkInstallQueue<T> {
  final _running = <String, Future<T>>{};

  /// With [share], an install already under way counts as this one.
  Future<T> run(
    String pkg,
    Future<T> Function() install, {
    required bool share,
  }) async {
    for (
      var running = _running[pkg];
      running != null;
      running = _running[pkg]
    ) {
      final done = await running;
      if (share) return done;
    }
    final mine = _running[pkg] = install();
    try {
      return await mine;
    } finally {
      unawaited(_running.remove(pkg));
    }
  }
}
