import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart';

import '../playback/hls.dart';
import 'hls_segment_checkpoint.dart';
import 'webvtt_merge.dart';

/// Added to a download's output path for the separate audio tracks it saves
/// beside the video, so the remux can find them again without extra bookkeeping
/// (including after the app restarts mid-way). A number and a language follow:
/// `ep.ts.audio0.hi`, `ep.ts.audio1.ja`. Number 0 is the default track, which
/// the video sometimes carries as well.
const String hlsAudioSuffix = '.audio';

/// The audio tracks saved beside [videoPath], the default one first.
Future<List<File>> hlsAudioFiles(String videoPath) async {
  final prefix = '$videoPath$hlsAudioSuffix';
  int number(File f) =>
      int.tryParse(f.path.substring(prefix.length).split('.').first) ?? 0;
  try {
    return [
      await for (final f in File(videoPath).parent.list())
        if (f is File && f.path.startsWith(prefix) && !f.path.endsWith('.part'))
          f,
    ]..sort((a, b) => number(a).compareTo(number(b)));
  } on FileSystemException {
    return [];
  }
}

Future<void> deleteHlsAudioFiles(String videoPath) async {
  for (final f in await hlsAudioFiles(videoPath)) {
    try {
      await f.delete();
    } on FileSystemException {
      // Already gone.
    }
  }
}

typedef _HlsAudio = ({
  List<({String uri, String lang})> tracks,
  bool embedded,
  bool videoOnly,
});

/// Downloads an HLS (m3u8) stream to a single local file by fetching every
/// segment, decrypting AES-128 if needed, and concatenating into one .mp4.
/// Handles both flavors: plain TS segments (concatenated directly) and fMP4
/// (`#EXT-X-MAP` init segment written first, then the `.m4s` fragments) — libmpv
/// plays either a concatenated TS or a concatenated fragmented-MP4 fine.
///
/// Runs in the Dart isolate (foreground while the app is open) — there's no
/// background_downloader equivalent for segmented HLS. Progress is reported via
/// [onProgress]; [canceled] is polled between segments to abort.
class HlsDownloader {
  HlsDownloader(this._dio, {bool? allAudio})
    : _allAudio = allAudio ?? Platform.isAndroid;

  final Dio _dio;

  /// Only Android can put several audio tracks in one file afterwards.
  final bool _allAudio;

  static const int _concurrency = 4; // parallel segment fetches

  /// Tries per segment. Three, not more: a segment that fails three times with
  /// a growing gap between attempts is not a blip, and a thousand-segment
  /// download shouldn't spend minutes discovering the host is down.
  static const int _segmentAttempts = 3;

  /// Multiplied by the attempt number, so the waits are 400ms then 800ms — a
  /// dropped connection wants a moment, and a rate limiter wants a bit more.
  static const Duration _segmentRetryDelay = Duration(milliseconds: 400);

