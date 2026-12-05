// The TV poster rail — one labelled row of D-pad cards.
part of 'home_screen_tv.dart';

// ── Poster Rail ───────────────────────────────────────────────────────────────

/// Size of the TV home's cards relative to the regular TV rows: about
/// a small poster (roughly an eighth of the screen wide).
const double kTvHomeCardScale = 0.72;

/// One labelled horizontal row of D-pad-focusable poster cards for a [HomeSection].
/// Public (not `_TvRail`) so tests can pump it directly and other TV pages
/// (the Schedule) can show Home's rows.
class TvRail extends StatelessWidget {
  /// Creates one row for [section].
  const TvRail({
    super.key,
    required this.section,
    required this.onTap,
    this.onLongPress,
    this.onSeeAll,
    this.firstAutofocus = false,
    this.onFocusItem,
    this.focusScrollAlignment = 0.5,
    this.plainPosters = false,
    this.focusScrollCurve = Curves.ease,
    this.focusScrollDuration = const Duration(milliseconds: 200),
    this.focusScrollEdgeMargin,
    this.showTitle = true,
    this.badgeOf,
    this.dimmedOf,
  });

  /// False drops the row title and the space above it, for a row whose
  /// label is drawn elsewhere (the Schedule's day pills).
  final bool showTitle;

  /// A small label drawn on a card's top-left corner (the Schedule's air
  /// time and episode), or null for none.
  final Widget? Function(MediaItem item)? badgeOf;

  /// True dims a card while it is not focused (an episode that has aired).
  final bool Function(MediaItem item)? dimmedOf;

  /// Slide the row only near its edges; see
  /// [TvFocusable.focusScrollEdgeMargin].
  final double? focusScrollEdgeMargin;

  /// Curve and duration of the scroll that follows focus; see
  /// [TvFocusable.focusScrollCurve].
  final Curve focusScrollCurve;

  /// See [focusScrollCurve].
  final Duration focusScrollDuration;

  /// Posters only: no title under the art and no score / quality / dub
  /// badges, and a lighter row title. The TV home uses this because the
  /// focused title's details already show in its backdrop.
  final bool plainPosters;

  final HomeSection section;
  final ValueChanged<MediaItem> onTap;

  /// Called when one of this row's posters takes focus (drives the home
  /// backdrop). Null on screens without one.
  final ValueChanged<MediaItem>? onFocusItem;

  /// Where a focused poster lands in its scroll views: 0 pins it to the
  /// start (the home pins the focused row to the top and the poster to the
  /// left), 0.5 centres it.
  final double focusScrollAlignment;

  /// Held OK on a poster — mirrors phone row long-press (info / My List sheet).
  /// Null keeps the snappy KeyDown tap (see [TvFocusable.onLongPress]).
  final ValueChanged<MediaItem>? onLongPress;
  final VoidCallback? onSeeAll;
  final bool firstAutofocus;

