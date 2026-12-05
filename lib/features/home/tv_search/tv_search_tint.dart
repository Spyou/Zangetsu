import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/di/injector.dart';
import '../../../core/metadata/title_logo_service.dart';
import '../../../core/models/media_item.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/tv/tv_art.dart';
import '../../../core/ui/native_cover_provider.dart';

/// Remembers which title's backdrop the TV search pages show, so the Search,
/// Filters & Genres and Sources pages all share one picture: the show last
/// opened from search, else the first result on screen.
class TvSearchTint {
  TvSearchTint._();

  /// Backdrop art shown now; null leaves the plain app background.
  static final ValueNotifier<TvSearchTintArt?> art = ValueNotifier(null);

  /// Remembers [item] as the show last selected; its backdrop stays until
  /// another show is picked.
  static void rememberSelected(MediaItem item) {
    _pinned = true;
    _show(item);
  }

  /// Offers [item] (the first result) as the backdrop, unless a show was
  /// picked since the page opened.
  static void offerFirstResult(MediaItem? item) {
    if (_pinned || item == null) return;
    _show(item);
  }

  /// Lets the next first result change the backdrop again. Called when
  /// Search is pressed: typing or filtering keeps the show last opened.
  static void releasePick() => _pinned = false;

  /// How long focus must rest on a card before the backdrop follows it, so
  /// running along a row doesn't load every backdrop on the way. The same
  /// wait as Home's backdrop.
  static const settle = Duration(milliseconds: 300);

  /// Follows focus: shows [item]'s backdrop once focus has rested on its
  /// card for [settle] (the page owns that timer). Does not pin it, so new
  /// first results can still take over once focus is back on the keyboard.
  static void follow(MediaItem item) => _show(item);

  /// Clears everything, for tests that share this static state.
  @visibleForTesting
  static void reset() {
    _pinned = false;
    _shownKey = null;
    art.value = null;
  }

  static bool _pinned = false;

  /// Key of the title whose art is shown or being looked up.
  static String? _shownKey;

  /// Switches to [item]'s backdrop the way Home does: the title's own wide
  /// banner straight away when it has one, then TMDB's sharper backdrop
  /// (cached after the first time) once it arrives. A title with only a
  /// cover waits for TMDB and shows the cover soft only when TMDB has
  /// nothing. The previous backdrop stays on screen meanwhile.
  static Future<void> _show(MediaItem item) async {
    final key = '${item.sourceId}:${item.id}';
    if (key == _shownKey) return;
    _shownKey = key;
    final own = TvSearchTintArt.of(item);
    if (own != null && !own.coverOnly && own != art.value) art.value = own;
    String? wide;
    if (sl.isRegistered<TitleLogoService>()) {
      try {
        wide = await sl<TitleLogoService>()
            .bannerFor(item)
            .timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    if (_shownKey != key) return;
    final next = wide != null && wide.isNotEmpty
        ? TvSearchTintArt(wide, null)
        : own;
    if (next != art.value) art.value = next;
  }
}

/// One piece of backdrop art: its URL, the headers some sources need to
/// serve it, and whether it is only a portrait cover standing in for a
/// missing backdrop.
@immutable
class TvSearchTintArt {
  /// Holds [url] and its [headers].
  const TvSearchTintArt(this.url, this.headers, {this.coverOnly = false});

  /// The title's own wide banner, else its cover (shown soft); null when
  /// the title has neither.
  static TvSearchTintArt? of(MediaItem item) {
    final wide = item.banner ?? item.landscapePoster;
    if (wide != null && wide.isNotEmpty) {
      return TvSearchTintArt(wide, item.coverHeaders);
    }
    final cover = item.cover;
    if (cover == null || cover.isEmpty) return null;
    return TvSearchTintArt(cover, item.coverHeaders, coverOnly: true);
  }

  /// Image address.
  final String url;

  /// Request headers for [url], if the source needs them.
  final Map<String, String>? headers;

  /// True when [url] is a portrait cover, shown softened as mood rather than
  /// as a small picture blown up.
  final bool coverOnly;

  @override
  bool operator ==(Object other) =>
      other is TvSearchTintArt && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// The search pages' backdrop, drawn like Home's.
///
/// On the Search page the current [TvSearchTint] art sits in the top-right
/// of the screen and fades smoothly into the page towards the left and the
/// bottom, the same shape as Home's backdrop, with no tint over the rest of
/// the screen. Option pages drawn over it, like Sources and Filters & Genres
/// ([dimmed]), show the art across the whole screen with a light fake blur
/// (decoded small and stretched, no blur filter) under a see-through dark
/// layer, so it still shows through. Crossfades when the title changes.
///
/// Only this widget rebuilds when the art changes.
class TvSearchBackdropTint extends StatelessWidget {
  /// Creates the backdrop.
  const TvSearchBackdropTint({super.key, this.dimmed = false});

  /// Draws the softened, darker full-screen version for option pages.
  final bool dimmed;

  /// How far the backdrop reaches past the search page into the TV shell's
  /// top and right padding, the same as Home's backdrop.
  static const double bleed = 24;

  /// Share of the screen's width and height the art covers on Search, the
  /// same as Home's backdrop.
  static const double _artWidth = 0.72;
  static const double _artHeight = 0.72;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, box) => dimmed
            ? _blurred(box.maxWidth, box.maxHeight)
            : _homeStyle(box.maxWidth, box.maxHeight),
      ),
    );
  }

  /// Search: the art top-right, faded into the page like Home.
  Widget _homeStyle(double w, double h) {
    final artW = w * _artWidth;
    final artH = h * _artHeight;
    // The fade is solid up to just past the art's left edge, so the art
    // never shows a straight cut where it starts.
    final edge = 1 - _artWidth + 0.01;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: AppColors.bg),
        Positioned(
          top: 0,
          right: 0,
          width: artW,
          height: artH,
          child: _LoadedBackdrop(width: artW, height: artH),
        ),
        IgnorePointer(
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
                stops: [0.0, edge, edge + 0.1, 0.66],
              ),
            ),
          ),
        ),
        IgnorePointer(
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
      ],
    );
  }

  /// Option pages: the whole screen, lightly blurred and dimmed.
  Widget _blurred(double w, double h) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: AppColors.bg),
        _LoadedBackdrop(width: w, height: h, blur: true),
        ColoredBox(color: AppColors.bg.withValues(alpha: 0.5)),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: _easedFade(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                from: 0.6,
                until: 0.55,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// A fade of the page colour from [from] opacity at [begin] to clear at
  /// [until] of the way to [end], eased (smoothstep) over many stops so it
  /// shows no band or edge.
  static LinearGradient _easedFade({
    required Alignment begin,
    required Alignment end,
    required double from,
    required double until,
  }) {
    const steps = 12;
    final colors = <Color>[];
    final stops = <double>[];
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final eased = 1 - t * t * (3 - 2 * t);
      colors.add(AppColors.bg.withValues(alpha: from * eased));
      stops.add(t * until);
    }
    return LinearGradient(begin: begin, end: end, colors: colors, stops: stops);
  }
}

