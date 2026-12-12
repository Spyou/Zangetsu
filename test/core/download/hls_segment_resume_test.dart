import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/download/hls_downloader.dart';

void main() {
  late Directory directory;
  late HttpServer server;
  late String base;
  late Dio dio;
  late Map<String, int> requests;
  late bool failLast;
  late String playlist;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('hls-segments');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    dio = Dio();
    requests = {};
    failLast = true;
    playlist =
        '#EXTM3U\n'
        '#EXT-X-MAP:URI="init"\n'
        '#EXTINF:1,\nfirst\n'
        '#EXTINF:1,\nlast\n'
        '#EXT-X-ENDLIST\n';
    server.listen((request) async {
      final name = request.uri.path;
      requests.update(name, (count) => count + 1, ifAbsent: () => 1);
      final response = request.response;
      if (name == '/playlist') {
        response.write(playlist);
      } else if (name == '/last' && failLast) {
        response.statusCode = HttpStatus.forbidden;
      } else if (name == '/range') {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range == 'bytes=0-3' || range == 'bytes=4-7') {
          final isInit = range == 'bytes=0-3';
          response.statusCode = HttpStatus.partialContent;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes ${isInit ? '0-3' : '4-7'}/8',
          );
          response.write(isInit ? 'init' : 'data');
        } else {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        }
      } else {
        response.write(name.substring(1));
      }
      await response.close();
    });
  });

  tearDown(() async {
    dio.close(force: true);
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  Directory checkpoints() => Directory('${directory.path}/checkpoints');
  File output() => File('${directory.path}/video.mp4');

  Future<String?> download() => HlsDownloader(dio).download(
    url: '$base/playlist',
    headers: const {},
    outputPath: output().path,
    preferredQuality: 'best',
    connections: 1,
    onProgress: (_) {},
    canceled: () => false,
    checkpointDirectory: checkpoints(),
  );

  test('resumes from verified init and media segments', () async {
    expect(await download(), contains('segment 2/2'));
    expect(await output().exists(), isFalse);
    failLast = false;
    expect(await download(), isNull);
    expect(await output().readAsString(), 'initfirstlast');
    expect(requests['/init'], 1);
    expect(requests['/first'], 1);
    expect(requests['/last'], 2);
  });

  test('re-fetches a corrupted checkpoint', () async {
    expect(await download(), isNotNull);
    final saved = await checkpoints()
        .list(recursive: true)
        .firstWhere((entry) => entry.path.endsWith('/0.segment'));
    await File(saved.path).writeAsString('invalid');
    failLast = false;
    expect(await download(), isNull);
    expect(requests['/first'], 2);
    expect(await output().readAsString(), 'initfirstlast');
  });

  test('does not reuse checkpoints after playlist identity changes', () async {
    expect(await download(), isNotNull);
    playlist = playlist.replaceFirst('#EXTINF:1,', '#EXTINF:2,');
    failLast = false;
    expect(await download(), isNull);
    expect(requests['/init'], 2);
    expect(requests['/first'], 2);
  });

  test('requests exact initialization and media byte ranges', () async {
    playlist =
        '#EXTM3U\n'
        '#EXT-X-MAP:URI="range",BYTERANGE="4@0"\n'
        '#EXTINF:1,\n#EXT-X-BYTERANGE:4@4\nrange\n'
        '#EXT-X-ENDLIST\n';
    expect(await download(), isNull);
    expect(await output().readAsString(), 'initdata');
    expect(requests['/range'], 2);
  });
}
