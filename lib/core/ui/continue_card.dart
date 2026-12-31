import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../aniyomi/aniyomi_image_provider.dart';
import '../mihon/mihon_image_provider.dart';
import '../poster_source/custom_poster_prefs.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import 'image_fade.dart';
import 'poster_palette.dart';

/// Poster-derived colours used across [ContinueCard]'s scrim, pill, and subtitle.
@immutable
class ContinueCardColors {
  const ContinueCardColors({
    required this.scrimColor,
    required this.pillBackground,
    required this.pillForeground,
    required this.subtitleColor,
  });

  final Color scrimColor;
  final Color pillBackground;
  final Color pillForeground;
  final Color subtitleColor;
}

/// Derives a dark bottom scrim tint, solid soft pastel pill fill with crisp
/// dark text, and light pastel subtitle colour from [dominant].
///
/// Falls back to dark obsidian and neutral pastel tones when [dominant] is null
/// or nearly achromatic.
ContinueCardColors continueCardColorsFor(Color? dominant) {
  if (dominant == null) {
    return const ContinueCardColors(
      scrimColor: AppColors.defaultBg,
      pillBackground: Color(0xFFE6E8F0),
      pillForeground: Color(0xFF101116),
      subtitleColor: Color(0xC7FFFFFF),
    );
  }
  final hsl = HSLColor.fromColor(dominant);
  if (hsl.saturation < 0.06) {
    return const ContinueCardColors(
      scrimColor: AppColors.defaultBg,
      pillBackground: Color(0xFFE6E8F0),
      pillForeground: Color(0xFF101116),
      subtitleColor: Color(0xC7FFFFFF),
    );
  }
  final scrimAccent = hsl
      .withSaturation(hsl.saturation.clamp(0.25, 0.75))
      .withLightness(0.18)
      .toColor();
  final scrimColor = Color.lerp(AppColors.defaultBg, scrimAccent, 0.55)!;
  final pillBackground = hsl
      .withSaturation(hsl.saturation.clamp(0.45, 0.80))
      .withLightness(0.84)
      .toColor();
  final pillForeground = hsl
      .withSaturation(hsl.saturation.clamp(0.30, 0.65))
      .withLightness(0.11)
      .toColor();
  final subtitleColor = hsl
      .withSaturation(hsl.saturation.clamp(0.35, 0.78))
      .withLightness(0.76)
      .toColor();
  return ContinueCardColors(
    scrimColor: scrimColor,
    pillBackground: pillBackground,
    pillForeground: pillForeground,
    subtitleColor: subtitleColor,
  );
}

/// Formats remaining time for the top-left pill badge; returns null when
/// [duration] is null/non-positive or no time remains.
String? formatContinueRemaining(
  AppLocalizations l10n, {
  Duration? position,
  Duration? duration,
}) {
  if (duration == null || duration <= Duration.zero) return null;
  final clampedPos = position == null || position < Duration.zero
      ? Duration.zero
      : (position > duration ? duration : position);
  final remaining = duration - clampedPos;
  if (remaining <= Duration.zero) return null;
  final totalMinutes = remaining.inMinutes > 0 ? remaining.inMinutes : 1;
  final hours = totalMinutes ~/ 60;
  final minutes = totalMinutes % 60;
  if (hours > 0 && minutes > 0) {
    return l10n.remainingHoursMinutesLeft(hours, minutes);
  }
  if (hours > 0) {
    return l10n.remainingHoursLeft(hours);
  }
  return l10n.remainingMinutesLeft(totalMinutes);
}

String _formatEpisodeNumber(double episodeNumber) {
  return episodeNumber == episodeNumber.roundToDouble()
      ? '${episodeNumber.toInt()}'
      : '$episodeNumber';
}

