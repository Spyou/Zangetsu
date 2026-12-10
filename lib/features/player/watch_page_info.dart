import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/episode_title.dart';
import '../detail/cubit/detail_cubit.dart' show seasonOf;

/// Immutable display data for the portrait watch page header: the episode
/// title (UI clamps to two lines), the series/season/episode line, and the
/// synopsis (null = hide the description section, never delay playback for).
class WatchPageHeader {
  const WatchPageHeader({
    required this.title,
    required this.subtitle,
    required this.description,
  });

  final String title;
  final String subtitle;
  final String? description;
}

/// Builds the header from the current episode plus the show context the route
/// already carries. Pure so title fallbacks are unit-testable.
///
/// Movies (no episode number) get no episode label — just the title.
/// [showDescription] is the detail snapshot: used only when the episode itself
/// carries no synopsis, and never fetched here (playback never waits for it).
WatchPageHeader resolveWatchPageHeader({
  required Episode episode,
  String? showTitle,
  String? showDescription,
  bool isMovie = false,
}) {
  final n = episodeNumberInt(episode);
  final show = (showTitle ?? '').trim();
  if (isMovie) {
    final movieTitle = show.isNotEmpty
        ? show
        : (episodeDisplayTitle(episode, number: n) ?? 'Movie');
    return WatchPageHeader(
      title: movieTitle,
      subtitle: '',
      description: (episode.description?.trim().isNotEmpty ?? false)
          ? episode.description!.trim()
          : (showDescription ?? '').trim().isEmpty
          ? null
          : (showDescription ?? '').trim(),
    );
  }
  final title =
      episodeDisplayTitle(episode, number: n) ??
      (n != null ? 'Episode $n' : (show.isNotEmpty ? show : 'Episode'));
  final String subtitle;
  if (n == null) {
    subtitle = show;
  } else {
    final label = episode.season != null ? 'S${episode.season} E$n' : 'E$n';
    subtitle = show.isEmpty ? label : '$show · $label';
  }
  final raw = (episode.description?.trim().isNotEmpty ?? false)
      ? episode.description!.trim()
      : (showDescription ?? '').trim();
  return WatchPageHeader(
    title: title,
    subtitle: subtitle,
    description: raw.isEmpty ? null : raw,
  );
}

