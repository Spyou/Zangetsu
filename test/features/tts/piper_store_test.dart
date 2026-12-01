import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/tts/piper_store.dart';

void main() {
  test('picks the engine package from the Dart platform string', () {
    expect(piperAbi('3.12 (stable) on "android_arm64"')?.abi, 'arm64-v8a');
    expect(piperAbi('3.12 (stable) on "android_arm"')?.abi, 'armeabi-v7a');
    expect(piperAbi('3.12 (stable) on "android_x64"'), isNull);
    expect(piperAbi('3.12 (stable) on "ios_arm64"'), isNull);
  });

  test('every voice is an int8 build of a licence-checked dataset', () {
    final ids = {for (final v in piperVoices) v.id};
    expect(ids.length, piperVoices.length);
    for (final v in piperVoices) {
      expect(v.archive, endsWith('-int8'));
      expect(v.url, contains('/tts-models/${v.archive}.tar.bz2'));
    }
    for (final g in VoiceGender.values) {
      expect(piperVoices.any((v) => v.gender == g), isTrue, reason: '$g');
    }
    expect({for (final v in piperVoices) v.accent}, {'US', 'UK'});
    expect(piperVoiceById('ljspeech')?.megabytes, 21);
    expect(piperVoiceById('nope'), isNull);
  });
}
