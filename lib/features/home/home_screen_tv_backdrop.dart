// The full-bleed backdrop that follows the focused poster on the TV home.
part of 'home_screen_tv.dart';

/// Title copy for the backdrop info block: genres, year and synopsis.
///
/// Read cheaply — the metadata catalogue's first detail response, never the
/// source match that follows it — and cached per title by the home screen.
class TvBackdropMeta {
  /// Creates the info for one title.
  const TvBackdropMeta({this.genres = const [], this.year, this.description});

  /// Up to the first few genres, in catalogue order.
  final List<String> genres;

  /// Release year, when the catalogue reports one.
  final String? year;

  /// Plain-text synopsis, when the catalogue reports one.
  final String? description;
}

/// The TV home layout: the focused title's backdrop fills the screen, its
/// logo (or title), meta line and synopsis sit top-left, and the rows scroll
/// in the lower part of the screen with the focused row pinned to the top of
/// that area.
///
/// [focused] is fed by the rows as focus moves. The backdrop waits for focus
/// to settle ([_settle]) before switching, then crossfades, so running along a
/// row doesn't flash and load every backdrop on the way.
class TvBackdropStage extends StatefulWidget {
  /// Creates the stage; other TV pages reuse it through [infoBuilder] and
  /// [band].
  const TvBackdropStage({
    super.key,
    required this.focused,
    required this.fallback,
    required this.active,
    required this.metaOf,
    required this.header,
    required this.rows,
    this.infoBuilder,
    this.band,
    @visibleForTesting this.coverProvider = nativeCoverProvider,
  });

  /// The title whose poster currently has focus.
  final ValueListenable<MediaItem?> focused;

  /// Shown until any poster takes focus (the first title on the page).
  final MediaItem? fallback;

  /// False while this catalogue sits offstage in the dual-host stack, so it
  /// doesn't load artwork nobody can see.
  final bool active;

  /// Genres, year and synopsis for a title whose row item lacks them.
  final Future<TvBackdropMeta?> Function(MediaItem) metaOf;

  /// The catalogue tabs strip, drawn above everything at the top.
  final Widget header;

  /// The scrolling rows. Focused posters should reveal at alignment 0 so the
  /// focused row pins to the top of the rows area.
  final Widget rows;

  /// Builds the top-left info for a title in place of Home's
  /// [TvBackdropInfo] (another TV page with its own meta line). Null keeps
  /// Home's info block.
  final Widget Function(MediaItem item, String? logoUrl)? infoBuilder;

  /// Drawn in the row-title band just above the rows (for example a page's
  /// own filter pills over its first row). Null leaves the band to the rows.
  final Widget? band;

  /// Makes the picture for an art address; swapped out in tests.
  final ImageProvider Function(String url, Map<String, String>? headers)
  coverProvider;

  /// How long focus must rest on a poster before the backdrop follows it.
  static const _settle = Duration(milliseconds: 300);

  /// How far the art reaches past the page into the TV shell's top and
  /// right overscan padding.
  static const bleed = 24.0;

  /// Height of a row title band, kept visible above the pinned poster.
  static const rowTitleBand = 46.0;

  @override
  State<TvBackdropStage> createState() => _TvBackdropStageState();
}

/// Tracks the title the backdrop shows and loads its art and logo.
class _TvBackdropStageState extends State<TvBackdropStage> {
  /// Where the info block starts. The catalogue pills sit top-right, so
  /// the title art can start near the top.
  static const double _infoTop = 30;

  /// How long the old picture waits for the full-HD address, and then for the
  /// new picture itself, before moving on without it.
  static const _addressWait = Duration(milliseconds: 1500);
  static const _pictureWait = Duration(seconds: 3);

  /// With nothing on screen yet there is no picture to hold, so the title's
  /// own art comes up almost at once.
  static const _firstAddressWait = Duration(milliseconds: 300);

  MediaItem? _item;
  _BackdropArt? _art;
  String? _logoUrl;
  Timer? _settleTimer;
  Timer? _waitTimer;

  /// Counts art loads, so a slow one for an earlier title is dropped.
  int _artLoad = 0;

