import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../app_mode.dart';
import '../cache/app_image_cache.dart';
import '../di/injector.dart';
import '../metadata/title_logo_service.dart';
import '../models/media_item.dart';
import '../poster_source/custom_poster_prefs.dart';
import '../poster_source/custom_poster_source.dart';
import '../stremio/stremio_poster_shape.dart';
import '../playback/playback_prefs.dart';

import 'adaptive_layout.dart';
import 'continue_card.dart';
import 'image_fade.dart';
import '../aniyomi/aniyomi_image_provider.dart';
import '../mihon/mihon_image_provider.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

const _posterTextScrim = LinearGradient(
  begin: Alignment.bottomCenter,
  end: Alignment.topCenter,
  colors: [Color(0x8C0B0B0F), Color(0x2E0B0B0F), Color(0x000B0B0F)],
  stops: [0, 0.26, 0.68],
);

class PosterCard extends StatefulWidget {
  const PosterCard({
    super.key,
    required this.title,
    this.imageUrl,
    this.wideImageUrl,
    this.headers,
    this.onTap,
    this.onLongPress,
    this.tags = const [],
    this.cellWidth = 180,
    this.showTitle = true,
    this.logoItem,
    this.qualityBadge,
    this.dubBadge,
    this.topLeftBadge,
    this.scoreBadge,
    this.genres = const [],
    this.isAdult = false,
    this.progressBadge,
    this.topRightBadge,
    this.wideOverride,
    this.surface,
  });
  final String title;
  final String? imageUrl;
  final String? wideImageUrl;
  final Map<String, String>? headers;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Small overlay badges drawn at the bottom-left of the art (e.g. SUB/DUB).
  final List<String> tags;

  /// Release quality ("4K", "HD", "CAM"), drawn in the TOP-RIGHT corner —
  /// its own spot, so it reads at a glance and never competes with the
  /// SUB/DUB tags along the bottom. Null for the many sources that don't
  /// report one, and the corner stays empty.
  ///
  /// Pass the raw label; the card applies the user's quality-label setting.
  final String? qualityBadge;

  /// "SUB" / "DUB" / "SUB DUB" for anime listings that report it. Sits opposite
  /// the quality badge and follows the audio-label setting.
  final String? dubBadge;

  /// Behind-count ("3/12") for library cards: unwatched over released.
  /// Top-left, sharing the corner with the dub badge; hidden when the
  /// behind-badge setting is off.
  final String? topLeftBadge;

  /// Community score, 0-100, from the metadata catalogue — see
  /// [MediaItem.score]. Follows the score-label setting.
  ///
  /// Only catalogue rows carry one, so this is null on source posters and the
  /// badge simply never appears there. It shares the top-right corner with the
  /// quality badge for that reason: a poster has a score or a resolution,
  /// never both.
  final int? scoreBadge;
  final List<String> genres;
  final bool isAdult;
  final String? progressBadge;
  final Widget? topRightBadge;

  /// Home catalogue artwork can declare its shape independently of preferences.
  final bool? wideOverride;
  final double cellWidth;

  /// Which Custom Poster Source surface this card belongs to. Null keeps the
  /// original poster — used by the settings preview, where showing the user's
  /// live service would hide the very card style they are tuning.
  final CustomPosterSurface? surface;

  /// When false, omit an external title. An inside-image title still follows
  /// the saved placement setting, including TV cards.
  final bool showTitle;

  /// Metadata identity for title-logo lookup. When absent, the title is
  /// searched by name only when the user selects poster title artwork.
  final MediaItem? logoItem;

  @override
  State<PosterCard> createState() => _PosterCardState();
}

/// Poster preferences, read defensively for standalone widget tests.
PlaybackPrefs? get _posterPrefs {
  try {
    return sl<PlaybackPrefs>();
  } catch (_) {
    return null;
  }
}

/// Only geometry consumers depend on this scope; cards listen to the same
/// revision themselves so standalone cards and widget tests also update.
class PosterCardScope extends InheritedNotifier<ValueNotifier<int>> {
  PosterCardScope({super.key, required super.child})
    : super(notifier: PlaybackPrefs.posterRevision);

  static void watch(BuildContext context) {
    context.dependOnInheritedWidgetOfExactType<PosterCardScope>();
  }
}

