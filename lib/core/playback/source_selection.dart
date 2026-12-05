import '../models/video_source.dart';

/// Parses a quality label like `'1080p'` into a comparable int (height in px).
/// Unknown/empty → -1 so it sorts last.
int qualityRank(String? quality) {
  if (quality == null) return -1;
  final m = RegExp(r'(\d{3,4})').firstMatch(quality);
  if (m == null) return -1;
  return int.tryParse(m.group(1)!) ?? -1;
}

/// Returns [sources] sorted by quality high→low; unknown qualities last.
/// Stable for equal ranks (preserves input order).
List<VideoSource> sortByQuality(List<VideoSource> sources) {
  final indexed = sources.asMap().entries.toList();
  indexed.sort((a, b) {
    final r = qualityRank(
      b.value.quality,
    ).compareTo(qualityRank(a.value.quality));
    return r != 0 ? r : a.key.compareTo(b.key);
  });
  return indexed.map((e) => e.value).toList();
}

/// Distinct [AudioKind]s present in [sources], in first-seen order.
List<AudioKind> availableKinds(List<VideoSource> sources) {
  final seen = <AudioKind>[];
  for (final s in sources) {
    if (!seen.contains(s.kind)) seen.add(s.kind);
  }
  return seen;
}

/// Only the sources matching [kind].
List<VideoSource> sourcesForKind(List<VideoSource> sources, AudioKind kind) =>
    sources.where((s) => s.kind == kind).toList();

/// Approximate vertical resolution (px) named by a quality label. Handles the
/// 4K/2K/FHD shorthand as well as bare numbers. Null when the label names no
/// resolution at all — 'auto', 'highest', or a bare server name like
/// 'Doodstream'.
int? resolutionPx(String? label) {
  if (label == null) return null;
  final l = label.toLowerCase();
  if (l.contains('2160') || l.contains('4k') || l.contains('uhd')) return 2160;
  if (l.contains('1440') || l.contains('2k')) return 1440;
  if (l.contains('1080') || l.contains('fhd')) return 1080;
  if (l.contains('720')) return 720;
  if (l.contains('480')) return 480;
  if (l.contains('360')) return 360;
  if (l.contains('240')) return 240;
  final m = RegExp(r'(\d{3,4})').firstMatch(l);
  return m != null ? int.tryParse(m.group(1)!) : null;
}

/// Best default source: highest quality of [prefer]; if none of that kind,
/// highest quality overall. Null only when [sources] is empty.
///
/// [preferQuality] is the user's saved resolution preference. When it names a
/// real resolution the source closest to it wins, so a provider that ships one
/// stream per quality honours the preference by STARTING on the right stream.
/// Switching streams once playback is already running would be a different
/// file — different server, audio and subtitles — which is never what a
/// quality preference means.
VideoSource? pickDefault(
  List<VideoSource> sources, {
  AudioKind prefer = AudioKind.sub,
  String? preferQuality,
}) {
  if (sources.isEmpty) return null;
  final preferred = sortByQuality(sourcesForKind(sources, prefer));
  final pool = preferred.isNotEmpty ? preferred : sortByQuality(sources);

  final want = resolutionPx(preferQuality);
  if (want != null) {
    VideoSource? best;
    var bestDiff = 1 << 30;
    for (final s in pool) {
      final px = resolutionPx(s.quality);
      if (px == null) continue;
      final d = (px - want).abs();
      // Pool is sorted high->low, so a strict < keeps the HIGHER one on a tie.
      if (d < bestDiff) {
        bestDiff = d;
        best = s;
      }
    }
    if (best != null) return best;
  }
  // 'auto'/'highest', or nothing carried a resolution: the existing default.
  return pool.first;
}