  /// The art's box and pixel ratio from the last layout: the picture is loaded
  /// ahead at exactly the size it is drawn.
  Size? _artBox;
  double _dpr = 1;

  @override
  void initState() {
    super.initState();
    widget.focused.addListener(_onFocusMoved);
    _show(widget.focused.value ?? widget.fallback);
  }

  @override
  void didUpdateWidget(TvBackdropStage old) {
    super.didUpdateWidget(old);
    if (old.focused != widget.focused) {
      old.focused.removeListener(_onFocusMoved);
      widget.focused.addListener(_onFocusMoved);
    }
    if (_item == null && widget.fallback != null) _show(widget.fallback);
    if (!old.active && widget.active && _item != null) _loadArtwork(_item!);
  }

  @override
  void dispose() {
    widget.focused.removeListener(_onFocusMoved);
    _settleTimer?.cancel();
    _waitTimer?.cancel();
    super.dispose();
  }

  /// Waits for focus to settle before switching titles, so fast moves
  /// across a row don't flash every backdrop on the way.
  void _onFocusMoved() {
    _settleTimer?.cancel();
    final next = widget.focused.value;
    if (next == null) return;
    _settleTimer = Timer(TvBackdropStage._settle, () {
      if (mounted) _show(next);
    });
  }

  /// Switches the backdrop to [item] and starts loading its art and logo.
  void _show(MediaItem? item) {
    if (item == null || item.url == _item?.url) return;
    setState(() {
      _item = item;
      _logoUrl = sl.isRegistered<TitleLogoService>()
          ? sl<TitleLogoService>().cachedLogoFor(item)
          : null;
      // Offstage: nobody sees a fade, so just take the title's own art.
      if (!widget.active) _art = _ownArt(item);
    });
    if (widget.active) _loadArtwork(item);
  }

  /// Loads the title logo and the backdrop for [item], each on its own.
  void _loadArtwork(MediaItem item) {
    unawaited(_loadLogo(item));
    unawaited(_loadArt(item));
  }

  /// Resolves the title logo; an answer for an item no longer shown is dropped.
  Future<void> _loadLogo(MediaItem item) async {
    if (!sl.isRegistered<TitleLogoService>()) return;
    try {
      final logo = await sl<TitleLogoService>().logoFor(item);
      if (logo == null || !mounted || _item?.url != item.url) return;
      if (logo != _logoUrl) setState(() => _logoUrl = logo);
    } catch (_) {}
  }

  /// Finds the art for [item] and shows it once it is decoded, so the screen
  /// fades one time, straight to the final picture. Fading to the title's own
  /// art first and to the full-HD one a moment later cost weak TVs two
  /// full-screen fades per title.
  Future<void> _loadArt(MediaItem item) async {
    final load = ++_artLoad;
    bool stale() => !mounted || load != _artLoad;

    Future<String?>? lookup;
    String? banner;
    var answered = true;
    if (sl.isRegistered<TitleLogoService>()) {
      // Always ask for TMDB's full-HD backdrop: an AniList banner is a short
      // strip that turns to mush when it fills the top of the screen.
      final pending = lookup = _bannerFor(item);
      answered = await _within(
        pending.then((url) => banner = url),
        _art == null ? _firstAddressWait : _addressWait,
      );
      if (stale()) return;
    }
    await _showArt(_artFor(item, banner), stale);
    if (answered || stale()) return;
    // The full-HD address was slow: swap to it when it does come.
    final late = await lookup;
    if (late == null || late.isEmpty || stale()) return;
    await _showArt(_artFor(item, late), stale);
  }

  /// TMDB's backdrop address for [item]; null when there is none or it fails.
  Future<String?> _bannerFor(MediaItem item) async {
    try {
      return await sl<TitleLogoService>().bannerFor(item);
    } catch (_) {
      return null;
    }
  }

  /// Puts [art] on screen after loading it, keeping the old picture meanwhile.
  Future<void> _showArt(_BackdropArt? art, bool Function() stale) async {
    if (art?.url == _art?.url) return;
    final box = _artBox;
    if (art != null && box != null) {
      await _within(
        precacheImage(
          _backdropProvider(widget.coverProvider, art, box, _dpr),
          context,
          onError: (_, _) {},
        ),
        _pictureWait,
      );
      if (stale()) return;
    }
    setState(() => _art = art);
  }

