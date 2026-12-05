import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/dart_stream_precache.dart';
import 'package:watch_app/core/playback/playback_prefetch_service.dart';

void main() {
  tearDown(() async {
    await DartStreamPrecache.instance.cancelAll();
  });

  test(
    'DartStreamPrecache caches bounded prefix and splices seamlessly to upstream',
    () async {
      final payload = Uint8List.fromList(
        List<int>.generate(1024 * 1024, (i) => i % 251),
      );
      var rangeRequests = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        expect(req.headers.value('referer'), 'https://origin.example/');
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null && range.startsWith('bytes=')) {
          rangeRequests++;
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts[1].isEmpty
              ? payload.length - 1
              : int.parse(parts[1]).clamp(start, payload.length - 1);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${payload.length}',
          );
          req.response.headers.contentLength = end - start + 1;
          req.response.add(payload.sublist(start, end + 1));
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });

      final source = VideoSource(
        url: 'http://127.0.0.1:${server.port}/video.mp4',
        headers: const {'Referer': 'https://origin.example/'},
        container: SourceContainer.mp4,
      );

      // Pre-cache bounded 256 KB prefix.
      await DartStreamPrecache.instance.precache(
        slot: PrecacheSlot.title,
        source: source,
        targetSeconds: 4,
        maxBytes: 256 * 1024,
      );

      final loopback = DartStreamPrecache.instance.playbackUrlFor(source);
      expect(loopback, isNotNull);
      expect(rangeRequests, 1);

      // Read full stream through loopback proxy: first 256 KB from RAM,
      // tail 768 KB spliced seamlessly from upstream.
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(Uri.parse(loopback!));
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.ok);
      final received = BytesBuilder();
      await for (final chunk in resp) {
        received.add(chunk);
      }
      expect(received.takeBytes(), orderedEquals(payload));
      expect(rangeRequests, 2);

      // Cancel drops entry immediately.
      await DartStreamPrecache.instance.cancel(PrecacheSlot.title);
      expect(DartStreamPrecache.instance.playbackUrlFor(source), isNull);

      expect(
        DartStreamPrecache.ttlForSlot(PrecacheSlot.next),
        greaterThan(DartStreamPrecache.ttlForSlot(PrecacheSlot.title)),
      );
      expect(
        DartStreamPrecache.ttlForSlot(PrecacheSlot.next),
        const Duration(minutes: 45),
      );
    },
  );
}