PosterCardLayout posterLayout(BuildContext context) {
  PosterCardScope.watch(context);
  return _posterPrefs?.posterCardLayout ?? PosterCardLayout.portrait;
}

PosterCardSize _posterSize(PosterCardLayout layout) {
  final prefs = _posterPrefs;
  return layout == PosterCardLayout.wide
      ? prefs?.posterLandscapeSize ?? PosterCardSize.standard
      : prefs?.posterPortraitSize ?? PosterCardSize.standard;
}

double posterCardScale(BuildContext context) =>
    switch (_posterSize(posterLayout(context))) {
      PosterCardSize.small => 0.85,
      PosterCardSize.standard => 1,
      PosterCardSize.large => 1.15,
    };

int _columnsForSize(int base, PosterCardSize size) => switch (size) {
  PosterCardSize.small => base + 1,
  PosterCardSize.standard => base,
  PosterCardSize.large => base - 1,
};

int _responsiveColumns(
  int desired, {
  required double availableWidth,
  required double minimumCellWidth,
  required double spacing,
  required int maxColumns,
  int minColumns = 1,
}) {
  final widthLimit = ((availableWidth + spacing) / (minimumCellWidth + spacing))
      .floor()
      .clamp(1, maxColumns);
  // A floor as well as a ceiling: landscape cards used to fall to one
  // full-width column on a phone when "Large" subtracted one from a base of
  // two. Clamp the floor to the width limit so a genuinely tiny window can
  // still use one column rather than overflowing.
  final floor = minColumns < widthLimit ? minColumns : widthLimit;
  return desired.clamp(floor, widthLimit).toInt();
}

/// [tabletFit] false keeps the phone count even on a wide screen, for grids
/// that sit in a pane narrower than the screen (the TV detail tabs).
int posterGridColumns(BuildContext context, {bool tabletFit = true}) {
  final wide = posterLayout(context) == PosterCardLayout.wide;
  final availableWidth = MediaQuery.sizeOf(context).width - 32;
  final base = wide ? 2 : 3;
  if (tabletFit && isTabletLayout(context)) {
    // A tablet keeps the phone's card size and fits more of them, instead of
    // stretching 3 posters across the screen.
    final fit = ((availableWidth + 12) / ((wide ? 200 : 128) + 12)).floor();
    return _columnsForSize(
      fit > base ? fit : base,
      _posterSize(wide ? PosterCardLayout.wide : PosterCardLayout.portrait),
    ).clamp(2, 9).toInt();
  }
  return _responsiveColumns(
    _columnsForSize(
      base,
      _posterSize(wide ? PosterCardLayout.wide : PosterCardLayout.portrait),
    ),
    availableWidth: availableWidth,
    minimumCellWidth: wide ? 110 : 72,
    spacing: 12,
    // Landscape cards are already wide; two across is the phone maximum. The
    // size preference changes their row width and height, not the column
    // count, so "Large" can never take over the screen.
    maxColumns: wide ? 2 : 6,
    minColumns: wide ? 2 : 1,
  );
}

double posterGridCellWidth(BuildContext context) {
  final columns = posterGridColumns(context);
  return (MediaQuery.sizeOf(context).width - 32 - 12 * (columns - 1)) / columns;
}

double posterRowWidth(BuildContext context) {
  final wide = posterLayout(context) == PosterCardLayout.wide;
  return (wide ? 184 : 116) * posterCardScale(context);
}

double posterRowHeight(BuildContext context) {
  final wide = posterLayout(context) == PosterCardLayout.wide;
  return posterCellHeight(
    posterRowWidth(context),
    textScaler: MediaQuery.textScalerOf(context),
    wide: wide,
    titleInside: posterTitleInside(context, wide: wide),
  );
}

int tvPosterGridColumns(BuildContext context) {
  final wide = posterLayout(context) == PosterCardLayout.wide;
  return _responsiveColumns(
    _columnsForSize(
      wide ? 4 : 6,
      _posterSize(wide ? PosterCardLayout.wide : PosterCardLayout.portrait),
    ),
    availableWidth: MediaQuery.sizeOf(context).width - 80,
    minimumCellWidth: wide ? 150 : 100,
    spacing: 18,
    maxColumns: 10,
  );
}

