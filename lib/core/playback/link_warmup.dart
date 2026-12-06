import 'dart:async';
import 'dart:io';

import '../models/video_source.dart';

/// A light early start for players that load the video themselves (mpv):
/// a tiny request to the link the next episode will use, so DNS, TLS and the
/// server's own cache are ready when it opens. It changes nothing about what
/// plays and never throws.
class LinkWarmup {
  LinkWarmup._();

  /// The link and headers worth warming for [pick], or null when there is
  /// nothing to gain: nothing picked, a protected or torrent stream, or
  /// anything that is not a plain web link.
  static ({String url, Map<String, String> headers})? targetFor(
    VideoSource? pick,
  ) {
    if (pick == null ||
        pick.isDrm ||
        pick.container == SourceContainer.torrent) {
      return null;
    }
    final scheme = Uri.tryParse(pick.url)?.scheme;
    if (scheme != 'http' && scheme != 'https') return null;
    return (url: pick.url, headers: pick.headers ?? const <String, String>{});
  }

  /// Reads at most a few KB of [url]: a playlist (first 64 KB) or the first
  /// byte range of a file. Gives up after [timeout]. Returns true if the
  /// server answered.
  static Future<bool> warm(
    String url,
    Map<String, String> headers, {
    Duration timeout = const Duration(seconds: 8),
    HttpClient Function()? clientFactory,
  }) async {
    final client = (clientFactory ?? HttpClient.new)();
    try {
      return await _fetch(client, url, headers).timeout(timeout);
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static Future<bool> _fetch(
    HttpClient client,
    String url,
    Map<String, String> headers,
  ) async {
    final playlist = Uri.parse(url).path.toLowerCase().contains('.m3u8');
    final request = await client.getUrl(Uri.parse(url));
    headers.forEach(request.headers.set);
    if (!playlist) request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
    final response = await request.close();
    final limit = playlist ? 64 * 1024 : 1024;
    var read = 0;
    await for (final chunk in response) {
      read += chunk.length;
      if (read >= limit) break;
    }
    return response.statusCode >= 200 && response.statusCode < 400;
  }
}