/// `mm:ss`, or `h:mm:ss` past the hour. Time labels on the watch page.
String formatWatchTime(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  final h = d.inHours;
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

/// One row of the inline episode list. [index] is the real episode index —
/// identity survives any filtering or reordering upstream. [numberLabel] is
/// the normal "EP 1" tag; [thumb] the episode art with the show cover behind.
class WatchPageEpisode {
  const WatchPageEpisode({
    required this.index,
    required this.heading,
    required this.label,
    required this.thumb,
    required this.current,
    this.watched = false,
    this.number,
    this.unavailableReason,
    this.meta = '',
    this.synopsis = '',
  });
  final int index;

  /// Detail-screen heading: "1. The Fall", or "Episode 1" when nameless.
  final String heading;
  final String label;
  final String thumb;
  final bool current;
  final bool watched;

  /// The episode number for jump-to-episode. Null when the source gives none.
  final num? number;

  /// Why this row can never play (unreleased, …). Null = tappable.
  final String? unavailableReason;

  /// Runtime · air date, or the unavailable reason. Detail-screen wording.
  final String meta;

  /// Per-episode synopsis for the row's second line. Empty = hide it.
  final String synopsis;
}

/// Display rows for the inline episode list, in player order — the full list,
/// detail-screen style. The playing row is marked so it can glow and the
/// list can open on it.
List<WatchPageEpisode> watchPageEpisodes({
  required List<Episode> episodes,
  required int currentIndex,
  String? coverFallback,
  int? season,
  bool isMovie = false,
  String? showTitle,
  bool Function(Episode)? isWatched,
}) {
  String artOf(Episode ep) {
    final t = (ep.thumbnail ?? '').trim();
    if (t.isNotEmpty) return t;
    return (coverFallback ?? '').trim();
  }

  String metaOf(Episode ep) {
    final reason = (ep.unavailable ?? '').trim();
    if (reason.isNotEmpty) return reason;
    return [
      if (ep.runtimeMinutes != null) '${ep.runtimeMinutes} min',
      if (ep.date != null && ep.date!.trim().isNotEmpty) ep.date!.trim(),
    ].join('  ·  ');
  }

  final singleMovie = isMovie && episodes.length == 1;
  final movieTitle = (showTitle ?? '').trim();
  String heading(Episode ep) => singleMovie
      ? (movieTitle.isNotEmpty
            ? movieTitle
            : (episodeDisplayTitle(ep, number: episodeNumberInt(ep)) ??
                  'Movie'))
      : _headingOf(ep);
  return [
    for (var i = 0; i < episodes.length; i++)
      if (season == null || (seasonOf(episodes[i]) ?? 1) == season)
        WatchPageEpisode(
          index: i,
          heading: heading(episodes[i]),
          label: singleMovie
              ? heading(episodes[i])
              : episodeDisplayTitle(
                      episodes[i],
                      number: episodeNumberInt(episodes[i]),
                    ) ??
                    (episodeNumberInt(episodes[i]) != null
                        ? 'Episode ${episodeNumberInt(episodes[i])}'
                        : episodes[i].title),
          thumb: artOf(episodes[i]),
          current: i == currentIndex,
          watched: isWatched?.call(episodes[i]) ?? false,
          number: singleMovie ? null : episodeNumberInt(episodes[i]),
          unavailableReason: episodes[i].unavailable,
          meta: metaOf(episodes[i]),
          synopsis: (episodes[i].description ?? '').trim(),
        ),
  ];
}

/// "1. The Fall" like the detail list; "Episode 1" when the source gave no
/// real name.
String _headingOf(Episode ep) {
  final n = episodeNumberInt(ep);
  final title =
      episodeDisplayTitle(ep, number: n) ?? (n != null ? 'Episode $n' : null);
  if (title == null || title.isEmpty) return ep.title;
  if (n == null) return title;
  if (title == 'Episode $n') return title;
  return '$n. $title';
}

/// Edge-matched mood colors (including upper/lower vertical contour halves) for
/// full-bleed landscape ambient mode.
typedef AmbientEdgeColors = ({
  Color left,
  Color right,
  Color top,
  Color bottom,
  Color leftTop,
  Color leftBottom,
  Color rightTop,
  Color rightBottom,
});

const int kLandscapeDeadbandDelta = 10;
const int kLandscapeSceneCutDelta = 36;
const double kLandscapeEmaFactor = 0.35;
const Duration kLandscapeAmbientFadeDuration = Duration(milliseconds: 750);
const Duration kLandscapeAmbientSceneCutFadeDuration = Duration(
  milliseconds: 480,
);

Color _boostMoodColor(int avgR, int avgG, int avgB) {
  final l = (avgR + avgG + avgB) ~/ 3;
  int boost(int v) => (l + (v - l) * 1.5).round() + 22;
  return Color.fromARGB(
    255,
    boost(avgR).clamp(0, 255),
    boost(avgG).clamp(0, 255),
    boost(avgB).clamp(0, 255),
  );
}

/// Natural-to-slightly-muted cinema tone for landscape ambient bars: keeps
/// natural hue (`0.96x` saturation) and softly compresses bright/neon peaks.
Color cinemaMoodColor(int avgR, int avgG, int avgB) {
  final l = (avgR + avgG + avgB) / 3.0;
  var r = (l + (avgR - l) * 0.96).clamp(0.0, 255.0) + 6.0;
  var g = (l + (avgG - l) * 0.96).clamp(0.0, 255.0) + 6.0;
  var b = (l + (avgB - l) * 0.96).clamp(0.0, 255.0) + 6.0;
  final peak = r > g ? (r > b ? r : b) : (g > b ? g : b);
  if (peak > 195.0) {
    final scale = (195.0 + (peak - 195.0) * 0.25) / peak;
    r *= scale;
    g *= scale;
    b *= scale;
  }
  final mean = (r + g + b) / 3.0;
  if (mean > 150.0) {
    final scale = (150.0 + (mean - 150.0) * 0.35) / mean;
    r *= scale;
    g *= scale;
    b *= scale;
  }
  return Color.fromARGB(
    255,
    r.round().clamp(0, 255),
    g.round().clamp(0, 255),
    b.round().clamp(0, 255),
  );
}

Color _sampleRegionMoodColor(
  ByteData bytes,
  int width,
  int xStart,
  int xEnd,
  int yStart,
  int yEnd, {
  bool cinemaTone = false,
}) {
  var r = 0, g = 0, b = 0, n = 0;
  for (var y = yStart; y < yEnd; y++) {
    final rowOffset = y * width;
    for (var x = xStart; x < xEnd; x++) {
      final offset = (rowOffset + x) * 4;
      if (bytes.getUint8(offset + 3) < 128) continue;
      r += bytes.getUint8(offset);
      g += bytes.getUint8(offset + 1);
      b += bytes.getUint8(offset + 2);
      n++;
    }
  }
  if (n == 0) return const Color(0xFF000000);
  final ar = r ~/ n;
  final ag = g ~/ n;
  final ab = b ~/ n;
  return cinemaTone ? cinemaMoodColor(ar, ag, ab) : _boostMoodColor(ar, ag, ab);
}

/// The backdrop's mood colors: the frame's average pushed warm and lifted,
/// with a deeper twin for the wash's lower half (like the reference, which
/// glows bright up top and melts into black below). Pure and unit-testable;
/// decoding stays with the caller.
({Color top, Color bottom}) ambientGlowColor(
  ByteData bytes,
  int width,
  int height,
) {
  const black = Color(0xFF000000);
  if (width <= 0 || height <= 0 || bytes.lengthInBytes < width * height * 4) {
    return (top: black, bottom: black);
  }
  final top = _sampleRegionMoodColor(bytes, width, 0, width, 0, height);
  if (top == black) {
    // Distinguish all-transparent input from dark opaque frames just like before.
    var hasOpaque = false;
    for (var i = 0; i < width * height; i++) {
      if (bytes.getUint8(i * 4 + 3) >= 128) {
        hasOpaque = true;
        break;
      }
    }
    if (!hasOpaque) return (top: black, bottom: black);
  }
  final tr = (top.r * 255).round();
  final tg = (top.g * 255).round();
  final tb = (top.b * 255).round();
  return (
    top: top,
    bottom: Color.fromARGB(
      255,
      (tr * 0.55).round(),
      (tg * 0.55).round(),
      (tb * 0.55).round(),
    ),
  );
}

/// Samples the outermost ~20% left, right, top, and bottom border strips (plus
/// upper/lower vertical halves on left and right) so pillarbox and letterbox
/// bars stay naturally distinct and cinema-toned.
AmbientEdgeColors ambientEdgeGlowColor(
  ByteData bytes,
  int width,
  int height,
) {
  const black = Color(0xFF000000);
  if (width <= 0 || height <= 0 || bytes.lengthInBytes < width * height * 4) {
    return (
      left: black,
      right: black,
      top: black,
      bottom: black,
      leftTop: black,
      leftBottom: black,
      rightTop: black,
      rightBottom: black,
    );
  }
  final stripW = (width * 0.20).round().clamp(1, width);
  final stripH = (height * 0.20).round().clamp(1, height);
  final topEndY = height > 1 ? height ~/ 2 : height;
  final bottomStartY = height > 1 ? height ~/ 2 : 0;
  return (
    left: _sampleRegionMoodColor(bytes, width, 0, stripW, 0, height, cinemaTone: true),
    right: _sampleRegionMoodColor(bytes, width, width - stripW, width, 0, height, cinemaTone: true),
    top: _sampleRegionMoodColor(bytes, width, 0, width, 0, stripH, cinemaTone: true),
    bottom: _sampleRegionMoodColor(bytes, width, 0, width, height - stripH, height, cinemaTone: true),
    leftTop: _sampleRegionMoodColor(bytes, width, 0, stripW, 0, topEndY, cinemaTone: true),
    leftBottom: _sampleRegionMoodColor(bytes, width, 0, stripW, bottomStartY, height, cinemaTone: true),
    rightTop: _sampleRegionMoodColor(bytes, width, width - stripW, width, 0, topEndY, cinemaTone: true),
    rightBottom: _sampleRegionMoodColor(bytes, width, width - stripW, width, bottomStartY, height, cinemaTone: true),
  );
}

/// Average RGB channel luminance (0..255) used to skip near-black frames.
int ambientLuminance(Color c) =>
    ((c.r * 255).round() + (c.g * 255).round() + (c.b * 255).round()) ~/ 3;

/// Average luminance (0..255) across all four sampled edge zones.
int ambientEdgeLuminance(AmbientEdgeColors c) =>
    (ambientLuminance(c.left) +
        ambientLuminance(c.right) +
        ambientLuminance(c.top) +
        ambientLuminance(c.bottom)) ~/
    4;

/// Gently smooths rapid micro-flicker across landscape ambient updates.
AmbientEdgeColors smoothAmbientEdgeColors(
  AmbientEdgeColors previous,
  AmbientEdgeColors target, {
  double factor = kLandscapeEmaFactor,
}) {
  final t = factor.clamp(0.0, 1.0);
  return (
    left: Color.lerp(previous.left, target.left, t) ?? target.left,
    right: Color.lerp(previous.right, target.right, t) ?? target.right,
    top: Color.lerp(previous.top, target.top, t) ?? target.top,
    bottom: Color.lerp(previous.bottom, target.bottom, t) ?? target.bottom,
    leftTop: Color.lerp(previous.leftTop, target.leftTop, t) ?? target.leftTop,
    leftBottom:
        Color.lerp(previous.leftBottom, target.leftBottom, t) ??
        target.leftBottom,
    rightTop:
        Color.lerp(previous.rightTop, target.rightTop, t) ?? target.rightTop,
    rightBottom:
        Color.lerp(previous.rightBottom, target.rightBottom, t) ??
        target.rightBottom,
  );
}

/// Maximum per-channel RGB difference (0..255) across all edge zones.
int maxAmbientEdgeDelta(AmbientEdgeColors a, AmbientEdgeColors b) {
  int colorDelta(Color c1, Color c2) {
    final dr = ((c1.r - c2.r) * 255).abs().round();
    final dg = ((c1.g - c2.g) * 255).abs().round();
    final db = ((c1.b - c2.b) * 255).abs().round();
    return dr > dg ? (dr > db ? dr : db) : (dg > db ? dg : db);
  }

  return [
    colorDelta(a.left, b.left),
    colorDelta(a.right, b.right),
    colorDelta(a.top, b.top),
    colorDelta(a.bottom, b.bottom),
    colorDelta(a.leftTop, b.leftTop),
    colorDelta(a.leftBottom, b.leftBottom),
    colorDelta(a.rightTop, b.rightTop),
    colorDelta(a.rightBottom, b.rightBottom),
  ].reduce((x, y) => x > y ? x : y);
}

/// Applies deadband (<10 ignored), EMA smoothing (10..35 over 750ms), or fast
/// scene-cut snap (>=36 over 480ms) relative to [currentTarget].
({AmbientEdgeColors colors, Duration duration})? resolveAmbientEdgeTransition(
  AmbientEdgeColors currentTarget,
  AmbientEdgeColors sampled, {
  required bool ready,
  bool forced = false,
}) {
  if (!ready || forced) {
    return (colors: sampled, duration: kLandscapeAmbientSceneCutFadeDuration);
  }
  final delta = maxAmbientEdgeDelta(currentTarget, sampled);
  if (delta < kLandscapeDeadbandDelta) return null;
  if (delta >= kLandscapeSceneCutDelta) {
    return (colors: sampled, duration: kLandscapeAmbientSceneCutFadeDuration);
  }
  return (
    colors: smoothAmbientEdgeColors(
      currentTarget,
      sampled,
      factor: kLandscapeEmaFactor,
    ),
    duration: kLandscapeAmbientFadeDuration,
  );
}

Future<({ByteData data, int width, int height})?> _decodeAmbientRgba(
  Uint8List bytes,
) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 64);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final w = img.width;
    final h = img.height;
    img.dispose();
    if (data == null) return null;
    return (data: data, width: w, height: h);
  } catch (_) {
    return null;
  }
}

/// Decodes a grabbed frame at thumbnail width and returns its ambient mood
/// colors, or `null` when decoding fails.
Future<({Color top, Color bottom})?> decodeAmbientGlowColor(
  Uint8List bytes,
) async {
  final rgba = await _decodeAmbientRgba(bytes);
  if (rgba == null) return null;
  return ambientGlowColor(rgba.data, rgba.width, rgba.height);
}

/// Decodes a grabbed frame at thumbnail width and returns four edge-matched
/// landscape ambient colors, or `null` when decoding fails.
Future<AmbientEdgeColors?> decodeAmbientEdgeGlowColor(
  Uint8List bytes,
) async {
  final rgba = await _decodeAmbientRgba(bytes);
  if (rgba == null) return null;
  return ambientEdgeGlowColor(rgba.data, rgba.width, rgba.height);
}