double tvPosterGridAspect(BuildContext context) {
  final wide = posterLayout(context) == PosterCardLayout.wide;
  final placement =
      _posterPrefs?.posterTitlePlacement ?? PosterTitlePlacement.adaptive;
  if (placement == PosterTitlePlacement.adaptive) {
    return wide ? 16 / 9 : 0.56;
  }
  final columns = tvPosterGridColumns(context);
  final width =
      (MediaQuery.sizeOf(context).width - 80 - 18 * (columns - 1)) / columns;
  final artHeight = wide ? width * 9 / 16 : width * 1.5;
  final titleHeight = posterTitleInside(context, wide: wide)
      ? 0.0
      : _kTitleGap + 20;
  return width / (artHeight + titleHeight);
}

bool posterTitleInside(
  BuildContext context, {
  required bool wide,
  MediaItem? item,
}) {
  PosterCardScope.watch(context);
  return switch (_posterPrefs?.posterTitlePlacement ??
      PosterTitlePlacement.adaptive) {
    PosterTitlePlacement.adaptive => item?.sourceId == 'stremio' ? false : wide,
    PosterTitlePlacement.inside => true,
    PosterTitlePlacement.below => false,
  };
}

class _PosterCardState extends State<PosterCard> {
  bool _pressed = false;
  String? _artUrl;
  Object? _paletteRequest;
  String? _paletteUrl;
  Color? _extractedColor;