  /// Waits for [work], at most [limit]; true when it finished in time.
  Future<bool> _within(Future<void> work, Duration limit) {
    final done = Completer<bool>();
    void finish(bool inTime) {
      if (!done.isCompleted) done.complete(inTime);
    }

    _waitTimer?.cancel();
    final timer = _waitTimer = Timer(limit, () => finish(false));
    work.whenComplete(() {
      timer.cancel();
      finish(true);
    });
    return done.future;
  }

  /// The art [item] carries itself, without asking TMDB.
  _BackdropArt? _ownArt(MediaItem item) => _artFor(item, null);

  /// The best art for [item]: [banner], its own wide art, or its cover.
  _BackdropArt? _artFor(MediaItem item, String? banner) {
    final wide = banner ?? item.banner ?? item.landscapePoster;
    // Only the portrait cover is left: show it as soft, dimmed mood
    // rather than a small picture blown up to fill the screen.
    final coverOnly = wide == null || wide.isEmpty;
    final url = coverOnly ? item.cover : wide;
    if (url == null || url.isEmpty) return null;
    return _BackdropArt(url, item.coverHeaders, soft: coverOnly);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        final h = box.maxHeight;
        final rowsTop = h * 0.52;
        final item = _item;
        final art = _art;
        final artBox = Size(
          w * 0.75 + TvBackdropStage.bleed,
          h * 0.72 + TvBackdropStage.bleed,
        );
        _artBox = artBox;
        _dpr = MediaQuery.devicePixelRatioOf(context);
        // Where the art's left edge falls inside the left fade's box. The
        // fade is fully solid up to just past it, so the art never shows a
        // straight cut where it starts, whatever the screen's shape.
        final artEdge = (w * 0.25) / (w + TvBackdropStage.bleed) + 0.01;
        return Stack(
          fit: StackFit.expand,
          // The art and its fades reach past this page's box into the shell's
          // overscan padding, so the backdrop meets the top and right edges.
          clipBehavior: Clip.none,
          children: [
            ColoredBox(color: AppColors.bg),
            // Backdrop art, top-right, crossfading between titles.
            Positioned(
              top: -TvBackdropStage.bleed,
              right: -TvBackdropStage.bleed,
              width: artBox.width,
              height: artBox.height,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 450),
                child: art == null
                    ? const SizedBox.expand(key: ValueKey('tv-backdrop-none'))
                    : _TvBackdropArt(
                        key: ValueKey('tv-backdrop-${art.url}'),
                        image: _backdropProvider(
                          widget.coverProvider,
                          art,
                          artBox,
                          _dpr,
                        ),
                        soft: art.soft,
                        width: artBox.width,
                        height: artBox.height,
                      ),
              ),
            ),
            // Fade the art into the page from the left and from below.
            Positioned(
              top: -TvBackdropStage.bleed,
              right: -TvBackdropStage.bleed,
              left: 0,
              bottom: 0,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        AppColors.bg,
                        AppColors.bg,
                        AppColors.bg.withValues(alpha: 0.82),
                        AppColors.bg.withValues(alpha: 0),
                      ],
                      stops: [0.0, artEdge, artEdge + 0.1, 0.66],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: -TvBackdropStage.bleed,
              right: -TvBackdropStage.bleed,
              left: 0,
              bottom: 0,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        AppColors.bg.withValues(alpha: 0),
                        AppColors.bg.withValues(alpha: 0.95),
                        AppColors.bg,
                      ],
                      stops: const [0.3, 0.62, 0.75],
                    ),
                  ),
                ),
              ),
            ),
            // Title logo / text, meta line and synopsis.
            if (item != null)
              Positioned(
                left: 24,
                top: _infoTop,
                width: w * 0.46,
                height: rowsTop - _infoTop - TvBackdropStage.rowTitleBand,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  layoutBuilder: (current, previous) => Stack(
                    alignment: AlignmentDirectional.topStart,
                    children: [...previous, ?current],
                  ),
                  child: KeyedSubtree(
                    key: ValueKey('tv-backdrop-info-${item.url}'),
                    child:
                        widget.infoBuilder?.call(item, _logoUrl) ??
                        TvBackdropInfo(
                          item: item,
                          logoUrl: _logoUrl,
                          meta: widget.metaOf(item),
                        ),
                  ),
                ),
              ),
            // The rows. The clip reaches up one row-title band so the pinned
            // row's title stays visible while the row above is cut away.
            Positioned(
              top: rowsTop,
              left: 0,
              right: 0,
              bottom: 0,
              child: ClipRect(
                clipper: const _RowsClipper(TvBackdropStage.rowTitleBand),
                child: widget.rows,
              ),
            ),
            if (widget.band != null)
              Positioned(
                top: rowsTop - TvBackdropStage.rowTitleBand,
                left: 0,
                right: 0,
                height: TvBackdropStage.rowTitleBand,
                child: widget.band!,
              ),
            Positioned(top: 0, left: 0, right: 0, child: widget.header),
          ],
        );
      },
    );
  }
}

