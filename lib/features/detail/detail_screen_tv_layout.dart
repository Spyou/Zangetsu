// Building blocks of the TV detail page: the full-screen backdrop, the title
// logo, the action buttons, the episode cards and the cast / related rows.
part of 'detail_screen.dart';

/// Left and right inset of the TV detail content.
const double _kTvDetailEdge = 48;

/// Width of an episode card on the TV detail page (16:9).
const double _kTvEpisodeCardWidth = 248;

/// How far from a row's edge a focused card may sit before the row slides.
const double _kTvDetailRowEdge = 96;

/// Where a focused row sits on screen, as a fraction of the page height.
const double _kTvDetailRowAlignment = 0.55;

/// The title's wide art behind the whole TV detail page. Uses TMDB's backdrop
/// when there is one, then the source banner, then a blurred cover; shaded on
/// the left and bottom so the text reads, and darkened further as the page
/// scrolls down to the episodes and other rows.
class _TvDetailBackdrop extends StatefulWidget {
  const _TvDetailBackdrop({
    super.key,
    required this.item,
    required this.banner,
    required this.cover,
    required this.headers,
    this.scroll,
    this.edgeFades = true,
  });

  /// The title, used to look up its TMDB backdrop.
  final MediaItem item;

  /// The source's own wide art, or null.
  final String? banner;

  /// The poster, used blurred when there is no wide art at all.
  final String cover;

  /// HTTP headers the source's images need.
  final Map<String, String>? headers;

  /// The page scroll; the art darkens as it moves down. Null for a page
  /// that keeps the art at one shade, like the TV person page.
  final ScrollController? scroll;

  /// Whether the art fades to the page colour on the left and at the bottom.
  /// False leaves it over the whole screen, for a page that dims it evenly
  /// itself, like the TV person page.
  final bool edgeFades;

  @override
  State<_TvDetailBackdrop> createState() => _TvDetailBackdropState();
}

/// Loads the TMDB backdrop once and swaps it in when it arrives.
class _TvDetailBackdropState extends State<_TvDetailBackdrop> {
  String? _tmdbArt;

  /// The art being shown now, and whether it is the blurred cover.
  ({String url, bool blurred})? _art;

  /// The art shown before [_art], kept underneath until [_art] has faded in
  /// so a swap never dips to an empty screen.
  ({String url, bool blurred})? _under;

  @override
  void initState() {
    super.initState();
    if (!sl.isRegistered<TitleLogoService>()) return;
    sl<TitleLogoService>().bannerFor(widget.item).then((url) {
      if (mounted && url != null && url.isNotEmpty) {
        setState(() => _tmdbArt = url);
      }
    }, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final wide = _tmdbArt ?? widget.banner;
    final blurred = wide == null || wide.isEmpty;
    // Asked from TMDB at the size the screen needs, not the 4K original.
    final url = tvArtUrl(
      blurred ? widget.cover : wide,
      blurred ? 100 : size.width * dpr,
    );
    final bg = AppColors.bg;
    if (url.isNotEmpty && url != _art?.url) {
      _under = _art;
      _art = (url: url, blurred: blurred);
    }
    final art = _art;
    final under = _under;
    ImageProvider provider(({String url, bool blurred}) a) => ResizeImage(
      CachedNetworkImageProvider(
        a.url,
        headers: widget.headers,
        cacheManager: AppImageCache.cacheManagerOrDefault,
      ),
      // A cover with no wide art is decoded tiny and stretched, which
      // blurs it without a GPU blur on every frame.
      height: a.blurred ? 28 : (size.height * dpr).round(),
      policy: ResizeImagePolicy.fit,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (under != null)
          Image(
            key: ValueKey('under-${under.url}'),
            image: provider(under),
            fit: BoxFit.cover,
            alignment: Alignment.topCenter,
            filterQuality: FilterQuality.medium,
            opacity: AlwaysStoppedAnimation(under.blurred ? 0.55 : 1),
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const SizedBox.expand(),
          ),
        if (art != null)
          _TvFadeInArt(
            key: ValueKey(art.url),
            image: provider(art),
            maxOpacity: art.blurred ? 0.55 : 1,
            onShown: () {
              if (mounted && _under != null) setState(() => _under = null);
            },
          ),
        if (widget.edgeFades) ...[
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  bg.withValues(alpha: 0.96),
                  bg.withValues(alpha: 0.72),
                  bg.withValues(alpha: 0),
                ],
                stops: const [0, 0.38, 0.72],
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [bg, bg.withValues(alpha: 0)],
                stops: const [0, 0.5],
              ),
            ),
          ),
        ],
        // Darkens with scrolling so the rows below the info read clearly.
        if (widget.scroll case final scroll?)
          AnimatedBuilder(
            animation: scroll,
            builder: (_, _) {
              final offset = scroll.hasClients ? scroll.offset : 0.0;
              final t = (offset / (size.height * 0.5)).clamp(0.0, 1.0);
              return ColoredBox(color: bg.withValues(alpha: 0.72 * t));
            },
          ),
      ],
    );
  }
}

