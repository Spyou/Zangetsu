import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_stream_parser.dart';

void main() {
  group('NuvioStreamParser', () {
    test(
      'parses valid .m3u8, .mp4, and .mkv streams with optional headers',
      () {
        final parsed = NuvioStreamParser.parse(
          [
            {
              'name': 'HLS Server',
              'title': 'Movie.2024.1080p.WEB-DL',
              'url': 'https://cdn.example.com/hls/master.m3u8?token=abc',
              'quality': '1080p',
              'headers': {
                'Referer': 'https://embed.example.com/',
                'User-Agent': 'CustomUA/1.0',
                'Origin': 'https://embed.example.com',
                'EmptyVal': '   ',
              },
            },
            {
              'name': 'Direct',
              'title': 'Encode 720p',
              'url': 'https://dl.example.com/video.mkv',
            },
            {'url': 'https://dl.example.com/movie.mp4', 'quality': '4K'},
          ],
          scraperName: 'MyScraper',
          scraperUid: 'repo1:myscraper',
        );

        expect(parsed, hasLength(3));

        expect(parsed[0].container, SourceContainer.hls);
        expect(parsed[0].quality, '1080p');
        expect(parsed[0].headers, {
          'Referer': 'https://embed.example.com/',
          'User-Agent': 'CustomUA/1.0',
          'Origin': 'https://embed.example.com',
        });
        final vs0 = parsed[0].toVideoSource();
        expect(vs0.headers, parsed[0].headers);
        expect(vs0.label, 'MyScraper · HLS Server · Movie.2024.1080p.WEB-DL');
        expect(vs0.container, SourceContainer.hls);

        expect(parsed[1].container, SourceContainer.mp4);
        expect(parsed[1].quality, '720p');
        expect(parsed[1].headers, isNull);

        expect(parsed[2].container, SourceContainer.mp4);
        expect(parsed[2].quality, '4K');
      },
    );

    test('filters out empty, malformed, and non-http URLs', () {
      final parsed = NuvioStreamParser.parse([
        {'url': ''},
        {'url': '   '},
        {'url': 'javascript:alert(1)'},
        {'url': 'ftp://files.example.com/a.mp4'},
        {'url': 'not a url'},
        {'url': 'https://'},
        {'name': 'Good', 'url': 'https://valid.example.com/stream.m3u8'},
      ]);

      expect(parsed, hasLength(1));
      expect(parsed.single.url, 'https://valid.example.com/stream.m3u8');
    });

    test('deduplicates identical URL and header pairs', () {
      final parsed = NuvioStreamParser.parse([
        {
          'url': 'https://valid.example.com/v.mp4',
          'headers': {'Referer': 'https://a.test'},
        },
        {
          'url': 'https://valid.example.com/v.mp4',
          'headers': {'Referer': 'https://a.test'},
        },
        {
          'url': 'https://valid.example.com/v.mp4',
          'headers': {'Referer': 'https://b.test'},
        },
      ]);

      expect(parsed, hasLength(2));
    });
  });
}