/// Clips the rows area but lets it paint [top] pixels above its box (the
/// focused row's title) and a little to the left (the peek of the poster
/// before the pinned one).
class _RowsClipper extends CustomClipper<Rect> {
  const _RowsClipper(this.top);

  final double top;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-16, -top, size.width + 16, size.height + 40);

  @override
  bool shouldReclip(_RowsClipper old) => old.top != top;
}

/// The top-left copy for one title: logo art (or the title in large type), a
/// "Type · genres · year" line with the score, and up to four lines of
/// synopsis.
///
/// Other TV pages can swap the meta line ([metaLine]), add a line under it
/// ([extra]) and cap the synopsis ([maxSynopsisLines]).
class TvBackdropInfo extends StatelessWidget {
  /// Creates the info block for [item].
  const TvBackdropInfo({
    super.key,
    required this.item,
    required this.logoUrl,
    required this.meta,
    this.initialMeta,
    this.metaLine,
    this.extra,
    this.maxSynopsisLines = 4,
  });

  /// The title shown.
  final MediaItem item;

  /// The title's logo art, when known.
  final String? logoUrl;

  /// Genres, year and synopsis, loaded on demand.
  final Future<TvBackdropMeta?> meta;

  /// Shown while [meta] is still loading; a page that already holds the
  /// copy passes it here so the first frame is complete.
  final TvBackdropMeta? initialMeta;

  /// Replaces the "Type · genres · year" line when set.
  final String? metaLine;

  /// Drawn between the meta line and the synopsis.
  final Widget? extra;

  /// Most synopsis lines shown; fewer when the space runs out.
  final int maxSynopsisLines;

