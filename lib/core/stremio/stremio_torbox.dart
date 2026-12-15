import 'package:zangetsu_source_bridge/stremio.dart';

import '../debrid/torbox_instant_service.dart';
import '../debrid/torbox_prefs.dart';
import 'stremio_link_session.dart';

TorboxStream? stremioTorboxStream(StremioLinkChoice choice) {
  final stream = choice.stream;
  final hash = stream.infoHash;
  if (stream.kind != StremioStreamKind.torrent || hash == null) return null;
  final videoId = choice.ref.videoId;
  final suffix = videoId != null && videoId.startsWith('${choice.ref.itemId}:')
      ? videoId.substring(choice.ref.itemId.length + 1).split(':')
      : const <String>[];
  return (
    hash: hash,
    fileIndex: stream.fileIndex,
    filenameHint: stream.fileName,
    season: suffix.length == 2 ? int.tryParse(suffix.first) : null,
    episode: suffix.isNotEmpty ? int.tryParse(suffix.last) : null,
  );
}

final _resolution = RegExp(r'\b(4k|2160p|1080p|720p|480p)\b');
final _size = RegExp(r'\b(\d+(?:[.,]\d+)?)\s*(gib|gb|mib|mb)\b');
final _dolbyVision = RegExp(r'\b(?:dolby[ ._-]*vision|dovi|dv)\b');
final _hdr = RegExp(r'\bhdr(?:10\+?)?\b');
final _codecs = {
  'hevc': RegExp(r'\b(?:hevc|[xh][ ._-]?265)\b'),
  'avc': RegExp(r'\b(?:avc|[xh][ ._-]?264)\b'),
  'av1': RegExp(r'\bav1\b'),
};

typedef _StreamRank = ({
  StremioLinkChoice choice,
  int original,
  bool cached,
  int preference,
  int quality,
  int? size,
});

int _quality(String text) {
  var quality = 0;
  for (final match in _resolution.allMatches(text)) {
    final value = match[0]!;
    final height = value == '4k'
        ? 2160
        : int.parse(value.substring(0, value.length - 1));
    if (height > quality) quality = height;
  }
  return quality;
}

int? _streamSize(StremioStream stream, String text) {
  final reported = stream.videoSize;
  if (reported != null && reported > 0) return reported;
  final match = _size.firstMatch(text);
  if (match == null) return null;
  final amount = double.tryParse(match[1]!.replaceAll(',', '.'));
  final bytes = switch (match[2]) {
    'gib' => 1073741824,
    'gb' => 1000000000,
    'mib' => 1048576,
    _ => 1000000,
  };
  final size = (amount ?? 0) * bytes;
  return size.isFinite && size > 0 ? size.round() : null;
}

bool _allowsRange(String filter, bool present) => switch (filter) {
  'exclude' => !present,
  'only' => present,
  _ => true,
};

int _compareSize(int? left, int? right, {required bool descending}) {
  if (left == null) return right == null ? 0 : 1;
  if (right == null) return -1;
  return descending ? right.compareTo(left) : left.compareTo(right);
}

/// Orders playable choices from one addon. Callers apply P2P availability and
/// platform constraints before ranking so hidden torrents never consume a slot.
List<StremioLinkChoice> rankTorboxStreams(
  Iterable<StremioLinkChoice> choices,
  TorboxStreamFilters filters, {
  required bool Function(StremioLinkChoice) isCached,
}) {
  final ranked = <_StreamRank>[];
  final minimum = _quality(filters.minQuality);
  final codec = _codecs[filters.codecFilter];

  for (final choice in choices) {
    final stream = choice.stream;
    final title = '${stream.name ?? ''} ${stream.description ?? ''}'
        .toLowerCase()
        .replaceAll('_', ' ');
    final quality = _quality(title);
    final dolbyVision = _dolbyVision.hasMatch(title);
    final hdr = _hdr.hasMatch(title);
    if (quality < minimum ||
        !_allowsRange(filters.dolbyVisionFilter, dolbyVision) ||
        !_allowsRange(filters.hdrFilter, hdr) ||
        (codec != null && !codec.hasMatch(title))) {
      continue;
    }
    ranked.add((
      choice: choice,
      original: ranked.length,
      cached: isCached(choice),
      preference:
          (filters.dolbyVisionFilter == 'prefer' && dolbyVision ? 1 : 0) +
          (filters.hdrFilter == 'prefer' && hdr ? 1 : 0),
      quality: quality,
      size: _streamSize(stream, title),
    ));
  }
  ranked.sort((left, right) {
    if (left.cached != right.cached) return left.cached ? -1 : 1;
    final preference = right.preference.compareTo(left.preference);
    if (preference != 0) return preference;
    final order = switch (filters.streamSortMode) {
      'quality' => right.quality.compareTo(left.quality),
      'size_desc' => _compareSize(left.size, right.size, descending: true),
      'size_asc' => _compareSize(left.size, right.size, descending: false),
      _ => 0,
    };
    return order == 0 ? left.original.compareTo(right.original) : order;
  });

  final limit = filters.maxResults;
  return (limit == 0 ? ranked : ranked.take(limit))
      .map((entry) => entry.choice)
      .toList();
}
