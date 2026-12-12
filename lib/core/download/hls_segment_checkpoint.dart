import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// An app-private cache of verified segments for one resolved rendition.
class HlsSegmentCheckpoint {
  HlsSegmentCheckpoint(Directory root, List<Object?> identity)
    : directory = Directory(
        '${root.path}/${sha256.convert(utf8.encode(jsonEncode(identity)))}',
      );

  final Directory directory;
  static const _digestLength = 32;

  Future<Uint8List?> read(int index) async {
    try {
      final bytes = await _segment(index).readAsBytes();
      if (bytes.length <= _digestLength) return null;
      final payload = Uint8List.sublistView(bytes, _digestLength);
      final digest = sha256.convert(payload).bytes;
      for (var i = 0; i < _digestLength; i++) {
        if (bytes[i] != digest[i]) return null;
      }
      return payload;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> write(int index, Uint8List bytes) async {
    await directory.create(recursive: true);
    final target = _segment(index);
    final partial = File('${target.path}.tmp');
    final file = await partial.open(mode: FileMode.write);
    try {
      await file.writeFrom(sha256.convert(bytes).bytes);
      await file.writeFrom(bytes);
      await file.flush();
    } finally {
      await file.close();
    }
    await partial.rename(target.path);
  }

  File _segment(int index) => File('${directory.path}/$index.segment');
}
