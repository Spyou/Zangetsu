import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../poster_source/custom_poster_prefs.dart';
import 'image_fade.dart';
import '../aniyomi/aniyomi_image_provider.dart';
import '../mihon/mihon_image_provider.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// Landscape (16:9) "Continue Watching" card — the episode thumbnail with the
/// title + episode label overlaid bottom-left on a scrim, and a resume progress
/// bar pinned to the base. Used only in the home Continue Watching row.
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
    this.subtitle,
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

  final String? subtitle;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double cellWidth;

  @override
  State<ContinueCard> createState() => _ContinueCardState();
}

class _ContinueCardState extends State<ContinueCard> {
  bool _pressed = false;
  bool _customArtFailed = false;

  @override
  void initState() {
    super.initState();
    CustomPosterPrefs.revision.addListener(_refresh);
  }

  @override
  void dispose() {
    CustomPosterPrefs.revision.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() => _customArtFailed = false);
  }

  void _handleTapDown(TapDownDetails _) => setState(() => _pressed = true);
  void _handleTapUp(TapUpDetails _) => setState(() => _pressed = false);
  void _handleTapCancel() => setState(() => _pressed = false);

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final memW = (widget.cellWidth * dpr).round();
    final p = widget.progress.clamp(0.0, 1.0);
    final usingCustom =
        !_customArtFailed &&
        widget.fallbackImageUrl != null &&
        widget.fallbackImageUrl != widget.imageUrl;
    final hideLabels = usingCustom && CustomPosterPrefs.hideLabelsOnCustom;
    final artUrl = usingCustom
        ? widget.imageUrl
        : (widget.fallbackImageUrl ?? widget.imageUrl);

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
        placeholder: (context, url) => ColoredBox(color: AppColors.surface2),
        errorWidget: (context, url, err) {
          final failed = {...failedUrls, url};
          if (fallbackUrl != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !_customArtFailed) {
                setState(() => _customArtFailed = true);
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
                    frameBuilder: imageFadeIn,
                    errorBuilder: (context, err, st) =>
                        ColoredBox(color: AppColors.surface2),
                  )
                else
                  artwork(artUrl),

                // Custom artwork often carries its own text. Hide our labels
                // (and the scrim behind them) so nothing overlaps the art.
                if (!hideLabels) ...[
                  // ── Bottom scrim so the title/episode stay legible ────────
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.center,
                        colors: [Color(0xD9000000), Color(0x00000000)],
                      ),
                    ),
                  ),

                  // ── Title + episode label, bottom-left (above the bar) ────
                  Positioned(
                    left: 10,
                    right: 10,
                    bottom: 9,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.body.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (widget.subtitle != null &&
                            widget.subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 1),
                          Text(
                            widget.subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.caption.copyWith(
                              color: Colors.white.withValues(alpha: 0.75),
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                // ── Resume progress bar pinned to the base ──────────────────
                // FractionallySizedBox (not Expanded/flex) so 0% and 100% both
                // render without an assertion.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 4,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(
                        color: Colors.white.withValues(alpha: 0.25),
                      ),
                      FractionallySizedBox(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: p,
                        child: ColoredBox(color: AppColors.accent),
                      ),
                    ],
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

/// Compact "Continue Reading" bar — a small cover thumbnail beside the title,
/// chapter and a slim progress bar, on a faint surface chip. Deliberately NOT
/// the landscape [ContinueCard]: smaller, horizontal, and legible for long
/// novel/manga titles. Sized to fill its [ContentRow] cell (itemWidth × 76).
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
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final memW = (46 * dpr).round();
    final p = widget.progress.clamp(0.0, 1.0);
    final sub = widget.subtitle;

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
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: SizedBox(width: 46, height: 60, child: _cover(memW)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.body.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          height: 1.12,
                        ),
                      ),
                      if (sub != null && sub.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.caption.copyWith(
                            color: AppColors.textSecondary,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: p,
                          minHeight: 3,
                          backgroundColor: AppColors.hairline,
                          valueColor: AlwaysStoppedAnimation(AppColors.accent),
                        ),
                      ),
                    ],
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
        frameBuilder: imageFadeIn,
        errorBuilder: (_, _, _) => ColoredBox(color: AppColors.surface),
      );
    }
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: widget.headers,
      memCacheWidth: memW,
      fit: BoxFit.cover,
      fadeInDuration: const Duration(milliseconds: 180),
      placeholder: (_, _) => ColoredBox(color: AppColors.surface),
      errorWidget: (_, _, _) => ColoredBox(color: AppColors.surface),
    );
  }
}