  @override
  Widget build(BuildContext context) {
    final items = section.items;
    final defaultWide = posterLayout(context) == PosterCardLayout.wide;
    final firstAspect = items.isEmpty
        ? null
        : stremioPosterAspect(items.first, landscape: defaultWide);
    final wide = firstAspect == null ? defaultWide : firstAspect > 1;
    final titleInside = posterTitleInside(
      context,
      wide: wide,
      item: items.isEmpty ? null : items.first,
    );
    // The TV home's plain posters are drawn smaller (roughly an eighth of the screen wide)
    // so more of each row, and more of the next one, fits under the
    // backdrop.
    final cardScale =
        posterCardScale(context) * (plainPosters ? kTvHomeCardScale : 1);
    final cardWidth =
        (firstAspect == 1
            ? 180.0
            : wide
            ? 240.0
            : 150.0) *
        cardScale;
    final cardHeight = firstAspect == null
        ? (wide ? 135.0 : 225.0) * cardScale
        : cardWidth / firstAspect;
    // Space under the art: nothing for plain posters (just headroom for the
    // focus scale-up), else the in-card or under-card title.
    double below(bool inside) => plainPosters ? 14 : (inside ? 20 : 44);
    final rowHeight = items.fold<double>(cardHeight + below(titleInside), (
      height,
      item,
    ) {
      final aspect = stremioPosterAspect(item, landscape: defaultWide);
      if (aspect == null) {
        final next =
            (defaultWide ? 135.0 : 225.0) * cardScale +
            below(posterTitleInside(context, wide: defaultWide, item: item));
        return next > height ? next : height;
      }
      final width =
          (aspect > 1
              ? 240.0
              : aspect == 1
              ? 180.0
              : 150.0) *
          cardScale;
      final next =
          width / aspect +
          below(posterTitleInside(context, wide: aspect > 1, item: item));
      return next > height ? next : height;
    });
    return Padding(
      padding: EdgeInsets.only(
        top: !showTitle
            ? 0
            : plainPosters
            ? 18
            : 26,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section title
          if (showTitle)
            Padding(
              padding: const EdgeInsets.only(left: 12, right: 48),
              child: Text(
                section.title,
                style: plainPosters
                    ? TextStyle(
                        color: Colors.white.withValues(alpha: 0.86),
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      )
                    : const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
              ),
            ),
          if (showTitle) SizedBox(height: plainPosters ? 10 : 14),
          // Card row. Height = poster + portrait title + headroom for the
          // focused card's scale-up (the ListView is Clip.none so the growth and
          // its shadow spill past this box rather than being cropped). Kept snug
          // so rows don't float apart — the old +80 left a big dead band under
          // each title.
          SizedBox(
            height: rowHeight,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              // Don't clip the focused card's scale-up + accent glow. Combined
              // with the extra row headroom above, the top rail (pinned under
              // the hero) no longer crops the focused poster/title.
              clipBehavior: Clip.none,
              padding: const EdgeInsets.only(left: 4, right: 40),
              // +1 trailing "See all" card (D-pad: navigate right past the last
              // poster to reach it). Only when a handler is supplied.
              itemCount: items.length + (onSeeAll != null ? 1 : 0),
              itemBuilder: (context, index) {
                if (index >= items.length) {
                  // Trailing "See all" card — opens the full paginated grid.
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: 16),
                    child: Center(
                      child: SizedBox(
                        width: cardWidth,
                        height: cardHeight,
                        child: TvFocusable(
                          onTap: onSeeAll!,
                          waitForKeyUp: true,
                          variant: TvFocusVariant.float,
                          scale: 1.10,
                          semanticLabel: context.l10n.seeAll,
                          child: Container(
                            decoration: BoxDecoration(
                              color: AppColors.surface2,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            alignment: Alignment.center,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.arrow_forward_rounded,
                                  color: AppColors.textPrimary,
                                  size: 28,
                                ),
                                const SizedBox(height: 8),
                                // Excluded — the focusable above already
                                // announces 'See all' via semanticLabel.
                                ExcludeSemantics(
                                  child: Text(
                                    context.l10n.seeAll,
                                    style: TextStyle(
                                      color: AppColors.textPrimary,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }
                final item = items[index];
                final aspect = stremioPosterAspect(
                  item,
                  landscape: defaultWide,
                );
                final itemWidth = aspect == null
                    ? (defaultWide ? 240.0 : 150.0) * cardScale
                    : (aspect > 1
                              ? 240.0
                              : aspect == 1
                              ? 180.0
                              : 150.0) *
                          cardScale;
                final itemHeight = aspect == null
                    ? (defaultWide ? 135.0 : 225.0) * cardScale
                    : itemWidth / aspect;
                final itemTitleInside = posterTitleInside(
                  context,
                  wide: aspect == null ? defaultWide : aspect > 1,
                  item: item,
                );
                // Plain portrait posters widen to landscape when focus rests
                // on them (the TV home); wide art is already landscape.
                final widens =
                    plainPosters &&
                    !defaultWide &&
                    (aspect == null || aspect < 1);
                final poster = PosterCard(
                  title: item.title,
                  logoItem: item,
                  surface: CustomPosterSurface.home,
                  imageUrl: item.cover,
                  wideImageUrl: item.banner,
                  headers: item.coverHeaders,
                  cellWidth: itemWidth,
                  wideOverride: aspect == null ? null : aspect > 1,
                  genres: item.genres,
                  isAdult: item.isAdult,
                  qualityBadge: plainPosters ? null : item.quality,
                  dubBadge: plainPosters ? null : item.dubBadge,
                  scoreBadge: plainPosters ? null : item.score,
                  showTitle: false,
                  onTap: null,
                  onLongPress: null,
                );
                // Only the poster ART gets the float focus (white outline hugs
                // the artwork); title placement follows the user's setting.
                return Padding(
                  padding: const EdgeInsetsDirectional.only(end: 16),
                  child: SizedBox(
                    width: widens ? null : itemWidth,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _reportFocus(
                          item,
                          TvFocusable(
                            autofocus: firstAutofocus && index == 0,
                            variant: TvFocusVariant.float,
                            scale: 1.06,
                            focusScrollAlignment: focusScrollAlignment,
                            focusScrollCurve: focusScrollCurve,
                            focusScrollDuration: focusScrollDuration,
                            focusScrollEdgeMargin: focusScrollEdgeMargin,
                            onTap: () => onTap(item),
                            // Touch gestures stay on PosterCard null — TvFocusable
                            // owns OK (and held-OK when [onLongPress] is set).
                            onLongPress: onLongPress == null
                                ? null
                                : () => onLongPress!(item),
                            semanticLabel: item.title,
                            builder: (focused) => _decorate(
                              item,
                              focused,
                              widens
                                  ? _TvWideningPoster(
                                      item: item,
                                      focused: focused,
                                      width: itemWidth,
                                      height: itemHeight,
                                      poster: poster,
                                    )
                                  : SizedBox(
                                      width: itemWidth,
                                      height: itemHeight,
                                      child: poster,
                                    ),
                            ),
                          ),
                        ),
                        if (!plainPosters && !itemTitleInside) ...[
                          const SizedBox(height: 10),
                          // The focusable already announces the title.
                          ExcludeSemantics(
                            child: PosterCardTitle(
                              title: item.title,
                              logoItem: item,
                              width: itemWidth,
                              maxHeight: 20,
                              maxLines: 1,
                              inside: false,
                              textStyle: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Lays [badgeOf]'s label on [card]'s top-left corner and dims it while
  /// unfocused when [dimmedOf] says so. Returns [card] unchanged otherwise.
  Widget _decorate(MediaItem item, bool focused, Widget card) {
    final badge = badgeOf?.call(item);
    final dim = !focused && (dimmedOf?.call(item) ?? false);
    if (badge == null && !dim) return card;
    return Stack(
      children: [
        card,
        if (dim)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.bg.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
        if (badge != null) Positioned(left: 6, top: 6, child: badge),
      ],
    );
  }

  /// Wraps a poster so its focus is reported through [onFocusItem]. The

  /// wrapper never takes focus itself, so D-pad traversal is unchanged.
  Widget _reportFocus(MediaItem item, Widget child) {
    final report = onFocusItem;
    if (report == null) return child;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused) report(item);
      },
      child: child,
    );
  }
}

/// A home poster that widens from portrait to a 16:9 landscape card showing
/// the title's backdrop art once focus has rested on it for a moment, and
/// shrinks back as soon as focus leaves — the focused-card treatment.
///
/// The rest of the row slides along as the card widens; the row pins the
/// focused card to the left, so the extra width opens to the right.
class _TvWideningPoster extends StatefulWidget {
  const _TvWideningPoster({
    required this.item,
    required this.focused,
    required this.width,
    required this.height,
    required this.poster,
  });

  final MediaItem item;
  final bool focused;

  /// Portrait width.
  final double width;

  /// Card height (the same narrow or wide).
  final double height;

  /// The portrait poster shown while narrow.
  final Widget poster;

  /// How long focus rests before the card widens.
  static const _rest = Duration(milliseconds: 450);

  /// Widen / shrink animation.
  static const _grow = Duration(milliseconds: 280);

  /// Widened shape: 16:9 at the poster's height, for the focused card.
  static const _wideAspect = 16 / 9;

  @override
  State<_TvWideningPoster> createState() => _TvWideningPosterState();
}

/// Times the rest before widening and holds the card's left edge in
/// place while it grows.
class _TvWideningPosterState extends State<_TvWideningPoster> {
  Timer? _restTimer;
  bool _wide = false;
  String? _landscapeUrl;

  /// The title's logo art, drawn bottom-left on the widened card.
  String? _logoUrl;

  @override
  void initState() {
    super.initState();
    if (widget.focused) _armRest();
  }

  @override
  void didUpdateWidget(_TvWideningPoster old) {
    super.didUpdateWidget(old);
    if (widget.focused == old.focused) return;
    if (widget.focused) {
      _armRest();
    } else {
      _restTimer?.cancel();
      if (_wide) setState(() => _wide = false);
    }
  }

  @override
  void dispose() {
    _restTimer?.cancel();
    _pinTimer?.cancel();
    super.dispose();
  }

  Timer? _pinTimer;

  /// Keep the card's left edge where it was while it widens, so it grows to
  /// the right and pushes the row along — the row's offset is nudged back by
  /// however far the card's left edge drifted. Once grown, the row slides
  /// only if the wide card now runs past the right edge.
  void _holdLeftEdge() {
    _pinTimer?.cancel();
    final box = context.findRenderObject();
    final row = Scrollable.maybeOf(context, axis: Axis.horizontal);
    if (box is! RenderBox || row == null) return;
    final left = box.localToGlobal(Offset.zero).dx;
    final until = DateTime.now().add(
      _TvWideningPoster._grow + const Duration(milliseconds: 60),
    );
    _pinTimer = Timer.periodic(const Duration(milliseconds: 16), (t) {
      if (!mounted || !widget.focused || !box.attached) {
        t.cancel();
        return;
      }
      final drift = box.localToGlobal(Offset.zero).dx - left;
      final pos = row.position;
      if (drift.abs() > 0.5) {
        pos.jumpTo(
          (pos.pixels + drift).clamp(pos.minScrollExtent, pos.maxScrollExtent),
        );
      }
      if (DateTime.now().isAfter(until)) {
        t.cancel();
        tvRevealInRow(
          context,
          edgeMargin: 24,
          verticalAlignment: 0,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  /// Starts the rest timer; the card widens if focus is still here when
  /// it fires.
  void _armRest() {
    _restTimer?.cancel();
    _restTimer = Timer(_TvWideningPoster._rest, _widenWhenReady);
  }

  /// Widen only once the landscape art is fully downloaded and decoded, so
  /// the card never opens onto an empty or half-loaded picture — until then
  /// it simply stays portrait. A title with no real wide art
  /// stays portrait.
  Future<void> _widenWhenReady() async {
    if (!mounted || !widget.focused) return;
    final url = _landscapeUrl ?? await _resolveLandscape();
    if (url == null || !mounted || !widget.focused) return;
    var loaded = true;
    await precacheImage(
      _artProvider(url),
      context,
      onError: (_, _) => loaded = false,
    );
    if (!loaded || !mounted || !widget.focused) return;
    setState(() {
      _landscapeUrl = url;
      _wide = true;
      _logoUrl ??= sl.isRegistered<TitleLogoService>()
          ? sl<TitleLogoService>().cachedLogoFor(widget.item)
          : null;
    });
    _holdLeftEdge();
    if (_logoUrl == null && sl.isRegistered<TitleLogoService>()) {
      try {
        final logo = await sl<TitleLogoService>().logoFor(widget.item);
        if (mounted && logo != null && logo.isNotEmpty) {
          setState(() => _logoUrl = logo);
        }
      } catch (_) {}
    }
  }

  /// TMDB's full-HD backdrop (cached) first, then the item's own wide art.
  /// AniList banners come after TMDB because they are short strips that blur
  /// when cropped to a card. Null when the title has no wide art.
  Future<String?> _resolveLandscape() async {
    final item = widget.item;
    String? tmdb;
    if (sl.isRegistered<TitleLogoService>()) {
      try {
        tmdb = await sl<TitleLogoService>().bannerFor(item);
      } catch (_) {}
    }
    if (tmdb != null && tmdb.isNotEmpty) return tmdb;
    final own = item.banner ?? item.landscapePoster;
    return own != null && own.isNotEmpty ? own : null;
  }

  /// The landscape art, decoded by height and never upscaled: decoding to
  /// the card's width left a wide banner a few dozen pixels tall before it
  /// was stretched to fill the card. The same provider is used to preload
  /// and to paint, so the painted image comes straight from the cache.
  ImageProvider _artProvider(String url) => ResizeImage(
    nativeCoverProvider(
      // A card-sized copy from TMDB rather than the 4K original.
      tvArtUrl(
        url,
        widget.height *
            _TvWideningPoster._wideAspect *
            MediaQuery.devicePixelRatioOf(context),
      ),
      widget.item.coverHeaders,
    ),
    height: (widget.height * MediaQuery.devicePixelRatioOf(context)).round(),
  );

  @override
  Widget build(BuildContext context) {
    final wideW = widget.height * _TvWideningPoster._wideAspect;
    final url = _landscapeUrl;
    final logo = _logoUrl;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return AnimatedContainer(
      duration: _TvWideningPoster._grow,
      curve: Curves.easeOutCubic,
      width: _wide ? wideW : widget.width,
      height: widget.height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // The portrait poster keeps its own width, left-aligned under the
            // landscape art while that fades in.
            OverflowBox(
              alignment: AlignmentDirectional.centerStart,
              minWidth: widget.width,
              maxWidth: widget.width,
              child: widget.poster,
            ),
            AnimatedOpacity(
              opacity: _wide && url != null ? 1 : 0,
              duration: _TvWideningPoster._grow,
              child: url == null
                  ? const SizedBox.shrink()
                  : Image(
                      image: _artProvider(url),
                      gaplessPlayback: true,
                      filterQuality: FilterQuality.medium,
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
            ),
            // The title's logo bottom-left over a soft shade on the
            // focused card.
            if (logo != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: AnimatedOpacity(
                  opacity: _wide ? 1 : 0,
                  duration: _TvWideningPoster._grow,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0),
                          Colors.black.withValues(alpha: 0.6),
                        ],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 22, 10, 9),
                      child: Align(
                        alignment: AlignmentDirectional.bottomStart,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: wideW * 0.55,
                            maxHeight: widget.height * 0.22,
                          ),
                          child: CachedNetworkImage(
                            imageUrl: logo,
                            cacheManager: AppImageCache.manager,
                            fit: BoxFit.contain,
                            alignment: AlignmentDirectional.bottomStart.resolve(
                              Directionality.of(context),
                            ),
                            memCacheWidth: (wideW * 0.55 * dpr).round(),
                            fadeInDuration: const Duration(milliseconds: 150),
                            errorWidget: (_, _, _) => const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