  void _schedulePalette(
    String url,
    Object? request,
    Map<String, String>? headers,
  ) {
    if (request == null || request != _paletteRequest || _paletteUrl == url) {
      return;
    }
    _paletteUrl = url;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || request != _paletteRequest || _paletteUrl != url) return;
      final color = await PosterPaletteCache.load(url, headers);
      if (!mounted || request != _paletteRequest || _paletteUrl != url) return;
      if (color != _extractedColor) {
        setState(() => _extractedColor = color);
      }
    });
  }

  /// Set when a custom URL fails so the card sticks to the original poster.
  /// Cleared on any settings change so a new pattern is picked up at once.
  bool _customArtFailed = false;

  @override
  void initState() {
    super.initState();
    PlaybackPrefs.posterRevision.addListener(_refresh);
    CustomPosterPrefs.revision.addListener(_refresh);
  }

  void _refresh() {
    if (!mounted) return;
    setState(() => _customArtFailed = false);
  }

  @override
  void dispose() {
    PlaybackPrefs.posterRevision.removeListener(_refresh);
    CustomPosterPrefs.revision.removeListener(_refresh);
    super.dispose();
  }

  void _handleTapDown(TapDownDetails _) => setState(() => _pressed = true);
  void _handleTapUp(TapUpDetails _) => setState(() => _pressed = false);
  void _handleTapCancel() => setState(() => _pressed = false);

  /// The Aniyomi source id for this cover, or null when the header is absent
  /// or malformed. Parsing here (instead of inline with `!`/`int.parse`) keeps
  /// a bad `x-ani-src` value or a null cover from throwing during build — an
  /// unhandled throw here renders the whole card as Flutter's grey error box.
  int? get _aniSrcId {
    final raw = widget.headers?['x-ani-src'];
    if (raw == null || widget.imageUrl == null) return null;
    return int.tryParse(raw);
  }

  /// The Mihon source id for this cover, or null. Twin of [_aniSrcId] — routes
  /// Cloudflare-gated manga covers through the native, cf_clearance-carrying
  /// [MihonImage] instead of CachedNetworkImage.
  int? get _mihonSrcId {
    final raw = widget.headers?['x-mihon-src'];
    if (raw == null || widget.imageUrl == null) return null;
    return int.tryParse(raw);
  }

  @override
  Widget build(BuildContext context) {
    final landscapeMode = posterLayout(context) == PosterCardLayout.wide;
    final wide = widget.wideOverride ?? landscapeMode;
    final titleInside = posterTitleInside(
      context,
      wide: wide,
      item: widget.wideOverride == null ? null : widget.logoItem,
    );
    final titleBoxHeight = _posterTitleHeight(MediaQuery.textScalerOf(context));
    final stremio = widget.logoItem?.sourceId == 'stremio';
    final originalArtUrl = stremio
        ? stremioPosterImage(widget.logoItem!, landscape: landscapeMode)
        : widget.wideOverride == null &&
              wide &&
              widget.wideImageUrl?.isNotEmpty == true
        ? widget.wideImageUrl
        : widget.imageUrl;
    // The settings preview (surface == null) keeps the real artwork. Every
    // other caller opts into a surface so the per-surface toggles are honest.
    final customArtUrl =
        _customArtFailed || widget.surface == null || widget.logoItem == null
        ? null
        : CustomPosterSource.urlForItem(
            widget.logoItem!,
            surface: widget.surface!,
            shape: wide ? 'landscape' : 'poster',
          );
    final usingCustomArt = customArtUrl != null;
    // Services like RPDB bake ratings into the artwork. When enabled, drop
    // every overlay label for this card so nothing is drawn on top of it.
    final hideLabels = usingCustomArt && CustomPosterPrefs.hideLabelsOnCustom;
    final artUrl = customArtUrl ?? originalArtUrl;
    final overlayTitle =
        !hideLabels &&
        (titleInside ||
            (stremio &&
                landscapeMode &&
                (_posterPrefs?.posterTitlePlacement ??
                        PosterTitlePlacement.adaptive) ==
                    PosterTitlePlacement.adaptive &&
                widget.logoItem!.landscapePoster?.trim().isNotEmpty != true &&
                widget.logoItem!.banner?.trim().isNotEmpty == true &&
                artUrl == widget.logoItem!.banner));
    final artFit = BoxFit.cover;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final memW = (widget.cellWidth * dpr).round();
    final aniSrcId = !usingCustomArt && artUrl == widget.imageUrl
        ? _aniSrcId
        : null;
    final mihonSrcId = !usingCustomArt && artUrl == widget.imageUrl
        ? _mihonSrcId
        : null;
    // Only wire the press-scale handlers when this card is actually tappable.
    // On TV the card is wrapped in a TvFocusable and passed onTap: null — if we
    // still attached onTapDown/Up/Cancel they'd claim the tap in the gesture
    // arena and do nothing (onTap is null), swallowing the touch before the
    // parent TvFocusable's onTap could fire. Null handlers = no recognizer = the
    // parent gets the tap. (D-pad is unaffected; it never uses the arena.)
    final interactive = widget.onTap != null || widget.onLongPress != null;
    final prefs = _posterPrefs;
    final hasBottomBadges =
        !hideLabels &&
        (widget.tags.isNotEmpty ||
            (prefs?.posterProgressBadge == true &&
                widget.progressBadge != null));
    final showGenre =
        !hideLabels &&
        wide &&
        prefs?.posterGenreBadge == true &&
        widget.genres.isNotEmpty;
    final showAdult =
        !hideLabels && prefs?.posterAdultBadge == true && widget.isAdult;
    final hasRightBadges = showGenre || showAdult;
    final showQuality =
        widget.qualityBadge != null && (prefs?.posterQualityBadge ?? true);
    final showScore =
        widget.scoreBadge != null &&
        widget.qualityBadge == null &&
        (prefs?.posterScoreBadge ?? true);
    final showCount =
        widget.topLeftBadge != null && (prefs?.posterBehindBadge ?? true);
    final showDub =
        widget.dubBadge != null && (prefs?.posterAudioBadge ?? true);
    final hasTopRight =
        !hideLabels &&
        (showQuality || showScore || widget.topRightBadge != null);
    final hasTopLeft = !hideLabels && (showCount || showDub);
    final hasBottomScrim = overlayTitle || hasBottomBadges || hasRightBadges;
    final tinted = prefs?.posterBadgeStyle != PosterBadgeStyle.classic;
    final needsPalette =
        tinted &&
        (hasTopRight || hasTopLeft || hasBottomScrim) &&
        artUrl != null;
    if (_artUrl != artUrl || needsPalette != (_paletteRequest != null)) {
      _artUrl = artUrl;
      _paletteRequest = needsPalette ? Object() : null;
      _extractedColor = needsPalette
          ? PosterPaletteCache.lookup(artUrl!)
          : null;
      _paletteUrl = _extractedColor == null ? null : artUrl;
    }
    final paletteRequest = _paletteRequest;
    final colors = tinted ? continueCardColorsFor(_extractedColor) : null;
    final tight = widget.cellWidth < 120;
    Widget tag(String text, {double? maxWidth}) =>
        _PosterTag(text, maxWidth: maxWidth, colors: colors, tight: tight);

    final bottomBadges = Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final label in widget.tags)
          tag(label, maxWidth: widget.cellWidth - 22),
        if (prefs?.posterProgressBadge == true && widget.progressBadge != null)
          tag(widget.progressBadge!, maxWidth: widget.cellWidth - 22),
      ],
    );
    Widget networkArtwork(String url, [Set<String> failedUrls = const {}]) {
      // A custom URL gets exactly one silent retry with the real poster. The
      // retry runs inside the same CachedNetworkImage error callback, so the
      // layout never changes and a 404/timeout is invisible to the user.
      final fallbackUrl =
          originalArtUrl != null &&
              originalArtUrl != url &&
              !failedUrls.contains(originalArtUrl)
          ? originalArtUrl
          : null;
      return CachedNetworkImage(
        imageUrl: url,
        cacheManager: AppImageCache.manager,
        httpHeaders: url == widget.imageUrl ? widget.headers : null,
        memCacheWidth: memW,
        fit: artFit,
        fadeInDuration: sl.isRegistered<AppMode>() && sl<AppMode>().isTv
            ? Duration.zero
            // Match [imageFadeIn]'s 250ms so cached-network and native-image
            // cards settle at the same speed while scrolling a row.
            : const Duration(milliseconds: 250),
        fadeInCurve: Curves.easeOut,
        imageBuilder: paletteRequest == null
            ? null
            : (_, provider) {
                _schedulePalette(
                  url,
                  paletteRequest,
                  url == widget.imageUrl ? widget.headers : null,
                );
                return Image(image: provider, fit: artFit);
              },
        placeholder: (_, _) => ColoredBox(color: AppColors.surface2),
        errorWidget: (_, _, _) {
          final failed = {...failedUrls, url};
          if (fallbackUrl != null) {
            // Show the original art in this frame, then rebuild so its labels
            // come back and we stop retrying the broken custom URL.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _artUrl == artUrl && !_customArtFailed) {
                setState(() => _customArtFailed = true);
              }
            });
            return networkArtwork(fallbackUrl, failed);
          }
          final next = stremio && !usingCustomArt
              ? stremioPosterImage(
                  widget.logoItem!,
                  landscape: landscapeMode,
                  failedUrls: failed,
                )
              : null;
          return next == null
              ? ColoredBox(color: AppColors.surface2)
              : networkArtwork(next, failed);
        },
      );
    }

    return RepaintBoundary(
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onTapDown: interactive ? _handleTapDown : null,
        onTapUp: interactive ? _handleTapUp : null,
        onTapCancel: interactive ? _handleTapCancel : null,
        child: AnimatedScale(
          scale: _pressed ? 0.97 : 1.0,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRSuperellipse(
                  borderRadius: BorderRadius.circular(12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (artUrl == null)
                        ColoredBox(color: AppColors.surface2)
                      else if (aniSrcId != null || mihonSrcId != null)
                        // Aniyomi/Mihon path: fetch bytes through the source's own
                        // OkHttpClient (carries CF session cookies) instead of
                        // going through CachedNetworkImage which can't pass CF.
                        Image(
                          // Resize to the cell's pixel width so a big cover
                          // doesn't sit full-res in the image cache (matches the
                          // memCacheWidth the non-native path already uses).
                          image: ResizeImage(
                            aniSrcId != null
                                ? AniyomiImage(aniSrcId, artUrl)
                                : MihonImage(mihonSrcId!, artUrl),
                            width: memW,
                          ),
                          fit: artFit,
                          frameBuilder: (context, child, frame, sync) {
                            if (frame != null) {
                              _schedulePalette(
                                artUrl,
                                paletteRequest,
                                widget.headers,
                              );
                            }
                            return imageFadeIn(context, child, frame, sync);
                          },
                          loadingBuilder: (_, child, progress) =>
                              progress == null
                              ? child
                              : ColoredBox(color: AppColors.surface2),
                          errorBuilder: (context, error, stackTrace) =>
                              ColoredBox(color: AppColors.surface2),
                        )
                      else
                        networkArtwork(artUrl),
                      if (hasBottomScrim)
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: colors == null
                                ? _posterTextScrim
                                : _tintedScrim(colors.scrimColor, top: false),
                          ),
                        ),
                      if (colors != null && (hasTopLeft || hasTopRight))
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: _tintedScrim(
                              colors.scrimColor,
                              top: true,
                            ),
                          ),
                        ),
                      if (hasTopRight)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (showQuality)
                                tag(widget.qualityBadge!)
                              else if (showScore)
                                _ScoreTag(
                                  widget.scoreBadge!,
                                  colors: colors,
                                  tight: tight,
                                ),
                              if (widget.topRightBadge != null)
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: IgnorePointer(
                                    child: widget.topRightBadge!,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      if (hasTopLeft)
                        Positioned(
                          top: 6,
                          left: 6,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (showCount)
                                _CountChip(
                                  widget.topLeftBadge!,
                                  colors: colors,
                                  tight: tight,
                                ),
                              if (showDub)
                                Padding(
                                  padding: EdgeInsets.only(
                                    left: showCount ? 4 : 0,
                                  ),
                                  child: tag(widget.dubBadge!),
                                ),
                            ],
                          ),
                        ),
                      if (hasBottomScrim)
                        Positioned(
                          left: 6,
                          bottom: 6,
                          right: 6,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              if (overlayTitle || hasBottomBadges)
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (hasBottomBadges) ...[
                                        bottomBadges,
                                        if (overlayTitle &&
                                            widget.title.isNotEmpty)
                                          const SizedBox(height: 4),
                                      ],
                                      if (overlayTitle &&
                                          widget.title.isNotEmpty)
                                        ExcludeSemantics(
                                          excluding: !widget.showTitle,
                                          child: PosterCardTitle(
                                            title: widget.title,
                                            logoItem: widget.logoItem,
                                            width: widget.cellWidth - 12,
                                            maxHeight: wide ? 34 : 54,
                                            addonOverlay:
                                                stremio && !titleInside,
                                          ),
                                        ),
                                    ],
                                  ),
                                )
                              else
                                const Spacer(),
                              if (hasRightBadges) ...[
                                if (overlayTitle || hasBottomBadges)
                                  const SizedBox(width: 4),
                                if (showGenre)
                                  tag(
                                    widget.genres.first,
                                    maxWidth: widget.cellWidth * 0.3,
                                  ),
                                if (showGenre && showAdult)
                                  const SizedBox(width: 3),
                                if (showAdult) tag('18+'),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (widget.showTitle && !titleInside) ...[
                const SizedBox(height: _kTitleGap),
                // A FIXED two-line box, even for a one-line title. The image
                // above is Expanded, so a shorter title used to hand it the
                // leftover space and posters came out different heights across
                // the same row. Pinning the text also pins the gap to whatever
                // follows the row.
                SizedBox(
                  height: titleBoxHeight,
                  child: PosterCardTitle(
                    title: widget.title,
                    logoItem: widget.logoItem,
                    width: widget.cellWidth,
                    maxHeight: titleBoxHeight,
                    inside: false,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class PosterCardTitle extends StatefulWidget {
  const PosterCardTitle({
    super.key,
    required this.title,
    this.logoItem,
    required this.width,
    required this.maxHeight,
    this.inside = true,
    this.maxLines = 2,
    this.textStyle,
    this.addonOverlay = false,
  });

  final String title;
  final MediaItem? logoItem;
  final double width;
  final double maxHeight;
  final bool inside;
  final int maxLines;
  final TextStyle? textStyle;
  final bool addonOverlay;

  @override
  State<PosterCardTitle> createState() => _PosterCardTitleState();
}

class _PosterCardTitleState extends State<PosterCardTitle> {
  String? _logoUrl;
  String? _loadedTitle;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    PlaybackPrefs.posterRevision.addListener(_refresh);
    _loadLogo();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {});
    _loadLogo();
  }

  @override
  void didUpdateWidget(PosterCardTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title ||
        oldWidget.logoItem?.id != widget.logoItem?.id ||
        oldWidget.logoItem?.tmdbId != widget.logoItem?.tmdbId ||
        oldWidget.logoItem?.englishTitle != widget.logoItem?.englishTitle ||
        oldWidget.logoItem?.titleLogo != widget.logoItem?.titleLogo) {
      _logoUrl = null;
      _loadedTitle = null;
      _loadLogo();
    }
  }

  Future<void> _loadLogo() async {
    if (_posterPrefs?.posterTitleStyle != PosterTitleStyle.artwork ||
        widget.logoItem == null ||
        _loadedTitle == widget.title ||
        !sl.isRegistered<TitleLogoService>()) {
      return;
    }
    final title = widget.title;
    final request = ++_request;
    _loadedTitle = title;
    try {
      final url = await sl<TitleLogoService>().logoForPoster(widget.logoItem!);
      if (mounted && request == _request && widget.title == title) {
        setState(() => _logoUrl = url);
      }
    } catch (_) {
      // Title artwork is optional; the regular title remains visible.
    }
  }

  @override
  void dispose() {
    PlaybackPrefs.posterRevision.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final addonOverlay = widget.addonOverlay
        ? widget.logoItem?.titleLogo
        : null;
    final addonUri = Uri.tryParse(addonOverlay ?? '');
    final validAddonLogo =
        addonUri != null &&
        addonUri.host.isNotEmpty &&
        (addonUri.scheme == 'https' || addonUri.scheme == 'http');
    final logo = validAddonLogo
        ? addonOverlay
        : _posterPrefs?.posterTitleStyle == PosterTitleStyle.artwork
        ? _logoUrl
        : null;
    if (logo != null) {
      return CachedNetworkImage(
        imageUrl: logo,
        cacheManager: AppImageCache.manager,
        width: widget.width,
        height: widget.maxHeight,
        fit: BoxFit.contain,
        alignment: Alignment.centerLeft,
        fadeInDuration: const Duration(milliseconds: 180),
        placeholder: (context, url) => _text(),
        errorWidget: (context, url, error) => _text(),
      );
    }
    return _text();
  }

  Widget _text() => Text(
    widget.title,
    maxLines: widget.maxLines,
    overflow: TextOverflow.ellipsis,
    style:
        widget.textStyle ??
        AppText.caption.copyWith(
          color: AppColors.textPrimary,
          fontWeight: widget.inside ? FontWeight.w700 : null,
        ),
  );
}

/// Height of exactly two lines of the poster title, derived from the style so a
/// change to the type scale carries here instead of silently clipping.
/// Round each line up because paragraph layout rounds fractional line heights.
double _posterTitleHeight(TextScaler textScaler) =>
    (textScaler.scale(AppText.caption.fontSize!) * AppText.caption.height!)
        .ceilToDouble() *
    2;

/// Gap between the poster art and its title.
const double _kTitleGap = 8;

/// Aspect ratio (width / height) for a grid cell holding a [PosterCard] of
/// [cellWidth]. The title area is reserved below the art unless placement puts
/// it inside the image.
///
/// Grids used to hardcode 0.62, which squashed the art to roughly 1.2:1 while
/// the horizontal rows drew a proper 1.5 — the same poster looked like a
/// different component depending on which screen you were on.
double posterCellHeight(
  double cellWidth, {
  TextScaler textScaler = TextScaler.noScaling,
  bool wide = false,
  bool titleInside = false,
  double? artAspectRatio,
}) {
  final artHeight = artAspectRatio != null
      ? cellWidth / artAspectRatio
      : wide
      ? cellWidth * 9 / 16
      : cellWidth * 1.5;
  final titleHeight = titleInside
      ? 0.0
      : _kTitleGap + _posterTitleHeight(textScaler);
  final height = artHeight + titleHeight;
  return titleHeight == 0 ? height : height.ceilToDouble();
}

double posterCellAspect(
  double cellWidth, {
  TextScaler textScaler = TextScaler.noScaling,
  bool wide = false,
  bool titleInside = false,
}) =>
    cellWidth /
    posterCellHeight(
      cellWidth,
      textScaler: textScaler,
      wide: wide,
      titleInside: titleInside,
    );

/// [posterCellAspect] for the app's standard poster grid: three columns, 16px
/// page padding, 12px between cells. Depends on the screen width, so it cannot
/// be a constant — which is exactly why the hardcoded 0.62 drifted.
double posterGridAspect(BuildContext context) => posterCellAspect(
  posterGridCellWidth(context),
  textScaler: MediaQuery.textScalerOf(context),
  wide: posterLayout(context) == PosterCardLayout.wide,
  titleInside: posterTitleInside(
    context,
    wide: posterLayout(context) == PosterCardLayout.wide,
  ),
);

LinearGradient _tintedScrim(Color color, {required bool top}) => LinearGradient(
  begin: top ? Alignment.topCenter : Alignment.bottomCenter,
  end: top ? Alignment.bottomCenter : Alignment.topCenter,
  colors: [
    color.withValues(alpha: top ? 0.52 : 0.96),
    color.withValues(alpha: top ? 0.18 : 0.62),
    color.withValues(alpha: 0),
  ],
  stops: top ? const [0, 0.12, 0.32] : const [0, 0.22, 0.48],
);

class _TintedPill extends StatelessWidget {
  const _TintedPill(
    this.text, {
    required this.colors,
    required this.tight,
    this.maxWidth,
    this.icon,
    this.fontSize = 9,
  });

  final String text;
  final ContinueCardColors colors;
  final bool tight;
  final double? maxWidth;
  final IconData? icon;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final label = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth ?? double.infinity),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: AppText.fontFamily,
          fontFamilyFallback: AppText.fontFamilyFallback,
          fontSize: fontSize,
          height: 1.1,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
          color: colors.pillForeground,
        ),
      ),
    );
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tight ? 7 : 8,
        vertical: tight ? 3 : 3.5,
      ),
      decoration: BoxDecoration(
        color: colors.pillBackground,
        borderRadius: BorderRadius.circular(999),
      ),
      child: icon == null
          ? label
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 10, color: colors.pillForeground),
                const SizedBox(width: 2),
                label,
              ],
            ),
    );
  }
}