/// Resolves the single-line episode subtitle, preferring an explicit [subtitle]
/// and otherwise formatting optional [seasonNumber], [episodeNumber], and
/// [episodeTitle] with localized fallbacks.
String? formatContinueSubtitle(
  AppLocalizations l10n, {
  String? subtitle,
  int? seasonNumber,
  double? episodeNumber,
  String? episodeTitle,
}) {
  final custom = subtitle?.trim();
  if (custom != null && custom.isNotEmpty) return custom;
  final epTitle = episodeTitle?.trim();
  final hasEpTitle = epTitle != null && epTitle.isNotEmpty;
  if (seasonNumber != null && episodeNumber != null) {
    final se = l10n.continueSeasonEpisode(
      seasonNumber,
      _formatEpisodeNumber(episodeNumber),
    );
    final tail = hasEpTitle
        ? epTitle
        : l10n.episodeLabel(episodeNumber.toInt());
    return '$se · $tail';
  }
  if (episodeNumber != null) {
    if (hasEpTitle) {
      return '${l10n.nextUpEpisodePrefix(_formatEpisodeNumber(episodeNumber))} · $epTitle';
    }
    return l10n.episodeLabel(episodeNumber.toInt());
  }
  return hasEpTitle ? epTitle : null;
}

/// Landscape (16:9) "Continue Watching" card — clear episode artwork on top,
/// poster-tinted bottom scrim with extra-bold title + pastel subtitle, top-left
/// remaining-time pill, and an inset Material You progress pill.
///
/// No [BackdropFilter]. Image decoded at display size via [memCacheWidth].
class ContinueCard extends StatefulWidget {
  const ContinueCard({
    super.key,
    required this.title,
    this.imageUrl,
    this.fallbackImageUrl,
    this.headers,
    required this.progress,
    this.position,
    this.duration,
    this.subtitle,
    this.seasonNumber,
    this.episodeNumber,
    this.episodeTitle,
    this.paletteLoader,
    this.onTap,
    this.onLongPress,
    this.cellWidth = 140,
  });

  final String title;
  final String? imageUrl;

  /// Original episode thumbnail / cover. When [imageUrl] is a custom poster
  /// that fails to load, the card retries this once, inside the same image
  /// slot — no flicker, no layout change.
  final String? fallbackImageUrl;
  final Map<String, String>? headers;

  /// Playback progress in [0, 1].
  final double progress;
  final Duration? position;
  final Duration? duration;

  final String? subtitle;
  final int? seasonNumber;
  final double? episodeNumber;
  final String? episodeTitle;

  /// Optional override for poster palette extraction, primarily for tests.
  final Future<Color?> Function(String url, Map<String, String>? headers)?
  paletteLoader;

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double cellWidth;

  static const _badgeFontSize = 10.0;
  static const _titleFontSize = 14.5;
  static const _subtitleFontSize = 11.5;

  /// Height for a one-line badge, title and subtitle at the system text size.
  static double minimumHeight(TextScaler scaler) =>
      (36 +
              scaler.scale(_badgeFontSize) * 1.1 +
              (scaler.scale(_titleFontSize) + scaler.scale(_subtitleFontSize)) *
                  1.15)
          .ceilToDouble();

  @override
  State<ContinueCard> createState() => _ContinueCardState();

  /// Clears the synchronous poster-colour cache; exposed for widget tests.
  @visibleForTesting
  static void clearPaletteCache() => PosterPaletteCache._colors.clear();
}

/// Shared by poster cards and Continue Watching, including in-flight work.
abstract final class PosterPaletteCache {
  static const int _maxEntries = 200;
  static final _colors = <String, Color>{};
  static final _pending = <String, Future<Color?>>{};

  static Color? lookup(String url) {
    final color = _colors.remove(url);
    if (color != null) _colors[url] = color;
    return color;
  }

  static Future<Color?> load(String url, Map<String, String>? headers) {
    final cached = lookup(url);
    if (cached != null) return Future.value(cached);
    return _pending.putIfAbsent(url, () async {
      try {
        final color = await extractAdaptiveColor(url, headers);
        if (color != null) {
          if (_colors.length >= _maxEntries) _colors.remove(_colors.keys.first);
          _colors[url] = color;
        }
        return color;
      } finally {
        _pending.remove(url);
      }
    });
  }
}

class _ContinueCardState extends State<ContinueCard> {
  bool _pressed = false;
  bool _customArtFailed = false;
  String? _paletteUrl;
  Color? _extractedColor;

  bool get _usingCustom =>
      !_customArtFailed &&
      widget.fallbackImageUrl != null &&
      widget.fallbackImageUrl != widget.imageUrl;

  String? get _resolvedArtUrl => _usingCustom
      ? widget.imageUrl
      : (widget.fallbackImageUrl ?? widget.imageUrl);

