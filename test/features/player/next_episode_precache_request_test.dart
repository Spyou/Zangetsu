import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/features/player/phone_playback_launch.dart';

void main() {
  test('a plain web link is handed over with its headers', () {
    final request = nextEpisodePrecacheRequest(
      const VideoSource(
        url: 'https://cdn.example/ep2.m3u8',
        headers: {'Referer': 'https://site.example'},
      ),
    );
    expect(request, {
      'url': 'https://cdn.example/ep2.m3u8',
      'headers': {'Referer': 'https://site.example'},
      'mimeType': 'application/x-mpegURL',
    });
  });

  test('a link without headers sends an empty map', () {
    final request = nextEpisodePrecacheRequest(
      const VideoSource(url: 'http://cdn.example/ep2.mp4'),
    );
    expect(request!['headers'], isEmpty);
  });

  test('nothing picked means nothing to warm', () {
    expect(nextEpisodePrecacheRequest(null), isNull);
  });

  test('torrents, local files and other schemes are never warmed', () {
    expect(
      nextEpisodePrecacheRequest(
        const VideoSource(
          url: 'http://127.0.0.1:9000/t',
          container: SourceContainer.torrent,
        ),
      ),
      isNull,
    );
    for (final url in [
      'file:///sdcard/ep2.mp4',
      'content://media/ep2',
      'magnet:?xt=urn:btih:abc',
      'not a url',
    ]) {
      expect(
        nextEpisodePrecacheRequest(VideoSource(url: url)),
        isNull,
        reason: url,
      );
    }
  });

  test('protected (DRM) streams are never warmed', () {
    expect(
      nextEpisodePrecacheRequest(
        const VideoSource(
          url: 'https://cdn.example/live.mpd',
          drmKid: 'kid',
          drmKey: 'key',
        ),
      ),
      isNull,
    );
  });

  test('a playlist served from a plain URL still says it is HLS', () {
    final request = nextEpisodePrecacheRequest(
      const VideoSource(
        url: 'https://cdn.example/stream/abc',
        container: SourceContainer.hls,
      ),
    );
    expect(request!['mimeType'], 'application/x-mpegURL');
  });

  test('no type hint is sent when the link gives none', () {
    final request = nextEpisodePrecacheRequest(
      const VideoSource(url: 'https://cdn.example/stream/abc'),
    );
    expect(request!.containsKey('mimeType'), isFalse);
  });
}
