import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// sherpa-onnx 2.x dropped the built-in Piper phonemizer, so this stays on the
/// last 1.x. The engine and voices are downloaded on demand; none of it ships
/// in the APK.
const piperEngineVersion = '1.13.8';

enum VoiceGender { female, male, neutral }

class PiperVoice {
  const PiperVoice(
    this.id,
    this.label,
    this.archive,
    this.accent,
    this.gender, {
    this.megabytes = 21,
  });
  final String id;
  final String label;
  final String archive; // sherpa-onnx release asset, without .tar.bz2
  final String accent; // 'US' or 'UK'
  final VoiceGender gender;
  final int megabytes;

  String get url =>
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$archive.tar.bz2';
}

// Only voices whose dataset licence allows this (public domain, CC0, CC BY,
// CC BY-SA, Apache-2.0); credits are in NOTICE.md. int8 builds keep each
// download near 21 MB. Gender is from a pitch check of each voice's output.
const piperVoices = [
  PiperVoice(
    'ljspeech',
    'LJSpeech',
    'vits-piper-en_US-ljspeech-medium-int8',
    'US',
    VoiceGender.female,
  ),
  PiperVoice(
    'kristin',
    'Kristin',
    'vits-piper-en_US-kristin-medium-int8',
    'US',
    VoiceGender.female,
  ),
  PiperVoice(
    'kathleen',
    'Kathleen',
    'vits-piper-en_US-kathleen-low-int8',
    'US',
    VoiceGender.female,
  ),
  PiperVoice(
    'norman',
    'Norman',
    'vits-piper-en_US-norman-medium-int8',
    'US',
    VoiceGender.male,
  ),
  PiperVoice(
    'john',
    'John',
    'vits-piper-en_US-john-medium-int8',
    'US',
    VoiceGender.male,
  ),
  PiperVoice(
    'joe',
    'Joe',
    'vits-piper-en_US-joe-medium-int8',
    'US',
    VoiceGender.male,
  ),
  PiperVoice(
    'bryce',
    'Bryce',
    'vits-piper-en_US-bryce-medium-int8',
    'US',
    VoiceGender.male,
  ),
  PiperVoice(
    'sam',
    'Sam',
    'vits-piper-en_US-sam-medium-int8',
    'US',
    VoiceGender.neutral,
  ),
  PiperVoice(
    'alba',
    'Alba',
    'vits-piper-en_GB-alba-medium-int8',
    'UK',
    VoiceGender.female,
  ),
  PiperVoice(
    'cori',
    'Cori',
    'vits-piper-en_GB-cori-medium-int8',
    'UK',
    VoiceGender.female,
  ),
  PiperVoice(
    'aru',
    'Aru',
    'vits-piper-en_GB-aru-medium-int8',
    'UK',
    VoiceGender.female,
    megabytes: 23,
  ),
  PiperVoice(
    'northern',
    'Northern English',
    'vits-piper-en_GB-northern_english_male-medium-int8',
    'UK',
    VoiceGender.male,
  ),
];

PiperVoice? piperVoiceById(String id) {
  for (final v in piperVoices) {
    if (v.id == id) return v;
  }
  return null;
}

/// Which native engine package fits this device, from `Platform.version`.
/// Null = no engine for this ABI (Piper unavailable, system voice only).
({String package, String abi})? piperAbi(String platformVersion) {
  if (platformVersion.contains('android_arm64')) {
    return (package: 'sherpa_onnx_android_arm64', abi: 'arm64-v8a');
  }
  if (platformVersion.contains('android_arm')) {
    return (package: 'sherpa_onnx_android_armeabi', abi: 'armeabi-v7a');
  }
  return null;
}

const _engineLibs = [
  'libonnxruntime.so',
  'libsherpa-onnx-c-api.so',
  'libsherpa-onnx-cxx-api.so',
];

class PiperStore {
  const PiperStore();

  // On iOS the engine is linked into the app; there is nothing to download.
  bool get needsEngine => Platform.isAndroid;

  bool get supported =>
      Platform.isIOS ||
      (Platform.isAndroid && piperAbi(Platform.version) != null);

  Future<Directory> _root() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/tts');

  Future<String> engineDir() async => '${(await _root()).path}/engine';

  Future<String> voiceDir(PiperVoice v) async =>
      '${(await _root()).path}/voices/${v.archive}';

  Future<bool> engineReady() async {
    if (!needsEngine) return true;
    final dir = await engineDir();
    return _engineLibs.every((f) => File('$dir/$f').existsSync());
  }

  Future<bool> voiceReady(PiperVoice v) async =>
      File('${await voiceDir(v)}/tokens.txt').existsSync();

  /// Engine megabytes still to fetch (0 once installed, or on iOS).
  Future<int> engineDownloadMb() async => await engineReady() ? 0 : 10;

  Future<void> installEngine({
    void Function(double)? onProgress,
    VoidCallback? onUnpack,
  }) async {
    if (await engineReady()) return;
    final abi = piperAbi(Platform.version);
    if (abi == null) throw UnsupportedError('No Piper engine for this device');
    final bytes = await _fetch(
      'https://pub.dev/api/archives/${abi.package}-$piperEngineVersion.tar.gz',
      onProgress,
    );
    onUnpack?.call();
    final dir = await engineDir();
    await Isolate.run(() {
      final tar = TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes));
      _extract(
        tar,
        dir,
        keep: (name) =>
            name.contains('/jniLibs/${abi.abi}/') &&
            _engineLibs.contains(name.split('/').last),
      );
    });
  }

  Future<void> installVoice(
    PiperVoice v, {
    void Function(double)? onProgress,
    VoidCallback? onUnpack,
  }) async {
    if (await voiceReady(v)) return;
    final bytes = await _fetch(v.url, onProgress);
    onUnpack?.call();
    final dir = await voiceDir(v);
    await Isolate.run(() {
      final tar = TarDecoder().decodeBytes(BZip2Decoder().decodeBytes(bytes));
      // The archive nests everything under its own folder; flatten it.
      _extract(tar, dir, keep: (_) => true, stripFirst: true);
    });
  }

  Future<void> removeVoice(PiperVoice v) async {
    final dir = Directory(await voiceDir(v));
    if (dir.existsSync()) await dir.delete(recursive: true);
  }

  Future<void> remove() async {
    final root = await _root();
    if (root.existsSync()) await root.delete(recursive: true);
  }

  Future<Uint8List> _fetch(
    String url,
    void Function(double)? onProgress,
  ) async {
    final res = await Dio().get<List<int>>(
      url,
      options: Options(responseType: ResponseType.bytes),
      onReceiveProgress: (got, total) {
        if (total > 0) onProgress?.call(got / total);
      },
    );
    return Uint8List.fromList(res.data!);
  }
}

// Writes into `<dir>.part`, then renames, so a cancelled download never leaves
// a half-installed folder that looks ready.
void _extract(
  Archive tar,
  String dir, {
  required bool Function(String) keep,
  bool stripFirst = false,
}) {
  final part = Directory('$dir.part');
  if (part.existsSync()) part.deleteSync(recursive: true);
  for (final f in tar) {
    if (!f.isFile || !keep(f.name)) continue;
    var rel = f.name;
    if (stripFirst) rel = rel.substring(rel.indexOf('/') + 1);
    if (rel.isEmpty || rel.contains('..')) continue;
    final out = File('${part.path}/${stripFirst ? rel : rel.split('/').last}');
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(f.content as List<int>);
  }
  final target = Directory(dir);
  if (target.existsSync()) target.deleteSync(recursive: true);
  target.parent.createSync(recursive: true);
  part.renameSync(dir);
}
