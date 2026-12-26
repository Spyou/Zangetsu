import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/download/hls_downloader.dart';
import 'package:watch_app/core/playback/hls.dart';

const _master = 'https://cdn.test/master.m3u8';

String _masterWith({String codecs = ''}) => [
  '#EXTM3U',
  '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Jap",LANGUAGE="ja",DEFAULT=NO,URI="audio_ja.m3u8"',
  '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Eng",LANGUAGE="en",DEFAULT=YES,URI="audio_en.m3u8"',
  '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="other",NAME="X",URI="other.m3u8"',
  '#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720,AUDIO="aud"$codecs',
  'video720.m3u8',
  '#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=640x360,AUDIO="aud"$codecs',
  'video360.m3u8',
].join('\n');

String _media(String prefix, int n) => [
  '#EXTM3U',
  '#EXT-X-TARGETDURATION:4',
  '#EXT-X-MEDIA-SEQUENCE:0',
  for (var i = 0; i < n; i++) ...[
    '#EXTINF:4.0,',
    'https://cdn.test/$prefix$i.ts',
  ],
  '#EXT-X-ENDLIST',
].join('\n');

/// A tiny HLS host: [master] at master.m3u8, media playlists by name, and any
/// `.ts` answers with its own name so a test can tell the streams apart.
class _Host implements HttpClientAdapter {
  _Host(this.master, {this.failAudio = false, this.failJapanese = false});
  final String master;
  final bool failAudio;
  final bool failJapanese;

