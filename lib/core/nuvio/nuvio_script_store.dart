import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../platform/app_paths.dart';

class NuvioScriptStore {
  NuvioScriptStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider =
          directoryProvider ?? (() => writableAppSubdir('nuvio'));

  final Future<Directory> Function() _directoryProvider;

  Future<File> _file(String uid) async {
    final dir = await _directoryProvider();
    final prefix = uid.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final name = prefix.length > 48 ? prefix.substring(0, 48) : prefix;
    final hash = sha256.convert(utf8.encode(uid)).toString().substring(0, 12);
    return File('${dir.path}/${name}_$hash.js');
  }

  Future<void> write(String uid, String code) async {
    final target = await _file(uid);
    final staging = await target.parent.createTemp('.write-');
    try {
      final temp = File('${staging.path}/script.js');
      await temp.writeAsString(code, flush: true);
      await temp.rename(target.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<String?> read(String uid) async {
    final file = await _file(uid);
    try {
      return await file.readAsString();
    } on PathNotFoundException {
      return null;
    }
  }

  Future<void> delete(String uid) async {
    final file = await _file(uid);
    try {
      await file.delete();
    } on PathNotFoundException {
      return;
    }
  }

  Future<void> deleteAll(Iterable<String> uids) async {
    for (final uid in uids) {
      await delete(uid);
    }
  }
}
