import '../models/video_source.dart';

/// Parsed and normalized stream entry produced by a Nuvio JS scraper.
class NuvioParsedStream {
  const NuvioParsedStream({
    required this.name,
    required this.title,
    required this.url,
    required this.quality,
    required this.headers,
    required this.container,
    required this.subtitles,
    required this.scraperName,
    required this.scraperUid,
  });

  final String name;
  final String title;
  final String url;
  final String? quality;
  final Map<String, String>? headers;
  final SourceContainer container;
  final List<Subtitle> subtitles;
  final String? scraperName;
  final String? scraperUid;

  VideoSource toVideoSource() {
    final displayTitle = _buildDisplayLabel(
      scraperName: scraperName,
      name: name,
      title: title,
    );
    return VideoSource(
      url: url,
      quality: quality,
      label: displayTitle,
      container: container,
      headers: headers,
      subtitles: subtitles,
    );
  }

  static String? _buildDisplayLabel({
    required String? scraperName,
    required String name,
    required String title,
  }) {
    final parts = <String>[];
    final cleanScraper = scraperName?.trim() ?? '';
    final cleanName = name.trim();
    final cleanTitle = title.trim();

    if (cleanScraper.isNotEmpty) parts.add(cleanScraper);
    if (cleanName.isNotEmpty &&
        cleanName.toLowerCase() != cleanScraper.toLowerCase()) {
      parts.add(cleanName);
    }
    if (cleanTitle.isNotEmpty &&
        cleanTitle.toLowerCase() != cleanName.toLowerCase() &&
        cleanTitle.toLowerCase() != cleanScraper.toLowerCase()) {
      parts.add(cleanTitle);
    }
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }
}

/// Validates and converts raw Nuvio stream maps into [NuvioParsedStream] / [VideoSource].
abstract final class NuvioStreamParser {
  static List<NuvioParsedStream> parse(
    List<Map<String, dynamic>> rawStreams, {
    String? scraperName,
    String? scraperUid,
  }) {
    final out = <NuvioParsedStream>[];
    final seen = <String>{};

    for (final raw in rawStreams) {
      final rawUrl = _optStr(raw['url'] ?? raw['file'] ?? raw['src']);
      if (rawUrl == null || !isValidStreamUrl(rawUrl)) continue;

      final headers = normalizeHeaders(raw['headers']);
      final dedupKey = '$rawUrl|${_headerSignature(headers)}';
      if (!seen.add(dedupKey)) continue;

      final name = _optStr(raw['name']) ?? _optStr(raw['provider']) ?? '';
      final title = _optStr(raw['title']) ?? '';
      final quality = normalizeQuality(
        raw['quality'],
        title: title,
        name: name,
      );
      final container = detectContainer(
        rawUrl,
        hint: _optStr(raw['type'] ?? raw['format'] ?? raw['mimeType']),
      );
      final subtitles = _parseSubtitles(raw['subtitles']);

      out.add(
        NuvioParsedStream(
          name: name,
          title: title,
          url: rawUrl,
          quality: quality,
          headers: headers,
          container: container,
          subtitles: subtitles,
          scraperName: scraperName,
          scraperUid: scraperUid,
        ),
      );
    }
    return out;
  }

  static List<VideoSource> toVideoSources(
    List<Map<String, dynamic>> rawStreams, {
    String? scraperName,
    String? scraperUid,
  }) => parse(
    rawStreams,
    scraperName: scraperName,
    scraperUid: scraperUid,
  ).map((e) => e.toVideoSource()).toList();

  /// Accepts well-formed `http`/`https` URLs with a non-empty host.
  static bool isValidStreamUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.host.isEmpty) return false;
    return true;
  }

  static Map<String, String>? normalizeHeaders(dynamic raw) {
    if (raw is! Map) return null;
    final out = <String, String>{};
    raw.forEach((key, value) {
      if (key == null || value == null) return;
      final k = key.toString().trim();
      final v = value.toString().trim();
      if (k.isNotEmpty && v.isNotEmpty) {
        out[k] = v;
      }
    });
    return out.isEmpty ? null : out;
  }

  static String? normalizeQuality(
    dynamic raw, {
    String title = '',
    String name = '',
  }) {
    final direct = _optStr(raw);
    if (direct != null) return direct;
    final match = RegExp(
      r'\b(2160p|1080p|720p|480p|360p|4K|UHD|HD|CAM|TS)\b',
      caseSensitive: false,
    ).firstMatch('$name $title');
    if (match == null) return null;
    final token = match.group(1)!;
    return token.toLowerCase() == '4k' ? '4K' : token;
  }

  static SourceContainer detectContainer(String url, {String? hint}) {
    final h = (hint ?? '').toLowerCase();
    if (h.contains('hls') || h.contains('m3u8')) return SourceContainer.hls;
    if (h.contains('mp4') || h.contains('mkv') || h.contains('webm')) {
      return SourceContainer.mp4;
    }

    final uri = Uri.tryParse(url);
    final path = (uri?.path ?? url).toLowerCase();
    final lowerUrl = url.toLowerCase();
    if (path.endsWith('.m3u8') || lowerUrl.contains('.m3u8?')) {
      return SourceContainer.hls;
    }
    if (path.endsWith('.mp4') ||
        path.endsWith('.mkv') ||
        path.endsWith('.webm') ||
        lowerUrl.contains('.mp4?') ||
        lowerUrl.contains('.mkv?')) {
      return SourceContainer.mp4;
    }
    return SourceContainer.unknown;
  }

  static List<Subtitle> _parseSubtitles(dynamic raw) {
    if (raw is! List) return const [];
    final out = <Subtitle>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final url = _optStr(m['url'] ?? m['file'] ?? m['src']);
      if (url == null || !isValidStreamUrl(url)) continue;
      out.add(
        Subtitle(
          url: url,
          lang: _optStr(m['lang'] ?? m['language']) ?? 'und',
          label: _optStr(m['label'] ?? m['name']),
        ),
      );
    }
    return out;
  }

  static String _headerSignature(Map<String, String>? headers) {
    if (headers == null || headers.isEmpty) return '';
    final keys = headers.keys.toList()..sort();
    return keys.map((k) => '$k=${headers[k]}').join('&');
  }

  static String? _optStr(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }
}