/// Small frosted badge drawn over poster art (e.g. "SUB", "DUB", "MOVIE").
/// The score chip. A star rather than a bare number: "8.6" alone on a poster
/// reads as an episode count or a year just as easily as a rating.
///
/// Carried as 0-100 because that is what the catalogues agree on, shown out of
/// 10 because that is what people read a rating as.
class _ScoreTag extends StatelessWidget {
  const _ScoreTag(this.score, {required this.colors, required this.tight});
  final ContinueCardColors? colors;
  final bool tight;

  /// 0-100, as [MediaItem.score].
  final int score;

  String get _outOfTen => (score / 10).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final palette = colors;
    if (palette != null) {
      return _TintedPill(
        _outOfTen,
        colors: palette,
        tight: tight,
        icon: Icons.star_rounded,
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 2, 5, 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.star_rounded, size: 10, color: Color(0xFFFFC53D)),
          const SizedBox(width: 2),
          Text(
            _outOfTen,
            style: TextStyle(
              fontFamily: AppText.fontFamily,
              fontFamilyFallback: AppText.fontFamilyFallback,
              fontSize: 9,
              height: 1.1,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

/// Proper rounded count chip (the behind badge, e.g. "3/12"): an accent pill
/// that hugs its text — width follows the label, height stays compact.
class _CountChip extends StatelessWidget {
  const _CountChip(this.text, {required this.colors, required this.tight});
  final ContinueCardColors? colors;
  final bool tight;
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = colors;
    if (palette != null) {
      return _TintedPill(text, colors: palette, tight: tight, fontSize: 11);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.accent,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.35),
          width: 0.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.4),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.visible,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: AppText.fontFamily,
          fontFamilyFallback: AppText.fontFamilyFallback,
          fontSize: 11,
          height: 1,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.2,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _PosterTag extends StatelessWidget {
  const _PosterTag(
    this.text, {
    this.maxWidth,
    required this.colors,
    required this.tight,
  });
  final ContinueCardColors? colors;
  final bool tight;
  final String text;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final palette = colors;
    if (palette != null) {
      return _TintedPill(
        text,
        colors: palette,
        tight: tight,
        maxWidth: maxWidth,
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(4),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth ?? double.infinity),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: AppText.fontFamily,
            fontFamilyFallback: AppText.fontFamilyFallback,
            fontSize: 9,
            height: 1.1,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}
