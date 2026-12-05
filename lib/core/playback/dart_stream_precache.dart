import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/video_source.dart';
import 'playback_prefetch_service.dart';

class _CachedStreamEntry {
  _CachedStreamEntry({
    required this.token,
    required this.slot,
    required this.sourceUrl,
    required this.headers,
    required this.bytes,
    required this.complete,
    required this.acceptsRanges,
    required this.totalLength,
    required this.contentType,
    required this.createdAt,
    this.rewrittenPlaylist,
  });

  final String token;
  final PrecacheSlot slot;
  final String sourceUrl;
  final Map<String, String> headers;
  final Uint8List bytes;
  final bool complete;
  final bool acceptsRanges;
  final int? totalLength;
  final String? contentType;
  final DateTime createdAt;
  final String? rewrittenPlaylist;
}

class _PrecacheJob {
  _PrecacheJob(this.slot);
  final PrecacheSlot slot;
  bool cancelled = false;
  HttpClient? client;

  void cancel() {
    cancelled = true;
    try {
      client?.close(force: true);
    } catch (_) {}
    client = null;
  }
}

/// Bounded in-memory HTTP byte-prefix & HLS initial-segment pre-cacher for
/// Dart MPV (`media_kit`) playback.
///
/// Allocates no `Player` or native codec instances (zero ghost audio), enforces
/// strict byte ceilings (`4 MB` title / `8 MB` next / `12 MB` total), and
/// cancels network I/O immediately on navigation away or toggle disable.
class DartStreamPrecache implements StreamPrecacheBackend {
  DartStreamPrecache._();

  static final DartStreamPrecache instance = DartStreamPrecache._();

  static const int maxTitleBytes = 4 * 1024 * 1024;
  static const int maxNextBytes = 8 * 1024 * 1024;
  static const int maxTotalBytes = 12 * 1024 * 1024;
  static const Duration entryTtl = Duration(minutes: 2);
  static const Duration nextEntryTtl = Duration(minutes: 45);

  static Duration ttlForSlot(PrecacheSlot slot) =>
      slot == PrecacheSlot.next ? nextEntryTtl : entryTtl;

  final Map<PrecacheSlot, _PrecacheJob> _jobs = {};
  final LinkedHashMap<String, _CachedStreamEntry> _entriesByKey =
      LinkedHashMap();
  final Map<String, _CachedStreamEntry> _entriesByToken = {};

  HttpServer? _server;
  int _tokenSeq = 0;
  bool _yieldNextSlot = false;

  /// Pauses background `PrecacheSlot.next` HTTP reads while active playback buffers.
  void setYieldNextSlot(bool yieldSlot) {
    _yieldNextSlot = yieldSlot;
  }

