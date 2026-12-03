import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../core/models/media_item.dart';
import '../../../core/theme/app_colors.dart';

/// Remembers which title's art tints the TV search pages, so the Search,
/// Filters & Genres and Sources pages all share one colour: the show last
/// opened from search, else the first result on screen.
class TvSearchTint {
  TvSearchTint._();

  /// Art URL (and its request headers) that tints the pages now; null
  /// leaves the plain app background.
  static final ValueNotifier<TvSearchTintArt?> art = ValueNotifier(null);

  /// Remembers [item] as the show last selected; its art keeps tinting the
  /// pages until another show is picked.
  static void rememberSelected(MediaItem item) {
    final next = TvSearchTintArt.of(item);
    if (next != null) {
      _pinned = true;
      art.value = next;
    }
  }

  /// Offers [item] (the first result) as the tint, unless a show was picked
  /// since the page opened.
  static void offerFirstResult(MediaItem? item) {
    if (_pinned || item == null) return;
    final next = TvSearchTintArt.of(item);
    if (next != null && next != art.value) art.value = next;
  }

  /// Lets the next first result tint the page again (called when the typed
  /// text changes, so new results bring their own colour).
  static void releasePick() => _pinned = false;

  static bool _pinned = false;
}

/// One piece of art used as the tint: its URL plus the headers some sources
/// need to serve it.
@immutable
class TvSearchTintArt {
  /// Holds [url] and its [headers].
  const TvSearchTintArt(this.url, this.headers);

  /// Picks the cover (small, and usually already cached from the result
  /// card), else the banner; null when the title has neither.
  static TvSearchTintArt? of(MediaItem item) {
    final url = item.cover ?? item.banner;
    if (url == null || url.isEmpty) return null;
    return TvSearchTintArt(url, item.coverHeaders);
  }

  /// Image address.
  final String url;

  /// Request headers for [url], if the source needs them.
  final Map<String, String>? headers;

  @override
  bool operator ==(Object other) =>
      other is TvSearchTintArt && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// Full-page colour wash taken from the current [TvSearchTint] art.
///
/// The art is decoded only 8 px tall and stretched over the page, which
/// gives a soft wash of its colours for almost nothing: no blur filter, no
/// full-size decode. A dark gradient on top keeps text readable. Only this
/// widget rebuilds when the art changes.
class TvSearchBackdropTint extends StatelessWidget {
  /// [strength] is how strongly the colours show (0..1).
  const TvSearchBackdropTint({super.key, this.strength = 0.55});

  /// Opacity of the stretched art under the dark gradient.
  final double strength;

  /// How far the backdrop reaches past the search page into the TV shell's
  /// top and right padding, the same as Home's backdrop.
  static const double bleed = 24;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<TvSearchTintArt?>(
        valueListenable: TvSearchTint.art,
        builder: (context, art, _) {
          return Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: AppColors.bg),
              AnimatedSwitcher(
                duration: Duration(
                  milliseconds: MediaQuery.disableAnimationsOf(context)
                      ? 0
                      : 450,
                ),
                // Stretch to the page: the default layout lets each child
                // take its own size, which left the 8 px art as a dot.
                layoutBuilder: (current, previous) => Stack(
                  fit: StackFit.expand,
                  children: [...previous, ?current],
                ),
                child: art == null
                    ? const SizedBox.expand(key: ValueKey('no-tint'))
                    // Disk-cached and decoded 8 px tall; the image's own
                    // opacity avoids an extra full-screen Opacity layer.
                    : Image(
                        key: ValueKey(art.url),
                        image: ResizeImage(
                          CachedNetworkImageProvider(
                            art.url,
                            headers: art.headers,
                          ),
                          height: 8,
                        ),
                        opacity: AlwaysStoppedAnimation(strength),
                        fit: BoxFit.cover,
                        filterQuality: FilterQuality.low,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => const SizedBox.expand(),
                      ),
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                    colors: [
                      Color(0x8C0B0B0F),
                      Color(0xE60B0B0F),
                      Color(0xF50B0B0F),
                    ],
                    stops: [0.0, 0.55, 1.0],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