/// Full-screen art that stays invisible until its first frame is decoded,
/// then fades in, even when it was already in memory. The fade drives the
/// image's own opacity, so it adds no extra layer on low-end GPUs.
class _TvFadeInArt extends StatefulWidget {
  const _TvFadeInArt({
    super.key,
    required this.image,
    required this.maxOpacity,
    required this.onShown,
  });

  /// The art to show.
  final ImageProvider image;

  /// Opacity the art ends at (the blurred cover is dimmed).
  final double maxOpacity;

  /// Called once the art is fully shown.
  final VoidCallback onShown;

  @override
  State<_TvFadeInArt> createState() => _TvFadeInArtState();
}

/// Starts the fade when the first frame arrives.
class _TvFadeInArtState extends State<_TvFadeInArt>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  );
  late final Animation<double> _opacity = _fade
      .drive(CurveTween(curve: Curves.easeInOut))
      .drive(Tween(begin: 0, end: widget.maxOpacity));
  bool _started = false;

  /// Fades the art in. Art that was already decoded (a title opened before,
  /// or a source that hands its picture over at once) fades too, so the page
  /// never pops its picture in.
  void _start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _fade.forward().whenComplete(() {
        if (mounted) widget.onShown();
      });
    });
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
    image: widget.image,
    fit: BoxFit.cover,
    alignment: Alignment.topCenter,
    filterQuality: FilterQuality.medium,
    opacity: _opacity,
    frameBuilder: (_, child, frame, _) {
      if (frame != null) _start();
      return child;
    },
    errorBuilder: (_, _, _) => const SizedBox.expand(),
  );
}

/// The title's logo art (TMDB), or its name in large type while the logo
/// loads or when there is none.
class _TvDetailTitle extends StatefulWidget {
  const _TvDetailTitle({required this.item, required this.title});

  /// The title, used to look up its logo.
  final MediaItem item;

  /// The name shown when there is no logo.
  final String title;

  @override
  State<_TvDetailTitle> createState() => _TvDetailTitleState();
}

/// Looks the logo up once, from the cache first.
class _TvDetailTitleState extends State<_TvDetailTitle> {
  String? _logo;

  @override
  void initState() {
    super.initState();
    if (!sl.isRegistered<TitleLogoService>()) return;
    final logos = sl<TitleLogoService>();
    _logo = logos.cachedLogoFor(widget.item);
    if (_logo != null) return;
    logos.logoFor(widget.item).then((url) {
      if (mounted && url != null && url.isNotEmpty) {
        setState(() => _logo = url);
      }
    }, onError: (_) {});
  }

  /// The name in large type.
  Widget _text() => Text(
    widget.title,
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: AppText.largeTitle.copyWith(
      fontSize: 34,
      height: 1.05,
      fontWeight: FontWeight.w800,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final logo = _logo;
    return Semantics(
      header: true,
      label: widget.title,
      child: ExcludeSemantics(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 92, maxWidth: 360),
          child: logo == null
              ? _text()
              : CachedNetworkImage(
                  imageUrl: logo,
                  cacheManager: AppImageCache.cacheManagerOrDefault,
                  fit: BoxFit.contain,
                  alignment: AlignmentDirectional.bottomStart.resolve(
                    Directionality.of(context),
                  ),
                  // Decoded at the size it is shown, not the logo's own size.
                  memCacheWidth: (360 * MediaQuery.devicePixelRatioOf(context))
                      .round(),
                  fadeOutDuration: const Duration(milliseconds: 150),
                  placeholder: (_, _) => _text(),
                  errorWidget: (_, _, _) => _text(),
                ),
        ),
      ),
    );
  }
}