  static String entryKey(String url, Map<String, String>? headers) {
    final sorted = (headers ?? const <String, String>{}).entries.toList()
      ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase()));
    final h = sorted.map((e) => '${e.key.toLowerCase()}=${e.value}').join('&');
    return '$url|$h';
  }

  Future<HttpServer> _ensureServer() async {
    final existing = _server;
    if (existing != null) return existing;
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen(_handleRequest, onError: (_) {});
    _server = srv;
    return srv;
  }

  /// Returns a loopback URL when [source] has fresh pre-cached bytes ready
  /// for instant MPV start, or `null` to open [source.url] directly.
  String? playbackUrlFor(VideoSource source) {
    final srv = _server;
    if (srv == null) return null;
    final key = entryKey(source.url, source.headers);
    final entry = _entriesByKey[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.createdAt) > ttlForSlot(entry.slot)) {
      _removeEntry(key);
      return null;
    }
    final isHls = entry.rewrittenPlaylist != null;
    final suffix = isHls ? '.m3u8' : '';
    return 'http://127.0.0.1:${srv.port}/p/${entry.token}$suffix';
  }

  @override
  Future<void> precache({
    required PrecacheSlot slot,
    required VideoSource source,
    required int targetSeconds,
    required int maxBytes,
  }) async {
    await cancel(slot);
    final uri = Uri.tryParse(source.url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return;
    }
    final cap = maxBytes.clamp(
      256 * 1024,
      slot == PrecacheSlot.next ? maxNextBytes : maxTitleBytes,
    );
    final job = _PrecacheJob(slot);
    _jobs[slot] = job;
    try {
      await _ensureServer();
      if (job.cancelled) return;
      final isHls =
          source.container == SourceContainer.hls ||
          uri.path.toLowerCase().endsWith('.m3u8');
      if (isHls) {
        await _precacheHls(
          job,
          uri,
          source.headers ?? const <String, String>{},
          cap,
        );
      } else {
        await _precacheProgressive(
          job,
          uri,
          source.headers ?? const <String, String>{},
          cap,
        );
      }
    } catch (_) {
      // Pre-caching is strictly best-effort.
    } finally {
      if (identical(_jobs[slot], job)) {
        _jobs.remove(slot);
      }
    }
  }

  Future<void> _precacheProgressive(
    _PrecacheJob job,
    Uri uri,
    Map<String, String> headers,
    int capBytes,
  ) async {
    final fetched = await _fetchBounded(
      job,
      uri,
      headers,
      capBytes,
      requestRange: true,
    );
    if (fetched == null || job.cancelled) return;
    if (!fetched.complete && !fetched.acceptsRanges) return;
    _storeEntry(
      slot: job.slot,
      sourceUrl: uri.toString(),
      headers: headers,
      bytes: fetched.bytes,
      complete: fetched.complete,
      acceptsRanges: fetched.acceptsRanges,
      totalLength: fetched.totalLength,
      contentType: fetched.contentType,
    );
  }

  Future<void> _precacheHls(
    _PrecacheJob job,
    Uri masterOrMediaUri,
    Map<String, String> headers,
    int capBytes,
  ) async {
    final srv = _server;
    if (srv == null) return;
    final top = await _fetchBounded(
      job,
      masterOrMediaUri,
      headers,
      512 * 1024,
      requestRange: false,
    );
    if (top == null || !top.complete || job.cancelled) return;
    final topBody = utf8.decode(top.bytes, allowMalformed: true);
    var remaining = capBytes - top.bytes.length;
    if (remaining <= 0) return;

    final variantUrl = _firstHlsVariant(topBody, masterOrMediaUri);
    if (variantUrl != null) {
      final variantUri = Uri.parse(variantUrl);
      final varRes = await _fetchBounded(
        job,
        variantUri,
        headers,
        remaining.clamp(1, 512 * 1024),
        requestRange: false,
      );
      if (varRes == null || !varRes.complete || job.cancelled) return;
      final varBody = utf8.decode(varRes.bytes, allowMalformed: true);
      remaining -= varRes.bytes.length;
      final rewrittenMedia = await _cacheInitialSegments(
        job,
        varBody,
        variantUri,
        headers,
        remaining,
        srv.port,
      );
      if (job.cancelled) return;
      final varEntry = _storeEntry(
        slot: job.slot,
        sourceUrl: variantUrl,
        headers: headers,
        bytes: Uint8List.fromList(utf8.encode(rewrittenMedia)),
        complete: true,
        acceptsRanges: false,
        totalLength: null,
        contentType: 'application/vnd.apple.mpegurl',
        rewrittenPlaylist: rewrittenMedia,
      );
      if (varEntry == null) return;
      final rewrittenTop = topBody.replaceFirst(
        _rawVariantLine(topBody) ?? variantUrl,
        'http://127.0.0.1:${srv.port}/p/${varEntry.token}.m3u8',
      );
      _storeEntry(
        slot: job.slot,
        sourceUrl: masterOrMediaUri.toString(),
        headers: headers,
        bytes: Uint8List.fromList(utf8.encode(rewrittenTop)),
        complete: true,
        acceptsRanges: false,
        totalLength: null,
        contentType: 'application/vnd.apple.mpegurl',
        rewrittenPlaylist: rewrittenTop,
      );
      return;
    }

    final rewrittenMedia = await _cacheInitialSegments(
      job,
      topBody,
      masterOrMediaUri,
      headers,
      remaining,
      srv.port,
    );
    if (job.cancelled) return;
    _storeEntry(
      slot: job.slot,
      sourceUrl: masterOrMediaUri.toString(),
      headers: headers,
      bytes: Uint8List.fromList(utf8.encode(rewrittenMedia)),
      complete: true,
      acceptsRanges: false,
      totalLength: null,
      contentType: 'application/vnd.apple.mpegurl',
      rewrittenPlaylist: rewrittenMedia,
    );
  }

  Future<String> _cacheInitialSegments(
    _PrecacheJob job,
    String mediaBody,
    Uri baseUri,
    Map<String, String> headers,
    int budgetBytes,
    int port,
  ) async {
    var remaining = budgetBytes;
    final lines = const LineSplitter().convert(mediaBody);
    final out = <String>[];
    var segmentsCached = 0;
    for (final raw in lines) {
      if (job.cancelled) break;
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) {
        out.add(raw);
        continue;
      }
      final abs = baseUri.resolve(trimmed).toString();
      if (segmentsCached < 2 && remaining > 0) {
        final seg = await _fetchBounded(
          job,
          Uri.parse(abs),
          headers,
          remaining,
          requestRange: false,
        );
        if (seg != null && seg.complete && !job.cancelled) {
          remaining -= seg.bytes.length;
          segmentsCached++;
          final stored = _storeEntry(
            slot: job.slot,
            sourceUrl: abs,
            headers: headers,
            bytes: seg.bytes,
            complete: true,
            acceptsRanges: true,
            totalLength: seg.bytes.length,
            contentType: seg.contentType,
          );
          if (stored != null) {
            out.add('http://127.0.0.1:$port/p/${stored.token}');
            continue;
          }
        }
      }
      out.add(abs);
    }
    return out.join('\n');
  }

  Future<
    ({
      Uint8List bytes,
      bool complete,
      bool acceptsRanges,
      int? totalLength,
      String? contentType,
    })?
  >
  _fetchBounded(
    _PrecacheJob job,
    Uri uri,
    Map<String, String> headers,
    int maxBytes, {
    required bool requestRange,
  }) async {
    if (job.cancelled) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    job.client = client;
    try {
      while (!job.cancelled &&
          job.slot == PrecacheSlot.next &&
          _yieldNextSlot) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (job.cancelled) return null;
      final req = await client.getUrl(uri);
      headers.forEach(req.headers.set);
      if (requestRange) {
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${maxBytes - 1}');
      }
      final resp = await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode >= 400 || job.cancelled) return null;
      final acceptRanges =
          (resp.headers.value(HttpHeaders.acceptRangesHeader) ?? '')
              .toLowerCase()
              .contains('bytes') ||
          resp.statusCode == HttpStatus.partialContent;
      final contentRange = resp.headers.value(HttpHeaders.contentRangeHeader);
      final totalLen =
          _parseTotalFromRange(contentRange) ??
          (resp.contentLength > 0 && !requestRange ? resp.contentLength : null);
      final contentType = resp.headers.contentType?.mimeType;
      final builder = BytesBuilder(copy: false);
      var hitEof = true;
      await for (final chunk in resp) {
        while (!job.cancelled &&
            job.slot == PrecacheSlot.next &&
            _yieldNextSlot) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (job.cancelled) return null;
        if (builder.length + chunk.length > maxBytes) {
          final take = maxBytes - builder.length;
          if (take > 0) builder.add(chunk.sublist(0, take));
          hitEof = false;
          break;
        }
        builder.add(chunk);
      }
      if (job.cancelled || builder.length == 0) return null;
      final bytes = builder.takeBytes();
      final complete =
          hitEof && (totalLen == null || bytes.length >= totalLen);
      return (
        bytes: bytes,
        complete: complete,
        acceptsRanges: acceptRanges,
        totalLength: totalLen,
        contentType: contentType,
      );
    } finally {
      if (identical(job.client, client)) {
        job.client = null;
      }
      client.close(force: true);
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final segs = request.uri.pathSegments;
      if (segs.length < 2 || segs[0] != 'p') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final rawToken = segs[1];
      final token = rawToken.endsWith('.m3u8')
          ? rawToken.substring(0, rawToken.length - 5)
          : rawToken;
      final entry = _entriesByToken[token];
      if (entry == null ||
          DateTime.now().difference(entry.createdAt) >
              ttlForSlot(entry.slot)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      final parsedRange = _parseRangeHeader(rangeHeader);
      final start = parsedRange?.start ?? 0;
      final requestedEnd = parsedRange?.end;

      if (start < 0 || start >= entry.bytes.length) {
        // Beyond pre-cached prefix: proxy upstream directly with original headers.
        await _proxyUpstream(request, entry, start, requestedEnd);
        return;
      }

      if (entry.contentType != null) {
        request.response.headers.set(
          HttpHeaders.contentTypeHeader,
          entry.contentType!,
        );
      }
      request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

      final total = entry.totalLength ?? (entry.complete ? entry.bytes.length : null);
      if (parsedRange != null && total != null) {
        final end = requestedEnd != null
            ? requestedEnd.clamp(start, total - 1)
            : total - 1;
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$total',
        );
        request.response.headers.contentLength = end - start + 1;
      } else if (total != null && start == 0) {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentLength = total;
      } else {
        request.response.statusCode = HttpStatus.ok;
      }

      final memEnd = requestedEnd != null
          ? (requestedEnd + 1).clamp(start, entry.bytes.length)
          : entry.bytes.length;
      request.response.add(entry.bytes.sublist(start, memEnd));

      if (!entry.complete &&
          (requestedEnd == null || requestedEnd >= entry.bytes.length)) {
        await _appendUpstreamTail(
          request.response,
          entry,
          entry.bytes.length,
          requestedEnd,
        );
      }
      await request.response.close();
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _proxyUpstream(
    HttpRequest request,
    _CachedStreamEntry entry,
    int start,
    int? end,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(entry.sourceUrl));
      entry.headers.forEach(req.headers.set);
      if (start > 0 || end != null) {
        req.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=$start-${end ?? ''}',
        );
      }
      final resp = await req.close();
      request.response.statusCode = resp.statusCode;
      resp.headers.forEach((k, vals) {
        if (k.toLowerCase() == 'transfer-encoding') return;
        for (final v in vals) {
          request.response.headers.add(k, v);
        }
      });
      await resp.pipe(request.response);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _appendUpstreamTail(
    HttpResponse out,
    _CachedStreamEntry entry,
    int startFrom,
    int? end,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(entry.sourceUrl));
      entry.headers.forEach(req.headers.set);
      req.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=$startFrom-${end ?? ''}',
      );
      final resp = await req.close();
      if (resp.statusCode >= 400) return;
      await out.addStream(resp);
    } finally {
      client.close(force: true);
    }
  }

  _CachedStreamEntry? _storeEntry({
    required PrecacheSlot slot,
    required String sourceUrl,
    required Map<String, String> headers,
    required Uint8List bytes,
    required bool complete,
    required bool acceptsRanges,
    required int? totalLength,
    required String? contentType,
    String? rewrittenPlaylist,
  }) {
    final now = DateTime.now();
    final expired = _entriesByKey.entries
        .where(
          (e) =>
              now.difference(e.value.createdAt) > ttlForSlot(e.value.slot),
        )
        .map((e) => e.key)
        .toList();
    for (final k in expired) {
      _removeEntry(k);
    }
    while (_totalBytes + bytes.length > maxTotalBytes &&
        _entriesByKey.isNotEmpty) {
      _removeEntry(_entriesByKey.keys.first);
    }
    if (bytes.length > maxTotalBytes) return null;
    final key = entryKey(sourceUrl, headers);
    _removeEntry(key);
    final token = '${++_tokenSeq}';
    final entry = _CachedStreamEntry(
      token: token,
      slot: slot,
      sourceUrl: sourceUrl,
      headers: Map<String, String>.unmodifiable(headers),
      bytes: bytes,
      complete: complete,
      acceptsRanges: acceptsRanges,
      totalLength: totalLength,
      contentType: contentType,
      createdAt: now,
      rewrittenPlaylist: rewrittenPlaylist,
    );
    _entriesByKey[key] = entry;
    _entriesByToken[token] = entry;
    return entry;
  }

  void _removeEntry(String key) {
    final old = _entriesByKey.remove(key);
    if (old != null) _entriesByToken.remove(old.token);
  }

  int get _totalBytes =>
      _entriesByKey.values.fold<int>(0, (sum, e) => sum + e.bytes.length);

  @override
  Future<void> cancel(PrecacheSlot slot) async {
    _jobs.remove(slot)?.cancel();
    final keys = _entriesByKey.entries
        .where((e) => e.value.slot == slot)
        .map((e) => e.key)
        .toList();
    for (final k in keys) {
      _removeEntry(k);
    }
  }

  @override
  Future<void> cancelAll() async {
    for (final job in _jobs.values.toList()) {
      job.cancel();
    }
    _jobs.clear();
    _entriesByKey.clear();
    _entriesByToken.clear();
    final srv = _server;
    _server = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
  }

  static int? _parseTotalFromRange(String? header) {
    if (header == null || header.isEmpty) return null;
    final slash = header.lastIndexOf('/');
    if (slash < 0 || slash + 1 >= header.length) return null;
    return int.tryParse(header.substring(slash + 1).trim());
  }

  static ({int start, int? end})? _parseRangeHeader(String? header) {
    if (header == null || !header.startsWith('bytes=')) return null;
    final spec = header.substring(6).split(',').first.trim();
    final dash = spec.indexOf('-');
    if (dash < 0) return null;
    final start = int.tryParse(spec.substring(0, dash).trim());
    if (start == null) return null;
    final endText = spec.substring(dash + 1).trim();
    final end = endText.isEmpty ? null : int.tryParse(endText);
    return (start: start, end: end);
  }

  static String? _firstHlsVariant(String body, Uri base) {
    final rawLine = _rawVariantLine(body);
    return rawLine == null ? null : base.resolve(rawLine).toString();
  }

  static String? _rawVariantLine(String body) {
    var pending = false;
    for (final raw in const LineSplitter().convert(body)) {
      final line = raw.trim();
      if (line.startsWith('#EXT-X-STREAM-INF')) {
        pending = true;
        continue;
      }
      if (pending && line.isNotEmpty && !line.startsWith('#')) {
        return line;
      }
    }
    return null;
  }

  @override
  // ignore: unused_element
  String toString() => 'DartStreamPrecache(entries=${_entriesByKey.length})';
}
