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
  /// running along a row doesn't load every backdrop on the way.
  static const settle = Duration(milliseconds: 330);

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

  /// Switches to [item]'s backdrop. TMDB's wide backdrop is asked for first
  /// (cached after the first time), like Home; if it is not there quickly,
  /// the title's own banner or cover is used instead.
  static Future<void> _show(MediaItem item) async {
    final key = '${item.sourceId}:${item.id}';
    if (key == _shownKey) return;
    _shownKey = key;
    String? wide;
    if (sl.isRegistered<TitleLogoService>()) {
      try {
        wide = await sl<TitleLogoService>()
            .bannerFor(item)
            .timeout(const Duration(milliseconds: 400));
      } catch (_) {}
    }
    if (_shownKey != key) return;
    final next = wide != null && wide.isNotEmpty
        ? TvSearchTintArt(wide, null)
        : TvSearchTintArt.of(item);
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

/// The search pages' backdrop, drawn like Home's: the current
/// [TvSearchTint] art in the top-right, fading smoothly into the page from
/// the left and from below, and crossfading when the title changes.
///
/// Only this widget rebuilds when the art changes.
class TvSearchBackdropTint extends StatelessWidget {
  /// Creates the backdrop; [blurred] softens it for the Sources and
  /// Filters & Genres pages.
  const TvSearchBackdropTint({super.key, this.blurred = false});

  /// Shows the art lightly blurred and a little darker, so a page full of
  /// cards stays readable while the picture still shows through.
  final bool blurred;

  /// How far the backdrop reaches past the search page into the TV shell's
  /// top and right padding, the same as Home's backdrop.
  static const double bleed = 24;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth;
          final h = box.maxHeight;
          final artW = w * 0.75;
          final artH = h * 0.72;
          // Where the art's left edge falls across the page; the fade is
          // solid up to just past it, so the art never shows a straight cut.
          final artEdge = (w - artW) / w + 0.01;
          return Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: AppColors.bg),
              Positioned(
                top: 0,
                right: 0,
                width: artW,
                height: artH,
                child: ValueListenableBuilder<TvSearchTintArt?>(
                  valueListenable: TvSearchTint.art,
                  builder: (context, art, _) => AnimatedSwitcher(
                    duration: Duration(
                      milliseconds: MediaQuery.disableAnimationsOf(context)
                          ? 0
                          : 450,
                    ),
                    layoutBuilder: (current, previous) => Stack(
                      fit: StackFit.expand,
                      children: [...previous, ?current],
                    ),
                    child: art == null
                        ? const SizedBox.expand(key: ValueKey('no-backdrop'))
                        : _BackdropArt(
                            key: ValueKey(art.url),
                            art: art,
                            blurred: blurred,
                            width: artW,
                            height: artH,
                          ),
                  ),
                ),
              ),
              // Fade the art into the page from the left and from below.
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
                      stops: [0.0, artEdge, artEdge + 0.1, 0.66],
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
              if (blurred)
                ColoredBox(color: AppColors.bg.withValues(alpha: 0.3)),
            ],
          );
        },
      ),
    );
  }
}

/// Decode height of a portrait cover standing in for backdrop art: small
/// enough that stretching it reads as a soft blur, with no blur filter.
const int _kSoftArtHeight = 28;

/// Decode height of lightly blurred art: stretched about six times, it
/// reads as a gentle blur while the picture stays clear. A real blur filter
/// is redone by the GPU every frame and weak TV chips cannot keep up.
const int _kBlurredArtHeight = 96;

/// The backdrop picture, decoded at the box's height (never upscaled) so
/// wide art keeps its detail; a portrait cover is decoded tiny and dimmed so
/// it reads as mood.
class _BackdropArt extends StatelessWidget {
  const _BackdropArt({
    super.key,
    required this.art,
    required this.blurred,
    required this.width,
    required this.height,
  });

  final TvSearchTintArt art;
  final bool blurred;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final soft = art.coverOnly;
    return Image(
      image: ResizeImage(
        // Asked from TMDB at the size the screen needs, not the 4K original.
        nativeCoverProvider(
          tvArtUrl(art.url, soft || blurred ? 300 : width * dpr),
          art.headers,
        ),
        height: soft
            ? _kSoftArtHeight
            : blurred
            ? _kBlurredArtHeight
            : (height * dpr).round(),
      ),
      fit: BoxFit.cover,
      alignment: Alignment.topCenter,
      width: width,
      height: height,
      filterQuality: soft || blurred ? FilterQuality.low : FilterQuality.medium,
      // Dimmed in the draw itself rather than through an Opacity layer.
      opacity: soft ? const AlwaysStoppedAnimation(0.55) : null,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => const SizedBox.expand(),
    );
  }
}
