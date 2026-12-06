import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/link_warmup.dart';

void main() {
  group('targetFor', () {
    test('a plain web link keeps its headers', () {
      final t = LinkWarmup.targetFor(
        const VideoSource(
          url: 'https://cdn.example/ep2.m3u8',
          headers: {'Referer': 'https://site.example'},
        ),
      );
      expect(t!.url, 'https://cdn.example/ep2.m3u8');
      expect(t.headers, {'Referer': 'https://site.example'});
    });

    test('nothing to warm for torrents, protected, local or no link', () {
      expect(LinkWarmup.targetFor(null), isNull);
      expect(
        LinkWarmup.targetFor(
          const VideoSource(
            url: 'http://127.0.0.1:9000/t',
            container: SourceContainer.torrent,
          ),
        ),
        isNull,
      );
      expect(
        LinkWarmup.targetFor(
          const VideoSource(
            url: 'https://cdn.example/a.mpd',
            drmKid: 'k',
            drmKey: 'v',
          ),
        ),
        isNull,
      );
      for (final u in [
        'file:///a.mp4',
        'content://x',
        'magnet:?xt=1',
        'nope',
      ]) {
        expect(LinkWarmup.targetFor(VideoSource(url: u)), isNull, reason: u);
      }
    });
  });

  group('warm', () {
    late HttpServer server;
    final requests = <({String path, Map<String, String> headers})>[];

    setUp(() async {
      requests.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final headers = <String, String>{};
        req.headers.forEach((k, v) => headers[k] = v.join(','));
        requests.add((path: req.uri.path, headers: headers));
        if (req.uri.path == '/redirect') {
          req.response
            ..statusCode = 302
            ..headers.set('location', '/video.mp4');
        } else if (req.uri.path == '/missing') {
          req.response.statusCode = 404;
        } else if (req.uri.path == '/slow') {
          await Future<void>.delayed(const Duration(seconds: 5));
        } else {
          req.response.write(List.filled(200000, 'x').join());
        }
        await req.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    String url(String path) => 'http://127.0.0.1:${server.port}$path';

    test('a file gets one small range request with the link headers', () async {
      final ok = await LinkWarmup.warm(url('/video.mp4'), {
        'Referer': 'https://site.example',
      });
      expect(ok, isTrue);
      expect(requests.single.headers['range'], 'bytes=0-1023');
      expect(requests.single.headers['referer'], 'https://site.example');
    });

    test('a playlist is fetched whole-ish, without a range', () async {
      await LinkWarmup.warm(url('/master.m3u8'), const {});
      expect(requests.single.path, '/master.m3u8');
      expect(requests.single.headers.containsKey('range'), isFalse);
    });

    test('follows a redirect to the real file', () async {
      expect(await LinkWarmup.warm(url('/redirect'), const {}), isTrue);
      expect(requests.map((r) => r.path), ['/redirect', '/video.mp4']);
    });

    test(
      'an error answer, a dead server and a slow server never throw',
      () async {
        expect(await LinkWarmup.warm(url('/missing'), const {}), isFalse);
        expect(
          await LinkWarmup.warm('http://127.0.0.1:1/none', const {}),
          isFalse,
        );
        expect(
          await LinkWarmup.warm(
            url('/slow'),
            const {},
            timeout: const Duration(milliseconds: 200),
          ),
          isFalse,
        );
      },
    );
  });
}