/// Decode height of a portrait cover standing in for backdrop art: small
/// enough that stretching it reads as a soft blur, with no blur filter.
const int _kSoftArtHeight = 28;

/// Shows the [TvSearchTint] art, but swaps to new art only once its picture
/// has loaded, so the previous backdrop stays up while the next one loads
/// instead of the page going blank or showing a placeholder.
class _LoadedBackdrop extends StatefulWidget {
  const _LoadedBackdrop({
    required this.width,
    required this.height,
    this.blur = false,
  });

  final double width;
  final double height;

  /// Shows the art lightly blurred (option pages).
  final bool blur;

  @override
  State<_LoadedBackdrop> createState() => _LoadedBackdropState();
}

class _LoadedBackdropState extends State<_LoadedBackdrop> {
  /// Art on screen now.
  TvSearchTintArt? _shown;

  /// Art being loaded to replace [_shown].
  ImageStream? _loading;
  ImageStreamListener? _listener;

  @override
  void initState() {
    super.initState();
    TvSearchTint.art.addListener(_onArt);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_shown == null && _loading == null) _onArt();
  }

  @override
  void dispose() {
    TvSearchTint.art.removeListener(_onArt);
    _stopLoading();
    super.dispose();
  }

  void _stopLoading() {
    final l = _listener;
    if (l != null) _loading?.removeListener(l);
    _loading = null;
    _listener = null;
  }

  /// Starts loading the new art; it replaces the shown art once ready.
  void _onArt() {
    if (!mounted) return;
    final next = TvSearchTint.art.value;
    _stopLoading();
    if (next == _shown) return;
    if (next == null) {
      setState(() => _shown = null);
      return;
    }
    final stream = _BackdropArt.providerFor(
      next,
      widget.width,
      widget.height,
      MediaQuery.devicePixelRatioOf(context),
      blur: widget.blur,
    ).resolve(createLocalImageConfiguration(context));
    final listener = ImageStreamListener(
      (_, _) {
        _stopLoading();
        if (mounted) setState(() => _shown = next);
      },
      // A picture that fails to load leaves the previous backdrop up.
      onError: (_, _) => _stopLoading(),
    );
    _loading = stream;
    _listener = listener;
    stream.addListener(listener);
  }

  @override
  Widget build(BuildContext context) {
    final art = _shown;
    return AnimatedSwitcher(
      duration: Duration(
        milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 450,
      ),
      layoutBuilder: (current, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?current]),
      child: art == null
          ? const SizedBox.expand(key: ValueKey('no-backdrop'))
          : _BackdropArt(
              key: ValueKey(art.url),
              art: art,
              width: widget.width,
              height: widget.height,
              blur: widget.blur,
            ),
    );
  }
}

/// The backdrop picture, decoded at the box's height (never upscaled) so
/// wide art keeps its detail; a portrait cover is decoded tiny and dimmed so
/// it reads as mood.
class _BackdropArt extends StatelessWidget {
  const _BackdropArt({
    super.key,
    required this.art,
    required this.width,
    required this.height,
    this.blur = false,
  });

  final TvSearchTintArt art;
  final double width;
  final double height;

  /// Decodes the art at a quarter of the screen's height and stretches it
  /// back up: a light blur with no blur filter, cheap on weak TVs.
  final bool blur;

  /// The image for [art] in a [width] x [height] box, the same one the
  /// backdrop draws, so loading it ahead fills the image cache for the draw.
  static ImageProvider providerFor(
    TvSearchTintArt art,
    double width,
    double height,
    double dpr, {
    bool blur = false,
  }) {
    final soft = art.coverOnly;
    return ResizeImage(
      // Asked from TMDB at the size the screen needs, not the 4K original.
      nativeCoverProvider(
        tvArtUrl(art.url, soft ? 100 : (blur ? 780 : width * dpr)),
        art.headers,
      ),
      height: soft
          ? _kSoftArtHeight
          : (height * dpr / (blur ? 4 : 1)).round(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final soft = art.coverOnly;
    return Image(
      image: providerFor(art, width, height, dpr, blur: blur),
      fit: BoxFit.cover,
      alignment: Alignment.topCenter,
      width: width,
      height: height,
      filterQuality: soft ? FilterQuality.low : FilterQuality.medium,
      // Dimmed in the draw itself rather than through an Opacity layer.
      opacity: soft ? const AlwaysStoppedAnimation(0.55) : null,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => const SizedBox.expand(),
    );
  }
}