/// A TV detail action: the Play pill, or a round icon button that opens out
/// to show its label while focused. White when focused, glass otherwise.
class _TvDetailAction extends StatelessWidget {
  const _TvDetailAction({
    this.focusKey,
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
    this.active = false,
    this.autofocus = false,
  });

  /// Key for the focusable button itself.
  final Key? focusKey;

  /// The button's icon.
  final IconData icon;

  /// The button's name; always shown on [primary], on focus otherwise.
  final String label;

  /// What OK does.
  final VoidCallback onTap;

  /// The wide Play pill.
  final bool primary;

  /// Tints the icon to show the action is on (in My List, tracked, filtered).
  final bool active;

  /// Takes focus when the page opens.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      key: focusKey,
      autofocus: autofocus,
      variant: TvFocusVariant.none,
      // Bottom-align against the page so focusing an action always shows the
      // page from its top.
      focusScrollAlignment: 1,
      focusScrollCurve: Curves.easeOutCubic,
      focusScrollDuration: const Duration(milliseconds: 420),
      onTap: onTap,
      semanticLabel: label,
      builder: (focused) {
        final fg = focused ? Colors.black : Colors.white;
        final showLabel = primary || focused;
        return AnimatedScale(
          scale: focused ? 1.05 : 1,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            height: 44,
            padding: EdgeInsets.symmetric(horizontal: showLabel ? 20 : 11),
            decoration: BoxDecoration(
              color: focused
                  ? Colors.white
                  : Colors.white.withValues(alpha: primary ? 0.22 : 0.12),
              borderRadius: BorderRadius.circular(22),
              boxShadow: focused
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.4),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : null,
            ),
            child: ExcludeSemantics(
              child: AnimatedSize(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: 22,
                      color: active && !focused ? AppColors.accent : fg,
                    ),
                    if (showLabel) ...[
                      const SizedBox(width: 8),
                      Text(
                        label,
                        style: TextStyle(
                          color: fg,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A small rounded chip on the TV detail page: a season, an episode range or
/// Sub / Dub. White while focused, lighter glass when [selected].
class _TvDetailPill extends StatelessWidget {
  const _TvDetailPill({
    this.focusKey,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  /// Key for the focusable chip itself.
  final Key? focusKey;

  /// The chip's text.
  final String label;

  /// Whether this is the season / range / version being shown.
  final bool selected;

  /// What OK does.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      child: TvFocusable(
        key: focusKey,
        variant: TvFocusVariant.none,
        focusScrollEdgeMargin: _kTvDetailRowEdge,
        focusScrollAlignment: 0.4,
        focusScrollCurve: Curves.easeOutCubic,
        focusScrollDuration: const Duration(milliseconds: 380),
        onTap: onTap,
        semanticLabel: label,
        builder: (focused) => AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: focused
                ? Colors.white
                : Colors.white.withValues(alpha: selected ? 0.22 : 0.08),
            borderRadius: BorderRadius.circular(17),
          ),
          child: ExcludeSemantics(
            child: Text(
              label,
              style: TextStyle(
                color: focused ? Colors.black : Colors.white,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The TV detail page's section pills (Episodes, Cast, Relations) on a dark
/// glass strip, styled like the home's catalogue pills. Moving onto a pill
/// shows its section below; OK does the same.
class _TvDetailSections extends StatelessWidget {
  const _TvDetailSections({
    required this.labels,
    required this.selected,
    required this.onSelect,
  });

  /// One label per section, in order.
  final List<String> labels;

  /// Index of the section shown below.
  final int selected;

  /// Shows section [index].
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(_kTvDetailEdge, 20, 0, 6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(22),
        ),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, label) in labels.indexed)
                Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onFocusChange: (has) {
                    if (has && i != selected) onSelect(i);
                  },
                  child: Semantics(
                    selected: i == selected,
                    child: TvFocusable(
                      key: ValueKey('tv-detail-section-$i'),
                      onTap: () => onSelect(i),
                      variant: TvFocusVariant.none,
                      focusScrollEdgeMargin: _kTvDetailRowEdge,
                      focusScrollAlignment: 0.4,
                      focusScrollCurve: Curves.easeOutCubic,
                      focusScrollDuration: const Duration(milliseconds: 380),
                      semanticLabel: label,
                      // One eased value drives fill, text colour and lift so
                      // focus and selection glide instead of snapping.
                      builder: (focused) => TweenAnimationBuilder<double>(
                        tween: Tween(
                          end: focused ? 1 : (i == selected ? 0.85 : 0),
                        ),
                        duration: const Duration(milliseconds: 280),
                        curve: Curves.easeOutCubic,
                        builder: (context, t, _) => Transform.scale(
                          scale: 1 + 0.06 * (focused ? t : 0),
                          child: Container(
                            height: 34,
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: t),
                              borderRadius: BorderRadius.circular(17),
                            ),
                            child: ExcludeSemantics(
                              child: Text(
                                label,
                                style: TextStyle(
                                  color: Color.lerp(
                                    Colors.white.withValues(alpha: 0.78),
                                    Colors.black,
                                    (t * 1.6).clamp(0.0, 1.0),
                                  ),
                                  fontSize: 14,
                                  fontWeight: i == selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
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
      ),
    );
  }
}

/// One episode as a 16:9 card: its still with the number, title, synopsis
/// and runtime / rating / air date over a shade, a watched mark or progress
/// bar, and a FILLER tag.
class _TvDetailEpisodeCard extends StatelessWidget {
  const _TvDetailEpisodeCard({
    required this.ep,
    required this.epNum,
    required this.title,
    required this.thumbUrl,
    required this.headers,
    required this.filler,
    required this.watched,
    required this.inProgress,
    required this.resume,
    required this.fraction,
  });

  final Episode ep;

  /// The number shown on the card.
  final int epNum;

  /// The episode's own title, without the number.
  final String title;

  /// The episode still, or the show's cover when there is none.
  final String thumbUrl;
  final Map<String, String>? headers;
  final bool filler;
  final bool watched;
  final bool inProgress;

  /// The episode Play continues from.
  final bool resume;

  /// Watched part of an in-progress episode, 0 to 1.
  final double fraction;

  @override
  Widget build(BuildContext context) {
    const height = _kTvEpisodeCardWidth * 9 / 16;
    final unavailable = !ep.available;
    final desc = (ep.description ?? '').trim();
    final meta = unavailable
        ? ep.unavailable!
        : [
            if (ep.runtimeMinutes != null) '${ep.runtimeMinutes} min',
            if (ep.rating != null) '★ ${ep.rating!.toStringAsFixed(1)}',
            if (ep.date != null && ep.date!.trim().isNotEmpty) ep.date!.trim(),
          ].join('   ');
    return SizedBox(
      width: _kTvEpisodeCardWidth,
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: AppColors.surface2),
            if (thumbUrl.isNotEmpty)
              Opacity(
                opacity: watched || unavailable ? 0.5 : 1,
                child: CachedNetworkImage(
                  imageUrl: thumbUrl,
                  cacheManager: AppImageCache.cacheManagerOrDefault,
                  httpHeaders: headers,
                  fit: BoxFit.cover,
                  memCacheWidth:
                      (_kTvEpisodeCardWidth *
                              MediaQuery.devicePixelRatioOf(context))
                          .round(),
                  errorWidget: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.05),
                    Colors.black.withValues(alpha: 0.88),
                  ],
                  stops: const [0.1, 0.85],
                ),
              ),
            ),
            if (filler)
              Positioned(
                top: 8,
                left: 8,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: AppColors.accent.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Text(
                      'FILLER',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 8,
              right: 8,
              child: watched
                  ? const Icon(
                      Icons.check_circle_rounded,
                      color: Colors.white,
                      size: 18,
                    )
                  : Icon(
                      Icons.circle_outlined,
                      color: Colors.white.withValues(alpha: 0.6),
                      size: 18,
                    ),
            ),
            Positioned(
              left: 12,
              right: 12,
              bottom: inProgress ? 12 : 10,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    resume
                        ? '${context.l10n.episodeLabel(epNum).toUpperCase()}  ·  ${context.l10n.continueWatching.toUpperCase()}'
                        : context.l10n.episodeLabel(epNum).toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: resume
                          ? AppColors.accent
                          : Colors.white.withValues(alpha: 0.7),
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (desc.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      desc,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.78),
                        fontSize: 10.5,
                        height: 1.3,
                      ),
                    ),
                  ],
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.6),
                        fontSize: 9.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (inProgress)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _ThumbnailProgressBar(fraction: fraction),
              ),
          ],
        ),
      ),
    );
  }
}

/// The cast as a row of round portraits with name and role; OK opens the
/// person's page when the cast entry links to one.
class _TvDetailCastRow extends StatelessWidget {
  const _TvDetailCastRow({required this.cast, required this.onOpen});

  final List<CastMember> cast;

  /// Opens a person's page.
  final void Function(PersonRef) onOpen;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SizedBox(
      height: 128,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsetsDirectional.only(
          start: _kTvDetailEdge,
          end: _kTvDetailEdge * 2,
          top: 4,
        ),
        itemCount: cast.length,
        separatorBuilder: (_, _) => const SizedBox(width: 18),
        itemBuilder: (context, i) {
          final m = cast[i];
          final ref = m.person;
          final photo = m.photo;
          final role = m.role;
          return TvFocusable(
            key: ValueKey('tv-cast-$i'),
            variant: TvFocusVariant.none,
            focusScrollEdgeMargin: _kTvDetailRowEdge,
            focusScrollAlignment: _kTvDetailRowAlignment,
            focusScrollCurve: Curves.easeOutCubic,
            focusScrollDuration: const Duration(milliseconds: 380),
            onTap: ref == null ? () {} : () => onOpen(ref),
            semanticLabel: role == null || role.isEmpty
                ? m.name
                : '${m.name}, $role',
            builder: (focused) => ExcludeSemantics(
              child: SizedBox(
                width: 84,
                child: Column(
                  children: [
                    AnimatedScale(
                      scale: focused ? 1.08 : 1,
                      duration: const Duration(milliseconds: 160),
                      child: Container(
                        width: 72,
                        height: 72,
                        padding: const EdgeInsets.all(2.5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: focused ? Colors.white : Colors.transparent,
                        ),
                        child: ClipOval(
                          child: photo != null && photo.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: photo,
                                  fit: BoxFit.cover,
                                  memCacheWidth: (72 * dpr).round(),
                                  placeholder: (_, _) =>
                                      ColoredBox(color: AppColors.surface2),
                                  errorWidget: (_, _, _) =>
                                      const _AvatarFallback(),
                                )
                              : const _AvatarFallback(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      m.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (role != null && role.isNotEmpty)
                      Text(
                        role,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.55),
                          fontSize: 10,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Seasons and related titles as a row of posters with their relation
/// ("Sequel", "Season 2") above the name; OK opens the title.
class _TvDetailRelatedRow extends StatelessWidget {
  const _TvDetailRelatedRow({required this.related, required this.onOpen});

  final List<MediaRelation> related;

  /// Opens a related title.
  final void Function(MediaRelation) onOpen;

  @override
  Widget build(BuildContext context) {
    const width = 96.0;
    const height = width * 3 / 2;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SizedBox(
      height: height + 52,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsetsDirectional.only(
          start: _kTvDetailEdge,
          end: _kTvDetailEdge * 2,
          top: 4,
        ),
        itemCount: related.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final r = related[i];
          final cover = r.cover;
          final tag = r.relation;
          return TvFocusable(
            key: ValueKey('tv-rel-$i'),
            variant: TvFocusVariant.none,
            focusScrollEdgeMargin: _kTvDetailRowEdge,
            focusScrollAlignment: _kTvDetailRowAlignment,
            focusScrollCurve: Curves.easeOutCubic,
            focusScrollDuration: const Duration(milliseconds: 380),
            onTap: () => onOpen(r),
            semanticLabel: tag == null || tag.isEmpty
                ? r.title
                : '$tag, ${r.title}',
            builder: (focused) => ExcludeSemantics(
              child: SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedScale(
                      scale: focused ? 1.06 : 1,
                      duration: const Duration(milliseconds: 160),
                      child: Container(
                        width: width,
                        height: height,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: focused ? Colors.white : Colors.transparent,
                            width: 2.5,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: cover != null && cover.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: cover,
                                  fit: BoxFit.cover,
                                  memCacheWidth: (width * dpr).round(),
                                  placeholder: (_, _) =>
                                      ColoredBox(color: AppColors.surface2),
                                  errorWidget: (_, _, _) =>
                                      ColoredBox(color: AppColors.surface2),
                                )
                              : ColoredBox(color: AppColors.surface2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (tag != null && tag.isNotEmpty)
                      Text(
                        tag.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.accent,
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                        ),
                      ),
                    Text(
                      r.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The short synopsis on the first screen: three lines, then a "Show more"
/// pill when the text is longer, which takes you to the Details section.
class _TvDetailSynopsis extends StatelessWidget {
  const _TvDetailSynopsis({required this.text, required this.onShowMore});

  /// The full synopsis; cut to three lines here.
  final String text;

  /// Opens the Details section with the whole text.
  final VoidCallback onShowMore;

  static const _style = TextStyle(
    color: Color(0xEBFFFFFF),
    fontSize: 14,
    height: 1.45,
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: _style),
          maxLines: 3,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final cut = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: _style,
            ),
            if (cut) ...[
              const SizedBox(height: 10),
              TvFocusable(
                key: const ValueKey('tv-detail-more'),
                variant: TvFocusVariant.none,
                // Keeps the page at its top, like the buttons above.
                focusScrollAlignment: 1,
                focusScrollCurve: Curves.easeOutCubic,
                focusScrollDuration: const Duration(milliseconds: 420),
                onTap: onShowMore,
                semanticLabel: 'Show more',
                builder: (focused) => TweenAnimationBuilder<double>(
                  tween: Tween(end: focused ? 1 : 0),
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, _) => Transform.scale(
                    scale: 1 + 0.05 * t,
                    alignment: AlignmentDirectional.centerStart.resolve(
                      Directionality.of(context),
                    ),
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: Color.lerp(
                          Colors.white.withValues(alpha: 0.12),
                          Colors.white,
                          t,
                        ),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: ExcludeSemantics(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Show more',
                              style: TextStyle(
                                color: Color.lerp(
                                  Colors.white,
                                  Colors.black,
                                  t,
                                ),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 18,
                              color: Color.lerp(
                                Colors.white70,
                                Colors.black54,
                                t,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// The Details section at the bottom of the TV detail page: the whole
/// synopsis beside every fact known about the title. One D-pad stop, so the
/// page can scroll to it; "Show more" on the first screen focuses it. While
/// it has focus, Up / Down glide the page a little at a time so long text
/// can be read without jumping past any of it.
class _TvDetailInfo extends StatefulWidget {
  const _TvDetailInfo({
    required this.focusNode,
    required this.scroll,
    required this.synopsis,
    required this.facts,
    this.onUpOut,
  });

  /// The page's scroll, moved in small eased steps while this has focus.
  final ScrollController scroll;

  /// Focus of the section, asked for by "Show more".
  final FocusNode focusNode;

  /// The full synopsis.
  final String synopsis;

  /// Label and value pairs: source, status, year, studio and so on.
  final List<(String, String)> facts;

  /// Up at the section's top: returns true when it moved focus itself (back
  /// to the card focus came from), false to let the D-pad pick.
  final bool Function()? onUpOut;

  @override
  State<_TvDetailInfo> createState() => _TvDetailInfoState();
}

/// Steps the page while the Details section has focus.
class _TvDetailInfoState extends State<_TvDetailInfo> {
  /// How far one press moves the page.
  static const double _step = 150;

  /// Where the page is gliding to, so held keys build on one smooth glide.
  double? _target;

  /// Down / Up while focused: glide the page one step while there is more of
  /// the section to show that way. Up at the section's top lets focus move
  /// back to the rows above.
  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final down = event.logicalKey == LogicalKeyboardKey.arrowDown;
    final up = event.logicalKey == LogicalKeyboardKey.arrowUp;
    if (!down && !up) return KeyEventResult.ignored;
    final ctrl = widget.scroll;
    final box = context.findRenderObject() as RenderBox?;
    if (!ctrl.hasClients || box == null || !box.attached) {
      return KeyEventResult.ignored;
    }
    final pos = ctrl.position;
    final top = box.localToGlobal(Offset.zero).dy;
    final from = _target ?? pos.pixels;
    final double to;
    if (down) {
      if (from >= pos.maxScrollExtent - 0.5) return KeyEventResult.handled;
      to = (from + _step).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    } else {
      // The section's top is already on screen: hand Up to the rows.
      if (top >= 40 && _target == null) {
        return widget.onUpOut?.call() == true
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      to = (from - _step).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    }
    _target = to;
    pos
        .animateTo(
          to,
          duration: const Duration(milliseconds: 360),
          curve: Curves.easeOutCubic,
        )
        .whenComplete(() {
          if (_target == to) _target = null;
        });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final synopsis = widget.synopsis;
    final facts = widget.facts;
    if (synopsis.isEmpty && facts.isEmpty) return const SizedBox.shrink();
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        _kTvDetailEdge - 12,
        26,
        _kTvDetailEdge,
        0,
      ),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: TvFocusable(
          key: const ValueKey('tv-detail-details'),
          focusNode: widget.focusNode,
          variant: TvFocusVariant.none,
          // Lands near the top of the screen so the whole section shows.
          focusScrollAlignment: 0.08,
          focusScrollCurve: Curves.easeOutCubic,
          focusScrollDuration: const Duration(milliseconds: 420),
          onTap: () {},
          semanticLabel: l10n.details,
          builder: (focused) => AnimatedContainer(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: focused ? 0.08 : 0),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.details,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (synopsis.isNotEmpty)
                      Expanded(
                        flex: 3,
                        child: Text(
                          synopsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.9),
                            fontSize: 14,
                            height: 1.55,
                          ),
                        ),
                      ),
                    if (synopsis.isNotEmpty && facts.isNotEmpty)
                      const SizedBox(width: 40),
                    if (facts.isNotEmpty)
                      Expanded(
                        flex: 2,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final (label, value) in facts)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SizedBox(
                                      width: 96,
                                      child: Text(
                                        label,
                                        style: TextStyle(
                                          color: Colors.white.withValues(
                                            alpha: 0.5,
                                          ),
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Text(
                                        value,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Builds [child] only once [delay] has passed on the animation clock. The
/// parts below the first screen mount a moment apart this way, each in a
/// frame of its own, instead of all in the one long frame the page loads in.
/// They start off screen, so nothing is seen popping in.
class _TvLater extends StatefulWidget {
  const _TvLater({required this.delay, required this.child});

  /// How long after this first appears the child is built.
  final Duration delay;

  /// What to build once the delay has passed.
  final Widget child;

  @override
  State<_TvLater> createState() => _TvLaterState();
}

/// Holds the delay clock and whether the child is built yet.
class _TvLaterState extends State<_TvLater>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: widget.delay,
  );
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _clock.forward().whenCompleteOrCancel(() {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _ready ? widget.child : const SizedBox.shrink();
}

/// Rises and fades [child] in, [delay] after it first appears, so the first
/// screen's buttons and lines arrive one after another. Once in, it is a
/// plain child again with no extra layer to draw.
class _TvRise extends StatefulWidget {
  const _TvRise({required this.delay, required this.child});

  /// How long after appearing this starts to rise.
  final Duration delay;

  /// What rises in.
  final Widget child;

  @override
  State<_TvRise> createState() => _TvRiseState();
}

/// Runs the rise once, on first appearance.
class _TvRiseState extends State<_TvRise> with SingleTickerProviderStateMixin {
  static const _rise = Duration(milliseconds: 380);

  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.delay + _rise,
  )..forward();

  late final Animation<double> _t = CurvedAnimation(
    parent: _c,
    curve: Interval(
      widget.delay.inMicroseconds / (widget.delay + _rise).inMicroseconds,
      1,
      curve: Curves.easeOutCubic,
    ),
  );

  late final Animation<Offset> _offset = Tween(
    begin: const Offset(0, 0.35),
    end: Offset.zero,
  ).animate(_t);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _t,
    child: SlideTransition(position: _offset, child: widget.child),
  );
}