  /// Returns null on success (file written to [outputPath]). On failure or
  /// cancellation the partial file is removed and a short reason string is
  /// returned — surfaced on the download tile and logged by the manager, so a
  /// failed HLS download is no longer a silent black box.
  Future<String?> download({
    required String url,
    required Map<String, String> headers,
    required String outputPath,
    required String preferredQuality,
    required void Function(double progress) onProgress,
    required bool Function() canceled,
    int? connections,
    Directory? checkpointDirectory,
    void Function(int bytes, bool cached)? onSegmentBytes,
    Future<bool> Function(List<String> urls, bool fragmented)? nativeTransfer,
  }) async {
    // Segment-fetch parallelism for THIS download (clamped); defaults to 4.
    final concurrency = (connections ?? _concurrency).clamp(
      1,
      _concurrency * 4,
    );
    // 1. Resolve a master playlist down to a media (segment) playlist.
    final media = await _resolveMediaPlaylist(url, headers, preferredQuality);
    if (media == null) return 'playlist unreachable';
    final mediaUrl = media.$1;
    final playlist = media.$2;

    // 1b. A master can keep its audio in separate renditions, so the video
    // segments alone are silent. Fetch those first (they are small) into
    // sidecars the remux muxes back in. A master that doesn't ask for any, and
    // any audio that is already inside the video, take none of this.
    final audio = media.$3;
    await deleteHlsAudioFiles(outputPath);
    Future<void> dropAudio() async {
      if (audio != null) await deleteHlsAudioFiles(outputPath);
    }

    final tracks = [...?audio?.tracks.take(_allAudio ? 100 : 1)];
    // Each track's share of the progress bar, the video having the rest.
    final share = _audioShare / (1 + (tracks.length - 1) * _audioShare);
    var audioDone = 0;
    for (final (i, track) in tracks.indexed) {
      final number = audio!.embedded ? i + 1 : i;
      final err = await download(
        url: track.uri,
        headers: headers,
        outputPath: '$outputPath$hlsAudioSuffix$number.${track.lang}',
        preferredQuality: 'best',
        onProgress: (p) => onProgress((audioDone + p) * share),
        canceled: canceled,
        connections: connections,
        onSegmentBytes: onSegmentBytes,
        checkpointDirectory: checkpointDirectory == null
            ? null
            : Directory('${checkpointDirectory.path}/audio$number'),
      );
      if (err == null) {
        audioDone++;
      } else if (canceled()) {
        await dropAudio();
        return err;
      } else if (audio.videoOnly && !audio.embedded && i == 0) {
        // The video cannot play without it: fail honestly rather than save a
        // silent episode.
        return 'audio track failed ($err)';
      }
      // Otherwise it is one more language, or an alternate the video may not
      // need: go on.
    }
    void report(double p) =>
        onProgress(audioDone * share + p * (1 - audioDone * share));

    // 2. Parse segments + (optional) AES-128 key reference.
    final _MediaPlaylist pl;
    try {
      pl = _parseMedia(playlist, mediaUrl);
    } on FormatException catch (error) {
      await dropAudio();
      return error.message;
    }
    if (pl.segments.isEmpty) return 'empty playlist (no segments)';

    // The native iOS path only accepts complete, clear playlists whose
    // concatenation is already playable. Keep the provider-compatible worker
    // for separate renditions, byte ranges, encryption and changing maps.
    if (nativeTransfer != null &&
        audio == null &&
        !canceled() &&
        playlist.contains('#EXT-X-ENDLIST') &&
        !playlist.contains('#EXT-X-KEY:') &&
        !playlist.contains('#EXT-X-BYTERANGE:') &&
        !playlist.contains('#EXT-X-DISCONTINUITY') &&
        RegExp(r'#EXT-X-MAP:').allMatches(playlist).length <= 1 &&
        pl.initRange == null &&
        await nativeTransfer([
          if (pl.initUrl case final init?) init,
          ...pl.segments,
        ], pl.initUrl != null)) {
      onProgress(1);
      return null;
    }
    if (canceled()) return 'canceled';

    final keys = <String, Uint8List>{};
    for (final encryption in [pl.initEncryption, ...pl.encryption].nonNulls) {
      if (keys.containsKey(encryption.url)) continue;
      final key = await _fetchBytes(encryption.url, headers);
      if (key == null || key.length != 16) {
        await dropAudio();
        return 'AES key fetch failed';
      }
      keys[encryption.url] = key;
    }

    // Keep the complete resolved identity, including the query and the
    // decryption key, in the digest. A refreshed signed URL can identify
    // different media, so it is never assumed equivalent.
    final checkpoint = checkpointDirectory == null
        ? null
        : HlsSegmentCheckpoint(checkpointDirectory, [
            mediaUrl,
            playlist,
            pl.initUrl,
            ...pl.segments,
            keys,
          ]);
    Future<Uint8List?> readOrFetch(int index, String uri) async {
      final cached = await checkpoint?.read(index);
      if (cached != null) {
        onSegmentBytes?.call(cached.length, true);
        return cached;
      }
      var bytes = await _fetchBytes(
        uri,
        headers,
        range: index < 0 ? pl.initRange : pl.ranges[index],
      );
      if (bytes == null || bytes.isEmpty || canceled()) return null;
      final encryption = index < 0 ? pl.initEncryption : pl.encryption[index];
      if (encryption != null) {
        if (bytes.length % 16 != 0) return null;
        final iv = encryption.iv;
        if (index < 0 && iv == null) return null;
        bytes = await compute(_decryptSegment, (
          data: bytes,
          key: keys[encryption.url]!,
          iv: iv ?? hlsSeqIv(pl.mediaSequence + index),
        ));
      }
      if (index >= 0 && pl.initUrl == null) bytes = hlsStripToTsSync(bytes);
      if (bytes.isEmpty || canceled()) return null;
      await checkpoint?.write(index, bytes);
      onSegmentBytes?.call(bytes.length, false);
      return bytes;
    }

    final output = File(outputPath);
    await output.parent.create(recursive: true);
    final partial = File('$outputPath.part');
    final file = await partial.open(mode: FileMode.write);
    final total = pl.segments.length;
    var published = false;
    try {
      if (pl.initUrl case final initUrl?) {
        final init = await readOrFetch(-1, initUrl);
        if (init == null) return 'init segment fetch failed';
        await file.writeFrom(init);
      }

      // Each batch can hold at most one segment per connection. Save all
      // successful fetches even when another segment in the same batch fails.
      for (var start = 0; start < total; start += concurrency) {
        if (canceled()) return 'canceled';
        final end = (start + concurrency).clamp(0, total);
        final batch = await Future.wait([
          for (var i = start; i < end; i++) readOrFetch(i, pl.segments[i]),
        ]);
        if (canceled()) return 'canceled';
        for (var i = 0; i < batch.length; i++) {
          final bytes = batch[i];
          if (bytes == null)
            return 'segment ${start + i + 1}/$total unreachable';
          await file.writeFrom(bytes);
          report((start + i + 1) / total);
        }
      }
      await file.flush();
      if (canceled()) return 'canceled';
      await partial.rename(outputPath);
      published = true;
      return null;
    } finally {
      await file.close();
      if (!published) {
        try {
          await partial.delete();
        } on FileSystemException {
          // It may already have been removed.
        }
        await dropAudio();
      }
    }
  }

  // ── Playlist resolution ───────────────────────────────────────────────────

  /// Follow a master playlist to a media playlist, choosing the variant closest
  /// to [preferredQuality] (or the highest for 'best'/unknown). Returns
  /// (mediaUrl, playlistText).
  /// The subtitle renditions [masterUrl] offers, each merged into one WebVTT
  /// document ready to save beside the video.
  ///
  /// Subtitles inside an HLS stream had nowhere to survive a download: the
  /// master's `#EXT-X-MEDIA:TYPE=SUBTITLES` entries were never read, and
  /// [TsRemuxer] cannot put a subtitle track in an MP4 — MediaMuxer refuses
  /// the format, so it logs "unsupported" and drops it. Pulling the rendition
  /// out as a sidecar is what keeps it.
  ///
  /// Best-effort from end to end: a master that is really a media playlist, an
  /// unreachable rendition, or a segment that fails all return what was
  /// gathered so far rather than failing the download. Subtitles are a bonus
  /// on top of a video that already downloaded fine.
  Future<List<({String lang, String label, bool isDefault, String vtt})>>
  fetchSubtitleTracks(
    String masterUrl,
    Map<String, String> headers, {
    bool Function()? canceled,
  }) async {
    final out = <({String lang, String label, bool isDefault, String vtt})>[];
    try {
      final master = await _fetchText(masterUrl, headers);
      if (master == null) return out;
      for (final track in parseHlsSubtitles(master, masterUrl)) {
        if (canceled?.call() ?? false) return out;
        final vtt = await _mergeRendition(track.url, headers, canceled);
        if (vtt == null) continue;
        out.add((
          lang: track.lang,
          label: track.label,
          isDefault: track.isDefault,
          vtt: vtt,
        ));
      }
    } catch (_) {
      // Never surfaced: the video is already downloaded.
    }
    return out;
  }

