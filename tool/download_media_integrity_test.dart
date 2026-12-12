import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/download/hls_downloader.dart';

Future<ProcessResult> command(String executable, List<String> args) async {
  final result = await Process.run(executable, args);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  return result;
}

void main() {
  for (final format in ['mpegts', 'fmp4', 'encrypted']) {
    test('offline $format retains video, audio, and runtime', () async {
      final dir = await Directory.systemTemp.createTemp('download-media');
      addTearDown(() => dir.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      server.listen((request) async {
        // Serve only files from this generated fixture and verify that the
        // download forwards provider-specific headers to each resource.
        final file = File('${dir.path}/${request.uri.pathSegments.last}');
        if (request.headers.value('X-Fixture') != 'media' ||
            !await file.exists()) {
          request.response.statusCode = HttpStatus.forbidden;
        } else {
          await request.response.addStream(file.openRead());
        }
        await request.response.close();
      });

      final playlist = '${dir.path}/index.m3u8';
      final encrypted = format == 'encrypted';
      if (encrypted) {
        final key = File('${dir.path}/fixture.key');
        await key.writeAsBytes(List<int>.generate(16, (index) => index));
        await File(
          '${dir.path}/key-info',
        ).writeAsString('$base/fixture.key\n${key.path}\n');
      }
      await command('ffmpeg', [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=160x90:rate=12',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=44100',
        '-t',
        '4',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-g',
        '12',
        '-c:a',
        'aac',
        '-f',
        'hls',
        '-hls_time',
        '1',
        '-hls_playlist_type',
        'vod',
        '-hls_segment_type',
        encrypted ? 'mpegts' : format,
        if (encrypted) ...['-hls_key_info_file', '${dir.path}/key-info'],
        playlist,
      ]);
      final offline = '${dir.path}/offline.${format == 'fmp4' ? 'mp4' : 'ts'}';
      final error = await HlsDownloader(dio).download(
        url: '$base/index.m3u8',
        headers: const {'X-Fixture': 'media'},
        outputPath: offline,
        preferredQuality: 'best',
        onProgress: (_) {},
        canceled: () => false,
        checkpointDirectory: Directory('${dir.path}/checkpoints'),
      );
      expect(error, isNull);

      final probe = await command('ffprobe', [
        '-v',
        'error',
        '-show_entries',
        'stream=codec_type,codec_name:format=duration',
        '-of',
        'json',
        offline,
      ]);
      final metadata = jsonDecode(probe.stdout as String) as Map;
      final streams = metadata['streams'] as List;
      expect(
        streams.any(
          (s) => s['codec_type'] == 'video' && s['codec_name'] == 'h264',
        ),
        isTrue,
      );
      expect(
        streams.any(
          (s) => s['codec_type'] == 'audio' && s['codec_name'] == 'aac',
        ),
        isTrue,
      );
      expect(
        double.parse((metadata['format'] as Map)['duration'] as String),
        closeTo(4, 0.3),
      );
      await command('ffmpeg', [
        '-v',
        'error',
        '-xerror',
        '-i',
        offline,
        '-f',
        'null',
        '-',
      ]);
    });
  }
}