  /// The kind of title for the meta line: Anime, Movie or Series.
  String get _typeLabel {
    if (item.type == ProviderType.anime) return 'Anime';
    if (item.type == ProviderType.movie) {
      return item.tmdbIsTv ? 'Series' : 'Movie';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          // Compact: the logo labels the title, it does not
          // dominate the info block.
          constraints: const BoxConstraints(maxHeight: 62, maxWidth: 300),
          child: logoUrl != null && logoUrl!.isNotEmpty
              ? CachedNetworkImage(
                  imageUrl: logoUrl!,
                  cacheManager: AppImageCache.manager,
                  fit: BoxFit.contain,
                  alignment: AlignmentDirectional.centerStart.resolve(
                    Directionality.of(context),
                  ),
                  memCacheWidth: (mq.size.width * 0.4 * mq.devicePixelRatio)
                      .round(),
                  fadeInDuration: const Duration(milliseconds: 200),
                  // The text title holds the spot while the logo downloads,
                  // so a slow logo never leaves the title area empty.
                  placeholder: (_, _) => _title(),
                  // Clear the text quickly so it never sits under the logo.
                  fadeOutDuration: const Duration(milliseconds: 150),
                  errorWidget: (_, _, _) => _title(),
                )
              : _title(),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: FutureBuilder<TvBackdropMeta?>(
            future: meta,
            initialData: initialMeta,
            builder: (context, snap) {
              final m = snap.data;
              final genres = (m?.genres.isNotEmpty ?? false)
                  ? m!.genres
                  : item.genres;
              final parts = <String>[
                if (metaLine != null)
                  metaLine!
                else ...[
                  if (_typeLabel.isNotEmpty) _typeLabel,
                  ...genres.take(2),
                  if ((m?.year ?? '').isNotEmpty) m!.year!,
                ],
              ];
              // Catalogue synopses can carry HTML (`<i>`, `<br>`); show text.
              final desc = m?.description
                  ?.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
                  .replaceAll(RegExp(r'<[^>]*>'), '')
                  .replaceAll(RegExp(r'\s+'), ' ')
                  .trim();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (parts.isNotEmpty)
                        Flexible(
                          child: Text(
                            parts.join('  •  '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      if (item.score != null) ...[
                        const SizedBox(width: 12),
                        _TvScoreChip(score: item.score!),
                      ],
                    ],
                  ),
                  if (extra != null) ...[const SizedBox(height: 10), extra!],
                  if (desc != null && desc.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    // As many synopsis lines as fit (up to the cap), so a
                    // two-line title never pushes the copy into the rows.
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, box) {
                          const style = TextStyle(
                            color: Color(0xDBFFFFFF),
                            fontSize: 14,
                            height: 1.45,
                          );
                          final lines = (box.maxHeight / (14 * 1.45))
                              .floor()
                              .clamp(0, maxSynopsisLines);
                          if (lines == 0) return const SizedBox.shrink();
                          return Text(
                            desc,
                            maxLines: lines,
                            overflow: TextOverflow.ellipsis,
                            style: style,
                          );
                        },
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  /// The title as big text, used when there is no logo or it is loading.
  Widget _title() => Align(
    alignment: AlignmentDirectional.bottomStart,
    child: Text(
      item.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppText.largeTitle.copyWith(
        fontSize: 32,
        height: 1.05,
        letterSpacing: -0.6,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}

/// Small rating chip: the 0-100 catalogue score shown out of ten.
class _TvScoreChip extends StatelessWidget {
  const _TvScoreChip({required this.score});

  final int score;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFF5C518),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        (score / 10).toStringAsFixed(1),
        style: const TextStyle(
          color: Colors.black,
          fontSize: 13,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

/// Decode height of a soft (cover-only) backdrop: small enough that
/// stretching it to the screen reads as a blur.
const int _kSoftArtHeight = 28;

/// One backdrop picture: where it is and how it is shown.
class _BackdropArt {
  const _BackdropArt(this.url, this.headers, {required this.soft});

  final String url;
  final Map<String, String>? headers;

  /// A portrait cover standing in for missing backdrop art.
  final bool soft;
}

/// The picture for [art] at the size [box] needs. Used both to load it ahead
/// and to draw it, so the drawn one comes straight from the image cache.
///
/// Decoded by HEIGHT, never upscaling: decoding a wide banner to the box's
/// width left it a few dozen pixels tall before it was stretched back up,
/// which is what made the art look smeared. The soft cover is decoded tiny and
/// stretched, which blurs it for free; a blur filter here was redone by the
/// GPU on every frame, and weak TV chips could not keep up.
ImageProvider _backdropProvider(
  ImageProvider Function(String url, Map<String, String>? headers) cover,
  _BackdropArt art,
  Size box,
  double dpr,
) => ResizeImage(
  // Asked from TMDB at the size the screen needs, not the 4K original.
  cover(tvArtUrl(art.url, art.soft ? 100 : box.width * dpr), art.headers),
  height: art.soft ? _kSoftArtHeight : (box.height * dpr).round(),
);

/// Draws the backdrop picture, dimmed when it is only a soft cover so it reads
/// as mood, not as a small image blown up.
class _TvBackdropArt extends StatelessWidget {
  const _TvBackdropArt({
    super.key,
    required this.image,
    required this.soft,
    required this.width,
    required this.height,
  });

  final ImageProvider image;
  final bool soft;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Image(
      image: image,
      fit: BoxFit.cover,
      alignment: Alignment.topCenter,
      width: width,
      height: height,
      filterQuality: FilterQuality.medium,
      // Dimmed in the draw itself rather than through an Opacity layer.
      opacity: soft ? const AlwaysStoppedAnimation(0.55) : null,
      errorBuilder: (_, _, _) => const SizedBox.expand(),
    );
  }
}