  /// Download every `.vtt` segment of one rendition and join them.
  ///
  /// Sequential on purpose: a subtitle rendition is a handful of small text
  /// files, and this runs after the video is already on disk, so there is
  /// nothing to be gained by competing with anything for bandwidth.
  Future<String?> _mergeRendition(
    String playlistUrl,
    Map<String, String> headers,
    bool Function()? canceled,
  ) async {
    final text = await _fetchText(playlistUrl, headers);
    if (text == null) return null;
    final segs = <VttSegment>[];
    var start = 0.0;
    for (final entry in _timedSegments(text, playlistUrl)) {
      if (canceled?.call() ?? false) break;
      final body = await _fetchText(entry.url, headers);
      // A missing segment is a gap, not a failure — keep the rest of the
      // track rather than throwing away subtitles that did arrive.
      if (body != null && body.isNotEmpty) {
        segs.add(VttSegment(text: body, startSeconds: start));
      }
      start += entry.seconds;
    }
    if (segs.isEmpty) return null;
    return mergeWebVtt(segs);
  }

  /// Segment urls of a media playlist paired with their `#EXTINF` duration.
  ///
  /// Read here rather than from [_parseMedia] because only this path needs the
  /// durations — they are what place a segment on the media timeline when its
  /// cues turn out to be segment-relative.
  List<({String url, double seconds})> _timedSegments(
    String text,
    String playlistUrl,
  ) {
    final out = <({String url, double seconds})>[];
    var pending = 0.0;
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        pending =
            double.tryParse(line.substring(8).split(',').first.trim()) ?? 0.0;
        continue;
      }
      if (line.startsWith('#')) continue;
      out.add((url: _resolveRef(line, playlistUrl), seconds: pending));
      pending = 0.0;
    }
    return out;
  }

  /// The share of a download's progress bar a single audio track takes.
  static const double _audioShare = 0.08;

  /// (mediaUrl, playlistText, separate audio the master offers for it).
  Future<(String, String, _HlsAudio?)?>
  _resolveMediaPlaylist(
    String url,
    Map<String, String> headers,
    String preferredQuality,
  ) async {
    var current = url;
    _HlsAudio? audio;
    for (var depth = 0; depth < 3; depth++) {
      final text = await _fetchText(current, headers);
      if (text == null) return null;
      final variants = parseHlsMaster(text, current);
      if (variants.isEmpty) return (current, text, audio); // a media playlist
      final picked = _pickVariant(variants, preferredQuality).url;
      audio = hlsAudioForVariant(text, current, picked);
      current = picked;
    }
    return null;
  }

  HlsVariant _pickVariant(List<HlsVariant> variants, String quality) {
    // variants are already sorted highest-first.
    final want = int.tryParse(
      RegExp(r'(\d{3,4})').firstMatch(quality)?.group(1) ?? '',
    );
    if (quality == 'best' || want == null) return variants.first;
    HlsVariant best = variants.first;
    var bestDelta = 1 << 30;
    for (final v in variants) {
      final h =
          int.tryParse(
            RegExp(r'(\d{3,4})').firstMatch(v.quality)?.group(1) ?? '',
          ) ??
          0;
      final d = (h - want).abs();
      if (d < bestDelta) {
        bestDelta = d;
        best = v;
      }
    }
    return best;
  }

  _MediaPlaylist _parseMedia(String text, String mediaUrl) {
    final pl = _MediaPlaylist();
    String? previousUri;
    String? rangeSpec;
    ({int start, int end})? previousRange;
    _HlsEncryption? encryption;
    var expectSegment = false;
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        pl.mediaSequence = int.tryParse(line.split(':').last.trim()) ?? 0;
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final method = hlsAttr(line, 'METHOD')?.toUpperCase() ?? 'NONE';
        final uri = hlsAttr(line, 'URI');
        if (method == 'NONE') {
          encryption = null;
        } else if (method == 'AES-128' && uri != null) {
          final iv = hlsAttr(line, 'IV');
          encryption = (
            url: _resolveRef(uri, mediaUrl),
            iv: iv == null ? null : hlsParseHexIv(iv),
          );
        } else {
          throw const FormatException('Unsupported HLS segment encryption');
        }
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final uri = hlsAttr(line, 'URI');
        if (uri != null) {
          final init = _resolveRef(uri, mediaUrl);
          final range = _parseByteRange(hlsAttr(line, 'BYTERANGE'), 0);
          if (pl.initUrl != null &&
              (pl.initUrl != init || pl.initRange != range)) {
            throw const FormatException('HLS initialization changed');
          }
          pl.initUrl = init;
          pl.initRange = range;
          pl.initEncryption = encryption;
        }
      } else if (line.startsWith('#EXTINF:')) {
        expectSegment = true;
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        rangeSpec = line.substring('#EXT-X-BYTERANGE:'.length);
      } else if (!line.startsWith('#') && expectSegment) {
        final uri = _resolveRef(line, mediaUrl);
        final range = _parseByteRange(
          rangeSpec,
          previousUri == uri && previousRange != null
              ? previousRange.end + 1
              : null,
        );
        pl.segments.add(uri);
        pl.ranges.add(range);
        pl.encryption.add(encryption);
        previousUri = uri;
        previousRange = range;
        rangeSpec = null;
        expectSegment = false;
      }
    }
    return pl;
  }

  ({int start, int end})? _parseByteRange(String? spec, int? implicitStart) {
    if (spec == null) return null;
    final match = RegExp(r'^(\d+)(?:@(\d+))?$').firstMatch(spec.trim());
    final length = int.tryParse(match?.group(1) ?? '');
    final offset = match?.group(2);
    final start = offset == null ? implicitStart : int.tryParse(offset);
    if (length == null || length <= 0 || start == null || start < 0) {
      throw const FormatException('Invalid HLS byte range');
    }
    return (start: start, end: start + length - 1);
  }

  // ── HTTP ──────────────────────────────────────────────────────────────────

  Future<String?> _fetchText(String url, Map<String, String> headers) async {
    try {
      final r = await _dio.getUri<String>(
        Uri.parse(url),
        options: Options(
          responseType: ResponseType.plain,
          headers: headers,
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      return r.statusCode == 200 ? r.data : null;
    } catch (_) {
      return null;
    }
  }

  /// Fetches one segment, trying [_segmentAttempts] times before giving up.
  ///
  /// A single failure here used to end the whole download AND delete the
  /// partial file, so segment 900 of 1000 failing threw away all 900. An
  /// episode is hundreds to thousands of segments; on mobile data one of them
  /// failing once is the normal case, not an edge case. The MP4 path has asked
  /// background_downloader for 5 retries all along — this only brings HLS in
  /// line with it.
  ///
  /// A 4xx is not retried: the segment is gone or forbidden, and asking three
  /// times only makes the failure slower.
  Future<Uint8List?> _fetchBytes(
    String url,
    Map<String, String> headers, {
    ({int start, int end})? range,
  }) async {
    for (var attempt = 1; attempt <= _segmentAttempts; attempt++) {
      try {
        final r = await _dio.getUri<List<int>>(
          Uri.parse(url),
          options: Options(
            responseType: ResponseType.bytes,
            headers: range == null
                ? headers
                : {
                    for (final entry in headers.entries)
                      if (entry.key.toLowerCase() != 'range')
                        entry.key: entry.value,
                    'Range': 'bytes=${range.start}-${range.end}',
                  },
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        final data = r.data;
        if (data != null) {
          if (range == null && r.statusCode == 200) {
            return Uint8List.fromList(data);
          }
          if (range != null &&
              r.statusCode == 206 &&
              data.length == range.end - range.start + 1 &&
              (r.headers.value('content-range') ?? '').startsWith(
                'bytes ${range.start}-${range.end}/',
              )) {
            return Uint8List.fromList(data);
          }
        }
        // Answered, but not with the segment. 4xx won't change on a retry.
        if (r.statusCode != null && r.statusCode! >= 400) return null;
      } catch (_) {
        // Timeout, reset connection, DNS — exactly what a retry is for.
      }
      if (attempt < _segmentAttempts) {
        await Future<void>.delayed(_segmentRetryDelay * attempt);
      }
    }
    return null;
  }

  static String _resolveRef(String ref, String base) {
    if (ref.startsWith('http://') || ref.startsWith('https://')) return ref;
    return Uri.parse(base).resolve(ref).toString();
  }
}

typedef _HlsEncryption = ({String url, Uint8List? iv});

class _MediaPlaylist {
  final List<String> segments = [];
  final List<({int start, int end})?> ranges = [];
  ({int start, int end})? initRange;
  final List<_HlsEncryption?> encryption = [];
  _HlsEncryption? initEncryption;
  int mediaSequence = 0;

  /// fMP4 initialization segment (`#EXT-X-MAP:URI="…"`) — the ftyp+moov header
  /// the `.m4s` fragments lack. Null for plain TS playlists.
  String? initUrl;
}

/// [hlsAesCbcDecrypt] shaped for [compute] — one argument, top-level, so it can
/// cross an isolate boundary.
Uint8List _decryptSegment(({Uint8List data, Uint8List key, Uint8List iv}) m) =>
    hlsAesCbcDecrypt(m.data, m.key, m.iv);

// ── Crypto helpers (top-level so they're unit-testable) ──────────────────────

/// AES-128-CBC decrypt with PKCS7 unpadding (HLS segment encryption). Returns
/// the input unchanged when it isn't block-aligned.
Uint8List hlsAesCbcDecrypt(Uint8List data, Uint8List key, Uint8List iv) {
  if (data.isEmpty || data.length % 16 != 0) return data;
  final cipher = CBCBlockCipher(AESEngine())
    ..init(false, ParametersWithIV<KeyParameter>(KeyParameter(key), iv));
  final out = Uint8List(data.length);
  for (var off = 0; off < data.length; off += 16) {
    cipher.processBlock(data, off, out, off);
  }
  // Strip PKCS7 padding when it's valid (HLS pads each segment).
  final pad = out[out.length - 1];
  if (pad >= 1 && pad <= 16 && pad <= out.length) {
    var valid = true;
    for (var k = out.length - pad; k < out.length; k++) {
      if (out[k] != pad) {
        valid = false;
        break;
      }
    }
    if (valid) return Uint8List.sublistView(out, 0, out.length - pad);
  }
  return out;
}

/// 16-byte big-endian IV from a segment's media-sequence number (the HLS
/// default when no explicit `IV=` is given in the playlist).
Uint8List hlsSeqIv(int seq) {
  final iv = Uint8List(16);
  var v = seq;
  for (var i = 15; i >= 0 && v != 0; i--) {
    iv[i] = v & 0xff;
    v >>= 8;
  }
  return iv;
}

/// Strip a decoy/junk prefix that some anti-scrape CDNs prepend to each TS
/// segment (e.g. a 1×1 PNG + "Service01" marker sitting before the real
/// stream). MPEG-TS is 188-byte packets each starting with sync byte 0x47;
/// find the first offset that is 0x47 AND is 0x47 again one and two packets
/// later — a real packet boundary, not a stray match — and return the bytes
/// from there. A clean segment already starts at a valid boundary, so this
/// returns it UNCHANGED (offset 0); when no aligned sync is found within a
/// small window (non-TS data, or an unusually large prefix) it also returns the
/// input untouched, so it can never corrupt a normal download.
Uint8List hlsStripToTsSync(Uint8List seg) {
  const ts = 188;
  if (seg.length < ts * 3) return seg; // too short to validate — leave alone
  // A real decoy prefix is tiny (tens/hundreds of bytes). Bound the scan so we
  // find it near the start and never match a coincidental 0x47 deep in payload.
  final maxStart = seg.length - ts * 2;
  final scanEnd = maxStart < 4096 ? maxStart : 4096;
  for (var i = 0; i < scanEnd; i++) {
    if (seg[i] == 0x47 && seg[i + ts] == 0x47 && seg[i + ts * 2] == 0x47) {
      return i == 0 ? seg : Uint8List.sublistView(seg, i);
    }
  }
  return seg; // no aligned TS sync near the start — don't touch it
}

/// Parse an `IV=0x...` hex string into 16 bytes; null if malformed.
Uint8List? hlsParseHexIv(String s) {
  var h = s.trim();
  if (h.startsWith('0x') || h.startsWith('0X')) h = h.substring(2);
  if (h.length != 32) return null;
  final out = Uint8List(16);
  for (var i = 0; i < 16; i++) {
    final b = int.tryParse(h.substring(i * 2, i * 2 + 2), radix: 16);
    if (b == null) return null;
    out[i] = b;
  }
  return out;
}

/// First non-comment URI line in an HLS playlist (variant or segment).
String? hlsFirstUriLine(String playlist) {
  var expectUri = false;
  for (final raw in playlist.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final upper = line.toUpperCase();
    if (upper.startsWith('#EXT-X-I-FRAME-STREAM-INF')) continue;
    if (upper.startsWith('#EXT-X-STREAM-INF') || upper.startsWith('#EXTINF')) {
      expectUri = true;
      continue;
    }
    if (line.startsWith('#')) continue;
    if (expectUri) return line;
  }
  // Media playlists sometimes omit a recognizable tag before the first URI.
  for (final raw in playlist.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    return line;
  }
  return null;
}

bool hlsPlaylistIsMaster(String playlist) =>
    playlist.contains('#EXT-X-STREAM-INF');

bool hlsPlaylistIsEncrypted(String playlist) {
  final u = playlist.toUpperCase();
  return u.contains('#EXT-X-KEY:METHOD=AES-128') ||
      u.contains('#EXT-X-KEY:METHOD=SAMPLE-AES');
}

/// Peel a decoy image/junk prefix off a disguised HLS segment (`.jpg` / PNG
/// wrappers used by some CDNs). Scans the fetched prefix for MPEG-TS sync or
/// an ISO-BMFF `ftyp`/`moof` box. Returns null if neither is found.
Uint8List? hlsUnwrapSegment(Uint8List seg, {int scanLimit = 128 * 1024}) {
  if (seg.length < 12) return seg;
  if (seg[0] == 0x47 && _hasTsSync(seg, 188, 0)) return seg;
  if (isoLooksLikeFmp4(seg)) return seg;
  final limit = seg.length < scanLimit ? seg.length : scanLimit;
  const ts = 188;
  final tsEnd = limit - ts * 3;
  for (var i = 1; i <= tsEnd; i++) {
    if (seg[i] == 0x47 &&
        seg[i + ts] == 0x47 &&
        seg[i + ts * 2] == 0x47 &&
        (i + ts * 3 >= seg.length || seg[i + ts * 3] == 0x47)) {
      return Uint8List.sublistView(seg, i);
    }
  }
  for (var i = 4; i + 8 <= limit; i++) {
    final a = seg[i], b = seg[i + 1], c = seg[i + 2], d = seg[i + 3];
    final ftyp = a == 0x66 && b == 0x74 && c == 0x79 && d == 0x70; // ftyp
    final styp = a == 0x73 && b == 0x74 && c == 0x79 && d == 0x70; // styp
    final moof = a == 0x6d && b == 0x6f && c == 0x6f && d == 0x66; // moof
    if (ftyp || styp || moof) {
      return Uint8List.sublistView(seg, i - 4);
    }
  }
  return null;
}

String hlsSegmentMagic(Uint8List data) {
  final n = data.length < 8 ? data.length : 8;
  final hex = data
      .sublist(0, n)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join(' ');
  if (n >= 2 && data[0] == 0xFF && data[1] == 0xD8) return 'jpeg $hex';
  if (n >= 4 && data[0] == 0x89 && data[1] == 0x50) return 'png $hex';
  if (n >= 4 && data[0] == 0x47) return 'ts $hex';
  if (isoLooksLikeFmp4(data)) return 'fmp4 $hex';
  return hex;
}

double? mpegTsFirstPtsSeconds(Uint8List data) {
  final inspect = mpegTsInspect(data);
  return inspect.videoPts ?? inspect.audioPts;
}

class MpegTsInspect {
  const MpegTsInspect({
    this.pcr,
    this.videoPts,
    this.audioPts,
    this.videoPid,
    this.audioPid,
    this.ptsSamples = const [],
  });
  final double? pcr;
  final double? videoPts;
  final double? audioPts;
  final int? videoPid;
  final int? audioPid;
  final List<double> ptsSamples;

  /// Sidecar VTT origin: audio-behind-video skew, then Apple-style PTS/PCR padding.
  double? get epoch {
    if (audioPts != null && videoPts != null) {
      final skew = audioPts! - videoPts!;
      if (skew >= 0.5 && skew <= 60) return audioPts;
    }
    return _inPaddingRange(videoPts) ??
        _inPaddingRange(audioPts) ??
        _inPaddingRange(pcr);
  }

  String get summary {
    String f(double? v) => v == null ? '-' : v.toStringAsFixed(3);
    final skew = (audioPts != null && videoPts != null)
        ? (audioPts! - videoPts!).toStringAsFixed(3)
        : '-';
    return 'pcr=${f(pcr)}s videoPts=${f(videoPts)}s audioPts=${f(audioPts)}s '
        'avSkew=${skew}s vpid=${videoPid ?? '-'} apid=${audioPid ?? '-'}';
  }
}

/// Apple HLS padding is typically 10s (MPEGTS 900000). Tiny PCR/PTS (~0.1–0.5s)
/// is just the first frame, not a caption origin.
double? _inPaddingRange(double? t) {
  if (t == null || t < 8 || t > 30) return null;
  return t;
}

MpegTsInspect mpegTsInspect(Uint8List data) {
  final bytes = data.length >= 188 * 3 ? hlsStripToTsSync(data) : data;
  final packetSize = _tsPacketSize(bytes);
  if (packetSize == null) return const MpegTsInspect();
  final hdr = packetSize == 192 ? 4 : 0;
  var i = 0;
  double? pcr;
  double? paddingPcr;
  double? videoPts;
  double? audioPts;
  int? pmtPid;
  int? videoPid;
  int? audioPid;
  final audioPids = <int>{};
  final videoPids = <int>{};
  final pmtSeen = <int>{};
  final ptsSamples = <double>[];
  while (i + packetSize <= bytes.length) {
    final sync = i + hdr;
    if (bytes[sync] != 0x47) {
      i += 1;
      continue;
    }
    final pusi = (bytes[sync + 1] & 0x40) != 0;
    final pid = ((bytes[sync + 1] & 0x1f) << 8) | bytes[sync + 2];
    final adapt = (bytes[sync + 3] >> 4) & 0x3;
    var payload = sync + 4;
    if (adapt == 2 || adapt == 3) {
      final adaptLen = bytes[sync + 4];
      if (adaptLen > 0 && payload + 1 + adaptLen <= sync + 188) {
        final flags = bytes[sync + 5];
        if ((flags & 0x10) != 0 && sync + 12 <= bytes.length) {
          final parsed = _mpegTsPcr(bytes, sync + 6);
          pcr ??= parsed;
          paddingPcr ??= _inPaddingRange(parsed);
        }
      }
      payload = sync + 5 + adaptLen;
    }
    i += packetSize;
    if (pid == 0x1fff || !pusi || payload >= sync + 188) continue;
    if (pid == 0) {
      pmtPid ??= _patProgramMapPid(bytes, payload, sync + 188);
      continue;
    }
    if (pmtPid != null && pid == pmtPid && !pmtSeen.contains(pid)) {
      pmtSeen.add(pid);
      final pmt = _pmtAvPids(bytes, payload, sync + 188);
      videoPid ??= pmt.video;
      audioPid ??= pmt.audio;
      if (pmt.video != null) videoPids.add(pmt.video!);
      audioPids.addAll(pmt.audios);
      continue;
    }
    if (payload + 14 > sync + 188) continue;
    if (bytes[payload] != 0 ||
        bytes[payload + 1] != 0 ||
        bytes[payload + 2] != 1) {
      continue;
    }
    if ((bytes[payload + 6] & 0xC0) != 0x80) continue;
    final ptsDts = (bytes[payload + 7] >> 6) & 0x3;
    if (ptsDts < 2) continue;
    if (!_mpegTsPtsMarkersOk(bytes, payload + 9)) continue;
    final pts = _mpegTsPts(bytes, payload + 9) / 90000.0;
    if (ptsSamples.length < 8) ptsSamples.add(pts);
    final streamId = bytes[payload + 3];
    final isVideo =
        (streamId >= 0xE0 && streamId <= 0xEF) || videoPids.contains(pid);
    final isAudio =
        (streamId >= 0xC0 && streamId <= 0xDF) ||
        streamId == 0xBD ||
        audioPids.contains(pid);
    if (isVideo) videoPts ??= pts;
    if (isAudio) audioPts ??= pts;
  }
  return MpegTsInspect(
    pcr: paddingPcr ?? pcr,
    videoPts: videoPts,
    audioPts: audioPts,
    videoPid: videoPid,
    audioPid: audioPid,
    ptsSamples: ptsSamples,
  );
}

double? _mpegTsPcr(Uint8List b, int i) {
  if (i + 6 > b.length) return null;
  final base =
      (b[i] << 25) |
      (b[i + 1] << 17) |
      (b[i + 2] << 9) |
      (b[i + 3] << 1) |
      ((b[i + 4] >> 7) & 1);
  return base / 90000.0;
}

bool _mpegTsPtsMarkersOk(Uint8List b, int i) {
  if (i + 5 > b.length) return false;
  final prefix = b[i] & 0xF1;
  if (prefix != 0x21 && prefix != 0x31) return false;
  return (b[i + 2] & 1) == 1 && (b[i + 4] & 1) == 1;
}

int? _patProgramMapPid(Uint8List b, int payload, int end) {
  var o = payload;
  if (o >= end) return null;
  o += 1 + b[o]; // pointer_field
  if (o + 8 > end || b[o] != 0) return null;
  final sectionLen = ((b[o + 1] & 0x0f) << 8) | b[o + 2];
  final sectionEnd = o + 3 + sectionLen - 4; // minus CRC
  o += 8;
  while (o + 4 <= sectionEnd && o + 4 <= end) {
    final prog = (b[o] << 8) | b[o + 1];
    final pid = ((b[o + 2] & 0x1f) << 8) | b[o + 3];
    o += 4;
    if (prog != 0) return pid;
  }
  return null;
}

class _PmtAvPids {
  const _PmtAvPids({this.video, this.audio, this.audios = const {}});
  final int? video;
  final int? audio;
  final Set<int> audios;
}

_PmtAvPids _pmtAvPids(Uint8List b, int payload, int end) {
  var o = payload;
  if (o >= end) return const _PmtAvPids();
  o += 1 + b[o];
  if (o + 12 > end || b[o] != 0x02) return const _PmtAvPids();
  final sectionLen = ((b[o + 1] & 0x0f) << 8) | b[o + 2];
  final sectionEnd = o + 3 + sectionLen - 4;
  final progInfo = ((b[o + 10] & 0x0f) << 8) | b[o + 11];
  o += 12 + progInfo;
  int? video;
  int? audio;
  final audios = <int>{};
  const videoTypes = {0x01, 0x02, 0x10, 0x1B, 0x24, 0x20, 0x27, 0xDB, 0xEA};
  const audioTypes = {0x03, 0x04, 0x0F, 0x11, 0x81, 0x87, 0x06, 0x83, 0x84};
  while (o + 5 <= sectionEnd && o + 5 <= end) {
    final streamType = b[o];
    final epid = ((b[o + 1] & 0x1f) << 8) | b[o + 2];
    final esInfo = ((b[o + 3] & 0x0f) << 8) | b[o + 4];
    o += 5 + esInfo;
    if (video == null && videoTypes.contains(streamType)) video = epid;
    if (audioTypes.contains(streamType)) {
      audio ??= epid;
      audios.add(epid);
    }
  }
  return _PmtAvPids(video: video, audio: audio, audios: audios);
}

int? _tsPacketSize(Uint8List bytes) {
  if (_hasTsSync(bytes, 188, 0)) return 188;
  if (_hasTsSync(bytes, 192, 4)) return 192;
  if (bytes.length >= 188 && bytes[0] == 0x47) return 188;
  final limit = bytes.length < 4096 ? bytes.length : 4096;
  for (var i = 0; i + 564 < limit; i++) {
    if (bytes[i] == 0x47 && bytes[i + 188] == 0x47 && bytes[i + 376] == 0x47) {
      return 188;
    }
  }
  return null;
}

bool _hasTsSync(Uint8List bytes, int packetSize, int header) {
  if (bytes.length < packetSize * 3) return false;
  return bytes[header] == 0x47 &&
      bytes[header + packetSize] == 0x47 &&
      bytes[header + packetSize * 2] == 0x47;
}

int _mpegTsPts(Uint8List bytes, int i) {
  final b0 = bytes[i];
  final b1 = bytes[i + 1];
  final b2 = bytes[i + 2];
  final b3 = bytes[i + 3];
  final b4 = bytes[i + 4];
  return ((b0 & 0x0E) << 29) |
      (b1 << 22) |
      ((b2 & 0xFE) << 14) |
      (b3 << 7) |
      ((b4 & 0xFE) >> 1);
}

bool isoLooksLikeFmp4(Uint8List data) {
  if (data.length < 8) return false;
  final type = String.fromCharCodes(data.sublist(4, 8));
  return type == 'ftyp' ||
      type == 'styp' ||
      type == 'moof' ||
      type == 'moov' ||
      type == 'sidx';
}

String? hlsExtXMapUri(String playlist) {
  for (final raw in playlist.split('\n')) {
    final line = raw.trim();
    if (!line.toUpperCase().startsWith('#EXT-X-MAP:')) continue;
    return hlsAttr(line, 'URI');
  }
  return null;
}

double? hlsExtXStartOffset(String playlist) {
  final m = RegExp(
    r'#EXT-X-START:[^\n]*TIME-OFFSET=(-?[\d.]+)',
    caseSensitive: false,
  ).firstMatch(playlist);
  if (m == null) return null;
  return double.tryParse(m.group(1)!);
}

class HlsMediaSegment {
  const HlsMediaSegment({
    required this.duration,
    required this.uri,
    required this.discontinuity,
  });
  final double duration;
  final String uri;
  final bool discontinuity;
}

/// Media playlist segments in file order (relative URIs left unresolved).
List<HlsMediaSegment> hlsMediaSegments(String playlist, {int max = 32}) {
  final out = <HlsMediaSegment>[];
  var pendingDuration = 0.0;
  var pendingDisc = false;
  var haveDuration = false;
  for (final raw in playlist.split('\n')) {
    if (out.length >= max) break;
    final line = raw.trim();
    if (line.isEmpty) continue;
    final upper = line.toUpperCase();
    if (upper.startsWith('#EXT-X-DISCONTINUITY') &&
        !upper.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE')) {
      pendingDisc = true;
      continue;
    }
    if (upper.startsWith('#EXTINF:')) {
      final comma = line.indexOf(',');
      final spec = comma < 0 ? line.substring(8) : line.substring(8, comma);
      pendingDuration = double.tryParse(spec.trim()) ?? 0;
      haveDuration = true;
      continue;
    }
    if (line.startsWith('#')) continue;
    if (!haveDuration) continue;
    out.add(
      HlsMediaSegment(
        duration: pendingDuration,
        uri: line,
        discontinuity: pendingDisc,
      ),
    );
    pendingDisc = false;
    haveDuration = false;
    pendingDuration = 0;
  }
  return out;
}

/// Leading content before the first discontinuity, when that looks like a bumper.
double? hlsLeadingDiscontinuitySeconds(List<HlsMediaSegment> segments) {
  if (segments.length < 2) return null;
  final idx = segments.indexWhere((s) => s.discontinuity);
  if (idx <= 0) return null;
  var sum = 0.0;
  for (var i = 0; i < idx; i++) {
    sum += segments[i].duration;
  }
  return _inPaddingRange(sum);
}

double? hlsDateRangeDuration(String playlist) {
  final m = RegExp(
    r'#EXT-X-DATERANGE:[^\n]*DURATION=([\d.]+)',
    caseSensitive: false,
  ).firstMatch(playlist);
  if (m == null) return null;
  return _inPaddingRange(double.tryParse(m.group(1)!));
}

String hlsPlaylistPreview(String playlist, {int maxLines = 24}) {
  final lines = playlist
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .take(maxLines);
  final text = lines.join(' | ');
  return text.length <= 700 ? text : '${text.substring(0, 700)}…';
}

/// `#EXT…` tags only (no segment URIs), for compact timing logs.
String hlsPlaylistTagSummary(String playlist, {int max = 40}) {
  final tags = playlist
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.startsWith('#') && !l.toUpperCase().startsWith('#EXTINF'))
      .take(max);
  return tags.join(' | ');
}

final _hlsHexId = RegExp(r'^[a-fA-F0-9]{32}$');

/// Last 32-hex path folder (Kryntal-style encode id), or null.
String? hlsCdnEncodeId(String url) {
  final segs = Uri.tryParse(url)?.pathSegments ?? const <String>[];
  String? last;
  for (final s in segs) {
    if (_hlsHexId.hasMatch(s)) last = s;
  }
  return last;
}

/// Rewrite the encode folder in [url] (last 32-hex segment) to [newEncodeId].
String? hlsCdnSwapEncode(String url, String newEncodeId) {
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  final segs = List<String>.from(uri.pathSegments);
  var idx = -1;
  for (var i = 0; i < segs.length; i++) {
    if (_hlsHexId.hasMatch(segs[i])) idx = i;
  }
  if (idx < 0) return null;
  segs[idx] = newEncodeId;
  return uri.replace(pathSegments: segs).toString();
}

double hlsSumExtinf(String playlist) {
  final segs = hlsMediaSegments(playlist, max: 8192);
  return segs.fold<double>(0, (a, s) => a + s.duration);
}

/// Seconds of [playing] that occur before [other]'s EXTINF pattern.
/// 0 means they start together (any duration gap is at the tail).
double? hlsLeadingExtinfSkew(
  List<double> playing,
  List<double> other, {
  double eps = 0.15,
  int needleLen = 12,
}) {
  if (playing.length < 8 || other.length < 8) return null;

  bool matchAt(List<double> hay, int start, List<double> needle) {
    if (start < 0 || start + needle.length > hay.length) return false;
    for (var i = 0; i < needle.length; i++) {
      if ((hay[start + i] - needle[i]).abs() > eps) return false;
    }
    return true;
  }

  double sumBefore(List<double> list, int start) {
    var s = 0.0;
    for (var i = 0; i < start; i++) {
      s += list[i];
    }
    return s;
  }

  double? uniqueLead({
    required List<double> hay,
    required List<double> needle,
  }) {
    final n = needle.length;
    if (n < 8 || hay.length < n) return null;
    double? found;
    for (var start = 0; start <= hay.length - n; start++) {
      if (!matchAt(hay, start, needle)) continue;
      final lead = sumBefore(hay, start);
      if (found != null && (found - lead).abs() > eps) return null;
      found = lead;
    }
    return found;
  }

  for (final nTry in [needleLen, 8]) {
    final n = nTry < other.length ? nTry : other.length;
    if (n < 8) continue;
    final lead = uniqueLead(hay: playing, needle: other.take(n).toList());
    if (lead != null) return lead;
    final reverse = uniqueLead(hay: other, needle: playing.take(n).toList());
    if (reverse != null && reverse > 0) return -reverse;
  }
  return null;
}

/// Compact playlist timing dump for `[zangetsu-sub-timing]` logs.
String hlsExtinfFingerprint(List<HlsMediaSegment> segs) {
  if (segs.isEmpty) return 'empty';
  final durs = [for (final s in segs) s.duration];
  final total = durs.fold<double>(0, (a, b) => a + b);
  String fmt(Iterable<double> xs) =>
      xs.map((x) => x.toStringAsFixed(3)).join(',');
  final discs = <String>[];
  var t = 0.0;
  var runLen = 1;
  var runAt = 0.0;
  var bestLen = 1;
  var bestDur = durs.first;
  var bestAt = 0.0;
  for (var i = 0; i < segs.length; i++) {
    if (segs[i].discontinuity) {
      discs.add('${t.toStringAsFixed(1)}s#${i}');
    }
    if (i > 0) {
      if ((durs[i] - durs[i - 1]).abs() <= 0.05) {
        runLen++;
        if (runLen > bestLen) {
          bestLen = runLen;
          bestDur = durs[i];
          bestAt = runAt;
        }
      } else {
        runLen = 1;
        runAt = t;
      }
    }
    t += durs[i];
  }
  final head = fmt(durs.take(16));
  final tail = fmt(durs.skip(durs.length > 16 ? durs.length - 16 : 0));
  final repeat = bestLen >= 4
      ? ' repeat=${bestLen}x${bestDur.toStringAsFixed(3)}@${bestAt.toStringAsFixed(1)}s'
      : '';
  return 'n=${segs.length} dur=${total.toStringAsFixed(3)} '
      'head=[$head] tail=[$tail] '
      'disc=${discs.isEmpty ? "none" : discs.join(",")}'
      '$repeat';
}

/// Highest-resolution variant, preferring [preferBasename] when present.
String? hlsPreferredVariantUri(
  String master,
  String masterUrl, {
  String? preferBasename,
}) {
  final uris = hlsVariantUrisOrdered(
    master,
    masterUrl,
    preferBasename: preferBasename,
  );
  return uris.isEmpty ? null : uris.first;
}

/// Variant URLs from a master: matching basename first, then high→low res.
List<String> hlsVariantUrisOrdered(
  String master,
  String masterUrl, {
  String? preferBasename,
}) {
  final variants = parseHlsMaster(master, masterUrl);
  final out = <String>[];
  if (preferBasename != null && preferBasename.isNotEmpty) {
    for (final v in variants) {
      if (Uri.parse(v.url).pathSegments.last == preferBasename) {
        out.add(v.url);
        break;
      }
    }
  }
  for (final v in variants) {
    if (!out.contains(v.url)) out.add(v.url);
  }
  if (out.isEmpty) {
    final first = hlsFirstUriLine(master);
    if (first != null) out.add(Uri.parse(masterUrl).resolve(first).toString());
  }
  return out;
}

/// Presentation start of an fMP4 init+fragment, in seconds (`tfdt / mdhd`).
double? fmp4BaseMediaTimeSeconds(Uint8List init, [Uint8List? fragment]) {
  var timescale = isoMdhdTimescale(init);
  var tfdt = isoTfdt(init);
  if (fragment != null) {
    timescale ??= isoMdhdTimescale(fragment);
    tfdt ??= isoTfdt(fragment);
  }
  if (timescale == null || timescale <= 0 || tfdt == null) return null;
  return tfdt / timescale;
}

int? isoMdhdTimescale(Uint8List data) {
  int? scale;
  _isoWalk(data, 0, data.length, (type, start, end) {
    if (type != 'mdhd' || scale != null || start + 16 > end) return;
    final version = data[start];
    if (version == 1) {
      if (start + 32 > end) return;
      scale = _isoU32(data, start + 20);
    } else {
      scale = _isoU32(data, start + 12);
    }
  });
  return scale;
}

int? isoTfdt(Uint8List data) {
  int? value;
  _isoWalk(data, 0, data.length, (type, start, end) {
    if (type != 'tfdt' || value != null || start + 8 > end) return;
    final version = data[start];
    if (version == 1) {
      if (start + 12 > end) return;
      value = _isoU64(data, start + 4);
    } else {
      value = _isoU32(data, start + 4);
    }
  });
  return value;
}

void _isoWalk(
  Uint8List data,
  int start,
  int end,
  void Function(String type, int payloadStart, int payloadEnd) visit,
) {
  var i = start;
  while (i + 8 <= end) {
    var size = _isoU32(data, i);
    final type = String.fromCharCodes(data.sublist(i + 4, i + 8));
    var header = 8;
    if (size == 1) {
      if (i + 16 > end) return;
      size = _isoU64(data, i + 8);
      header = 16;
    } else if (size == 0) {
      size = end - i;
    }
    if (size < header || i + size > end) return;
    final payloadStart = i + header;
    final payloadEnd = i + size;
    visit(type, payloadStart, payloadEnd);
    const containers = {
      'moov',
      'trak',
      'mdia',
      'minf',
      'stbl',
      'moof',
      'traf',
      'mvex',
      'edts',
    };
    if (containers.contains(type)) {
      _isoWalk(data, payloadStart, payloadEnd, visit);
    }
    i += size;
  }
}

int _isoU32(Uint8List b, int i) =>
    (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];

int _isoU64(Uint8List b, int i) {
  final hi = _isoU32(b, i);
  final lo = _isoU32(b, i + 4);
  return (hi << 32) | lo;
}