  @override
  void initState() {
    super.initState();
    CustomPosterPrefs.revision.addListener(_refresh);
    _syncInitialPalette();
  }

  @override
  void didUpdateWidget(ContinueCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.fallbackImageUrl != widget.fallbackImageUrl ||
        oldWidget.paletteLoader != widget.paletteLoader) {
      if (oldWidget.imageUrl != widget.imageUrl ||
          oldWidget.fallbackImageUrl != widget.fallbackImageUrl) {
        _customArtFailed = false;
      }
      _paletteUrl = null;
      _extractedColor = null;
      _syncInitialPalette();
    }
  }

  @override
  void dispose() {
    CustomPosterPrefs.revision.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      _customArtFailed = false;
      _paletteUrl = null;
      _extractedColor = null;
      _syncInitialPalette();
    });
  }

  void _syncInitialPalette() {
    final url = _resolvedArtUrl;
    if (url == null || url.isEmpty) return;
    if (widget.paletteLoader == null) {
      final cached = PosterPaletteCache.lookup(url);
      if (cached != null) {
        _paletteUrl = url;
        _extractedColor = cached;
      }
      return;
    }
    _paletteUrl = url;
    unawaited(_loadPalette(url, headers: _usingCustom ? null : widget.headers));
  }

  void _schedulePaletteExtraction(String url, {required bool usingCustom}) {
    if (widget.paletteLoader != null || _paletteUrl == url) return;
    _paletteUrl = url;
    final cached = PosterPaletteCache.lookup(url);
    if (cached != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _resolvedArtUrl != url) return;
        if (_extractedColor != cached) {
          setState(() => _extractedColor = cached);
        }
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _resolvedArtUrl != url) return;
      unawaited(
        _loadPalette(url, headers: usingCustom ? null : widget.headers),
      );
    });
  }

  Future<void> _loadPalette(String url, {Map<String, String>? headers}) async {
    final loader = widget.paletteLoader ?? PosterPaletteCache.load;
    final color = await loader(url, headers);
    if (!mounted || _resolvedArtUrl != url) return;
    if (color != _extractedColor) {
      setState(() => _extractedColor = color);
    }
  }

  void _handleTapDown(TapDownDetails _) => setState(() => _pressed = true);
  void _handleTapUp(TapUpDetails _) => setState(() => _pressed = false);
  void _handleTapCancel() => setState(() => _pressed = false);

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final memW = (widget.cellWidth * dpr).round();
    final p = widget.progress.clamp(0.0, 1.0);
    final usingCustom = _usingCustom;
    final hideLabels = usingCustom && CustomPosterPrefs.hideLabelsOnCustom;
    final artUrl = _resolvedArtUrl;
    final colors = continueCardColorsFor(_extractedColor);
    final l10n = context.l10n;
    final remainingText = formatContinueRemaining(
      l10n,
      position: widget.position,
      duration: widget.duration,
    );
    final subtitleText = formatContinueSubtitle(
      l10n,
      subtitle: widget.subtitle,
      seasonNumber: widget.seasonNumber,
      episodeNumber: widget.episodeNumber,
      episodeTitle: widget.episodeTitle,
    );
    Widget artwork(String url, [Set<String> failedUrls = const {}]) {
      final fallbackUrl =
          widget.fallbackImageUrl != null &&
              widget.fallbackImageUrl != url &&
              !failedUrls.contains(widget.fallbackImageUrl)
          ? widget.fallbackImageUrl
          : null;
      return CachedNetworkImage(
        imageUrl: url,
        httpHeaders: url == widget.fallbackImageUrl ? widget.headers : null,
        memCacheWidth: memW,
        fit: BoxFit.cover,
        fadeInDuration: const Duration(milliseconds: 180),
        imageBuilder: (context, provider) {
          _schedulePaletteExtraction(url, usingCustom: usingCustom);
          return Image(image: provider, fit: BoxFit.cover);
        },
        placeholder: (context, url) => ColoredBox(color: AppColors.surface2),
        errorWidget: (context, url, err) {
          final failed = {...failedUrls, url};
          if (fallbackUrl != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !_customArtFailed) {
                setState(() {
                  _customArtFailed = true;
                  _paletteUrl = null;
                  _extractedColor = null;
                  _syncInitialPalette();
                });
              }
            });
            return artwork(fallbackUrl, failed);
          }
          return ColoredBox(color: AppColors.surface2);
        },
      );
    }

    return RepaintBoundary(
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onTapDown: _handleTapDown,
        onTapUp: _handleTapUp,
        onTapCancel: _handleTapCancel,
        child: AnimatedScale(
          scale: _pressed ? 0.97 : 1.0,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // ── Landscape art (fills the 16:9 cell) ─────────────────────
                if (artUrl == null || artUrl.isEmpty)
                  ColoredBox(color: AppColors.surface2)
                else if (!usingCustom &&
                    (widget.headers?['x-ani-src'] != null ||
                        widget.headers?['x-mihon-src'] != null))
                  // Cloudflare-walled Aniyomi/Mihon image — load via the source's
                  // native client instead of CachedNetworkImage.
                  Image(
                    image: ResizeImage(
                      widget.headers?['x-ani-src'] != null
                          ? AniyomiImage(
                              int.parse(widget.headers!['x-ani-src']!),
                              artUrl,
                            )
                          : MihonImage(
                              int.parse(widget.headers!['x-mihon-src']!),
                              artUrl,
                            ),
                      width: memW,
                    ),
                    fit: BoxFit.cover,
                    frameBuilder: (context, child, frame, sync) {
                      if (frame != null || sync) {
                        _schedulePaletteExtraction(artUrl, usingCustom: false);
                      }
                      return imageFadeIn(context, child, frame, sync);
                    },
                    errorBuilder: (context, err, st) =>
                        ColoredBox(color: AppColors.surface2),
                  )
                else
                  artwork(artUrl),

                // Custom artwork often carries its own text. Hide our labels
                // (and the scrim/pill) so nothing overlaps the art.
                if (!hideLabels) ...[
                  // ── Bottom ~40% poster-tinted scrim; top ~60% stays clear ─
                  DecoratedBox(
                    key: const ValueKey('continueCardScrim'),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          colors.scrimColor.withValues(alpha: 0.96),
                          colors.scrimColor.withValues(alpha: 0.62),
                          colors.scrimColor.withValues(alpha: 0.0),
                        ],
                        stops: const [0.0, 0.22, 0.40],
                      ),
                    ),
                  ),

                  // ── Top-left solid pastel pill badge ─────────────────────
                  if (remainingText != null && remainingText.isNotEmpty)
                    Positioned(
                      top: 8,
                      left: 8,
                      right: 8,
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: Container(
                          key: const ValueKey('continueCardPill'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: colors.pillBackground,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            remainingText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            softWrap: false,
                            style: TextStyle(
                              fontFamily: AppText.fontFamily,
                              fontFamilyFallback: AppText.fontFamilyFallback,
                              fontSize: ContinueCard._badgeFontSize,
                              height: 1.1,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.1,
                              color: colors.pillForeground,
                            ),
                          ),
                        ),
                      ),
                    ),

                  // ── Extra-bold title + pastel subtitle above progress bar ─
                  Positioned(
                    left: 10,
                    right: 10,
                    bottom: 13,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          key: const ValueKey('continueCardTitle'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.body.copyWith(
                            color: Colors.white,
                            fontSize: ContinueCard._titleFontSize,
                            height: 1.15,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.15,
                          ),
                        ),
                        if (subtitleText != null &&
                            subtitleText.isNotEmpty) ...[
                          const SizedBox(height: 1.5),
                          Text(
                            subtitleText,
                            key: const ValueKey('continueCardSubtitle'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.caption.copyWith(
                              color: colors.subtitleColor,
                              fontSize: ContinueCard._subtitleFontSize,
                              height: 1.15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                // ── Inset floating rounded progress bar (Material You) ─────
                // Zangetsu's buildAppTheme() reserves colorScheme.primary for
                // white text and wires Material You / the active theme accent
                // into AppColors.accent (and colorScheme.secondary).
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 4,
                  height: 3,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(
                          key: const ValueKey('continueCardProgressTrack'),
                          color: Colors.white.withValues(alpha: 0.22),
                        ),
                        FractionallySizedBox(
                          alignment: AlignmentDirectional.centerStart,
                          widthFactor: p,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: ColoredBox(
                              key: const ValueKey('continueCardProgressFill'),
                              color: AppColors.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Flat fill for a [ContinueReadingCard], from its cover's colour: dark and
/// quiet enough for white text whatever the cover is.
Color readingCardColorFor(Color? cover) {
  if (cover == null) return AppColors.surface2;
  final hsl = HSLColor.fromColor(cover);
  return hsl
      .withSaturation(hsl.saturation.clamp(0.0, 0.42))
      .withLightness(0.25)
      .toColor();
}

/// Compact "Continue Reading" pill — the cover in a circle beside the title,
/// chapter and how far in you are, on one flat colour taken from the cover.
/// Deliberately NOT the landscape [ContinueCard]: smaller, horizontal, and
/// legible for long novel/manga titles. Sized to fill its [ContentRow] cell.
class ContinueReadingCard extends StatefulWidget {
  const ContinueReadingCard({
    super.key,
    required this.title,
    this.imageUrl,
    this.headers,
    required this.progress,
    this.subtitle,
    this.onTap,
    this.onLongPress,
  });

  final String title;
  final String? imageUrl;
  final Map<String, String>? headers;

  /// Read progress in [0, 1].
  final double progress;

  final String? subtitle;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  State<ContinueReadingCard> createState() => _ContinueReadingCardState();
}

class _ContinueReadingCardState extends State<ContinueReadingCard> {
  /// A circle keeps only part of a tall cover; faces sit above its middle.
  static const _coverFocus = Alignment(0, -0.4);

  bool _pressed = false;
  Color? _coverColor;

  @override
  void initState() {
    super.initState();
    _loadColor();
  }

  @override
  void didUpdateWidget(ContinueReadingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl == widget.imageUrl) return;
    _coverColor = null;
    _loadColor();
  }

  Future<void> _loadColor() async {
    final url = widget.imageUrl;
    if (url == null || url.isEmpty) return;
    // Already known: set it before the first frame, so nothing flickers.
    _coverColor = PosterPaletteCache.lookup(url);
    if (_coverColor != null) return;
    final color = await PosterPaletteCache.load(url, widget.headers);
    if (!mounted || widget.imageUrl != url || color == null) return;
    setState(() => _coverColor = color);
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final memW = (52 * dpr).round();
    final percent = (widget.progress.clamp(0.0, 1.0) * 100).round();
    final sub = [
      if (widget.subtitle case final s? when s.isNotEmpty) s,
      if (percent > 0) '$percent%',
    ].join(' · ');

    return RepaintBoundary(
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        child: AnimatedScale(
          scale: _pressed ? 0.97 : 1.0,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            decoration: BoxDecoration(
              color: readingCardColorFor(_coverColor),
              borderRadius: BorderRadius.circular(999),
            ),
            padding: const EdgeInsetsDirectional.only(start: 8, end: 18),
            child: Row(
              children: [
                ClipOval(
                  child: SizedBox.square(dimension: 52, child: _cover(memW)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  // The card is a fixed height; bigger text than this spills.
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.2,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.body.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                            height: 1.2,
                          ),
                        ),
                        if (sub.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.caption.copyWith(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 12,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _cover(int memW) {
    final url = widget.imageUrl;
    if (url == null || url.isEmpty) {
      return ColoredBox(color: AppColors.surface);
    }
    if (widget.headers?['x-ani-src'] != null ||
        widget.headers?['x-mihon-src'] != null) {
      return Image(
        image: ResizeImage(
          widget.headers?['x-ani-src'] != null
              ? AniyomiImage(int.parse(widget.headers!['x-ani-src']!), url)
              : MihonImage(int.parse(widget.headers!['x-mihon-src']!), url),
          width: memW,
        ),
        fit: BoxFit.cover,
        alignment: _coverFocus,
        frameBuilder: imageFadeIn,
        errorBuilder: (_, _, _) => ColoredBox(color: AppColors.surface),
      );
    }
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: widget.headers,
      memCacheWidth: memW,
      fit: BoxFit.cover,
      alignment: _coverFocus,
      fadeInDuration: const Duration(milliseconds: 180),
      placeholder: (_, _) => ColoredBox(color: AppColors.surface),
      errorWidget: (_, _, _) => ColoredBox(color: AppColors.surface),
    );
  }
}