  @override
  Future<ResponseBody> fetch(RequestOptions o, a, b) async {
    final url = o.uri.toString();
    if (url == _master) return ResponseBody.fromString(master, 200);
    if (url.contains('audio_en') && failAudio) {
      return ResponseBody.fromString('', 500);
    }
    if (url.endsWith('video720.m3u8')) {
      return ResponseBody.fromString(_media('v', 2), 200);
    }
    if (url.endsWith('audio_en.m3u8')) {
      return ResponseBody.fromString(_media('a', 2), 200);
    }
    if (url.contains('audio_ja') && failJapanese) {
      return ResponseBody.fromString('', 500);
    }
    if (url.endsWith('.m3u8')) {
      return ResponseBody.fromString(_media('x', 1), 200);
    }
    return ResponseBody.fromBytes(
      Uint8List.fromList(url.split('/').last.codeUnits),
      200,
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<(String?, Directory, List<double>)> _run(
  String master, {
  bool failAudio = false,
  bool failJapanese = false,
  bool allAudio = true,
}) async {
  final dir = await Directory.systemTemp.createTemp('hls_audio_test');
  final dio = Dio()
    ..httpClientAdapter = _Host(
      master,
      failAudio: failAudio,
      failJapanese: failJapanese,
    );
  final progress = <double>[];
  final err = await HlsDownloader(dio, allAudio: allAudio).download(
    url: _master,
    headers: const {},
    outputPath: '${dir.path}/ep.ts',
    preferredQuality: 'best',
    onProgress: progress.add,
    canceled: () => false,
  );
  return (err, dir, progress);
}

/// What was saved beside the video, by the end of its name.
Future<Map<String, String>> _audio(Directory dir) async => {
  for (final f in await hlsAudioFiles('${dir.path}/ep.ts'))
    f.path.split(hlsAudioSuffix).last: await f.readAsString(),
};

void main() {
  group('hlsAudioForVariant', () {
    test('lists the variant\'s own group, the default first', () {
      final a = hlsAudioForVariant(
        _masterWith(),
        _master,
        'https://cdn.test/video720.m3u8',
      );
      expect(a?.tracks, [
        (uri: 'https://cdn.test/audio_en.m3u8', lang: 'en'),
        (uri: 'https://cdn.test/audio_ja.m3u8', lang: 'ja'),
      ]);
      expect(a?.embedded, isFalse);
      expect(a?.videoOnly, isFalse); // no CODECS: not proven
    });

    test('is video-only only when CODECS names no audio codec', () {
      expect(
        hlsAudioForVariant(
          _masterWith(codecs: ',CODECS="avc1.64001f"'),
          _master,
          'https://cdn.test/video720.m3u8',
        )?.videoOnly,
        isTrue,
      );
      expect(
        hlsAudioForVariant(
          _masterWith(codecs: ',CODECS="avc1.64001f,mp4a.40.2"'),
          _master,
          'https://cdn.test/video720.m3u8',
        )?.videoOnly,
        isFalse,
      );
    });

    test('a variant without an AUDIO group has nothing separate', () {
      const plain =
          '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=640x360\nv.m3u8';
      expect(
        hlsAudioForVariant(plain, _master, 'https://cdn.test/v.m3u8'),
        isNull,
      );
    });

    test('a group whose renditions have no URI is muxed in the video', () {
      const muxed =
          '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Eng"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=1,AUDIO="aud"\nv.m3u8';
      expect(
        hlsAudioForVariant(muxed, _master, 'https://cdn.test/v.m3u8'),
        isNull,
      );
    });
  });

  group('HlsDownloader with a separate audio rendition', () {
    test('saves every audio beside the video', () async {
      final (err, dir, progress) = await _run(_masterWith());
      addTearDown(() => dir.delete(recursive: true));
      expect(err, isNull);
      expect(File('${dir.path}/ep.ts').readAsStringSync(), 'v0.tsv1.ts');
      expect(await _audio(dir), {'0.en': 'a0.tsa1.ts', '1.ja': 'x0.ts'});
      expect(progress.last, closeTo(1, 1e-9));
      expect(progress, orderedEquals([...progress]..sort())); // never goes back
    });

    test('a master without a separate track leaves no audio file', () async {
      final (err, dir, _) = await _run(
        '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720\nvideo720.m3u8',
      );
      addTearDown(() => dir.delete(recursive: true));
      expect(err, isNull);
      expect(await _audio(dir), isEmpty);
    });

    test('a language that fails is left out', () async {
      final (err, dir, progress) = await _run(
        _masterWith(codecs: ',CODECS="avc1.64001f"'),
        failJapanese: true,
      );
      addTearDown(() => dir.delete(recursive: true));
      expect(err, isNull);
      expect((await _audio(dir)).keys, ['0.en']);
      expect(progress.last, closeTo(1, 1e-9));
    });

    test('languages besides the one in the video are all extra', () async {
      final (err, dir, _) = await _run(
        '#EXTM3U\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Japanese",DEFAULT=YES\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Hindi 5.1",URI="audio_hi.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720,AUDIO="a"\n'
        'video720.m3u8',
      );
      addTearDown(() => dir.delete(recursive: true));
      expect(err, isNull);
      expect((await _audio(dir)).keys, ['1.Hindi']);
    });

    test('only the default where one file cannot hold them all', () async {
      final (err, dir, _) = await _run(_masterWith(), allAudio: false);
      addTearDown(() => dir.delete(recursive: true));
      expect(err, isNull);
      expect((await _audio(dir)).keys, ['0.en']);
    });

    test(
      'unreachable audio fails the download when the video has none',
      () async {
        final (err, dir, _) = await _run(
          _masterWith(codecs: ',CODECS="avc1.64001f"'),
          failAudio: true,
        );
        addTearDown(() => dir.delete(recursive: true));
        expect(err, startsWith('audio track failed'));
      },
    );

    test('unreachable audio is skipped when it is not proven needed', () async {
      final (err, dir, _) = await _run(_masterWith(), failAudio: true);
      addTearDown(() => dir.delete(recursive: true));
      expect(err, isNull);
      expect(File('${dir.path}/ep.ts').existsSync(), isTrue);
      expect((await _audio(dir)).keys, ['1.ja']);
    });
  });
}