/// Gives late CloudStream links a short chance to include the user's preferred
/// quality before [pickDefault] chooses an initial stream. This happens before
/// playback starts, so it never switches servers (and their audio/subtitles)
/// underneath the viewer. If the preference doesn't arrive within [maxWait],
/// the available links are returned and the saved preference remains intact.
Future<List<VideoSource>> waitForPreferredQuality({
  required List<VideoSource> initial,
  required String preferredQuality,
  required AudioKind preferredKind,
  required Future<({List<VideoSource> sources, bool done})> Function() poll,
  bool Function()? isStillCurrent,
  Duration maxWait = const Duration(seconds: 2),
  Duration pollInterval = const Duration(milliseconds: 250),
}) async {
  if (initial.isEmpty ||
      preferredQuality == 'auto' ||
      maxWait <= Duration.zero) {
    return initial;
  }

  final target = resolutionPx(preferredQuality);
  var collected = List<VideoSource>.of(initial);
  final seen = initial.map((source) => source.url).toSet();
  final timer = Stopwatch()..start();

  bool preferredQualityAvailable() {
    if (preferredQuality == 'highest') return false;
    if (target == null) return true;
    final inPreferredKind = preferredKind == AudioKind.unknown
        ? collected
        : sourcesForKind(collected, preferredKind);
    if (preferredKind != AudioKind.unknown && inPreferredKind.isEmpty) {
      return false;
    }
    return inPreferredKind.any(
      (source) => resolutionPx(source.quality) == target,
    );
  }

  while (timer.elapsed < maxWait) {
    if (isStillCurrent != null && !isStillCurrent()) return collected;
    if (preferredQualityAvailable()) return collected;
    final remaining = maxWait - timer.elapsed;
    late final ({List<VideoSource> sources, bool done}) result;
    try {
      result = await poll().timeout(
        remaining,
        onTimeout: () => (sources: const <VideoSource>[], done: true),
      );
    } catch (_) {
      return collected;
    }
    for (final source in result.sources) {
      if (seen.add(source.url)) collected.add(source);
    }
    if (preferredQualityAvailable() || result.done) return collected;

    final pause = maxWait - timer.elapsed;
    if (pause <= Duration.zero) break;
    await Future<void>.delayed(pollInterval < pause ? pollInterval : pause);
  }
  return collected;
}

final RegExp _qualityNoiseRe = RegExp(
  r'(?:\b(?:2160|1440|1080|720|480|360|240)p\b|\b(?:4k|uhd|fhd|hd|sd|hdr10?|dv|hevc|x264|x265|h\.?264|h\.?265|av1|web-?dl|webrip|bluray|bdrip|hdrip|remux)\b|\b\d+(?:\.\d+)?\s*(?:gb|mb|gib|mib)\b)',
  caseSensitive: false,
);
final RegExp _emptyBracketsRe = RegExp(r'\[\s*\]|\(\s*\)');
final RegExp _audioTagRe = RegExp(
  r'(?:\[\s*(?:sub|dub|raw)\s*\]|\(\s*(?:sub|dub|raw)\s*\))',
  caseSensitive: false,
);
final RegExp _separatorsRe = RegExp(r'[\s·|–—]+');

/// Normalizes a server/provider label by stripping transient resolution,
/// codec, and file-size tokens while keeping mirror index and audio tag.
String normalizeServerName(String? raw) {
  if (raw == null) return '';
  var s = raw.trim().toLowerCase();
  if (s.isEmpty) return '';
  s = s.replaceAll(_qualityNoiseRe, ' ');
  s = s.replaceAll(_emptyBracketsRe, ' ');
  s = s.replaceAll(_separatorsRe, ' ').trim();
  s = s.replaceAll(RegExp(r'^[-:,\s]+|[-:,\s]+$'), '').trim();
  return s;
}

String _stripAudioTag(String normalized) =>
    normalized.replaceAll(_audioTagRe, ' ').replaceAll(_separatorsRe, ' ').trim();

/// True when [candidate] matches [serverName] directly or after normalization
/// (falling back to audio-tag-stripped equality when cuts align).
bool matchesNormalizedServer(
  String? candidate,
  String? serverName, {
  AudioKind? candidateKind,
  AudioKind? wantedKind,
}) {
  final cleanTarget = serverName?.trim().toLowerCase() ?? '';
  final cleanCand = candidate?.trim().toLowerCase() ?? '';
  if (cleanTarget.isEmpty || cleanCand.isEmpty) return false;
  if (cleanCand == cleanTarget) return true;
  final normTarget = normalizeServerName(cleanTarget);
  final normCand = normalizeServerName(cleanCand);
  if (normTarget.isEmpty || normCand.isEmpty) return false;
  if (normCand == normTarget) return true;
  final baseTarget = _stripAudioTag(normTarget);
  final baseCand = _stripAudioTag(normCand);
  if (baseTarget.isNotEmpty && baseCand == baseTarget) {
    if (wantedKind == null ||
        wantedKind == AudioKind.unknown ||
        candidateKind == null ||
        candidateKind == AudioKind.unknown ||
        candidateKind == wantedKind) {
      return true;
    }
  }
  return false;
}

/// Awaits a lookup other callers may share. A failure counts as "no links",
/// so the caller resolves fresh instead of inheriting someone else's error.
Future<List<VideoSource>> awaitOrEmpty(Future<List<VideoSource>> lookup) async {
  try {
    return await lookup;
  } catch (_) {
    return const [];
  }
}
