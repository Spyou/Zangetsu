import 'dart:math';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../cache/app_image_cache.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// The square logo that identifies a source in a list.
///
/// One widget for every screen that lists sources, so they cannot drift apart:
/// the picker, the Sources screen, each ecosystem's own screen and the browse
/// lists all draw the same tile. [icon] is a URL; when there is none, or it is
/// still loading, or it fails, the tile falls back to the source's first
/// letter on a plate.
class SourceIconTile extends StatelessWidget {
  const SourceIconTile({
    super.key,
    required this.name,
    this.icon,
    this.size = 30,
    this.round = false,
  });

  /// Display name. Only its first letter is used, for the fallback.
  final String name;

  /// URL of the source's logo, when the catalogue or repo index named one.
  final String? icon;

  final double size;

  /// Draw it as a circle.
  final bool round;

  bool get _hasIcon => icon != null && icon!.isNotEmpty;

  double get _radius => round ? size / 2 : size * 0.3;

  String get _initial {
    final n = name.trim();
    return n.isEmpty ? '?' : n.characters.first.toUpperCase();
  }

  /// Carries its own plate and centring rather than leaning on the outer box:
  /// this is ALSO handed to CachedNetworkImage as placeholder and errorWidget,
  /// and there it sits in a bare box that aligns top-left and paints nothing —
  /// a source whose icon url 404s drew a bare letter in the corner.
  Widget get _letterTile => Container(
    decoration: BoxDecoration(
      color: AppColors.surface2,
      borderRadius: BorderRadius.circular(_radius),
    ),
    alignment: Alignment.center,
    child: Text(
      _initial,
      style: AppText.headline.copyWith(
        color: AppColors.textSecondary,
        fontSize: size * 0.47,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        // No plate under a real icon. Extension logos ship with a pixel or two
        // of transparent margin, so the plate showed through as a grey frame
        // around every one of them; the letter carries its own plate instead.
        // A round one keeps it: a logo that isn't square needs the circle.
        color: _hasIcon && !round ? Colors.transparent : AppColors.surface2,
        borderRadius: BorderRadius.circular(_radius),
      ),
      alignment: Alignment.center,
      child: !_hasIcon
          ? _letterTile
          : ClipRRect(
              borderRadius: BorderRadius.circular(_radius),
              child: CachedNetworkImage(
                imageUrl: icon!,
                cacheManager: AppImageCache.manager,
                width: size,
                height: size,
                // contain, NOT cover: these are logos, and a good share of
                // them are wide wordmarks. cover cropped those to their middle
                // — 4K HDHUB came out as a sliver of letters with both ends
                // cut off. contain shrinks a wide logo instead of beheading
                // it; square icons look the same either way.
                fit: BoxFit.contain,
                // Width only: setting both cache dimensions would decode to
                // those exact pixels and squash wide logos square before
                // contain ever sees them.
                memCacheWidth: (size * 3).round(),
                imageBuilder: !round
                    ? null
                    : (_, image) => _TrimmedLogo(
                        url: icon!,
                        // The same decode as above, so it isn't done twice.
                        image: ResizeImage.resizeIfNeeded(
                          (size * 3).round(),
                          null,
                          image,
                        ),
                        loading: _letterTile,
                      ),
                placeholder: (context, url) => _letterTile,
                errorWidget: (context, url, error) => _letterTile,
              ),
            ),
    );
  }
}

/// How much to enlarge a logo so its empty border falls outside the tile.
/// [rgba] is the decoded picture. The smallest of the four margins counts, so
/// nothing drawn is cut off by it.
@visibleForTesting
double logoZoom(ByteData rgba, int width, int height) {
  var left = width, top = height, right = -1, bottom = -1;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      // Half see-through or less is a shadow, not the logo.
      if (rgba.getUint8((y * width + x) * 4 + 3) <= 128) continue;
      left = min(left, x);
      right = max(right, x);
      top = min(top, y);
      bottom = max(bottom, y);
    }
  }
  if (right < 0) return 1;
  // `contain` leaves the short side of a wide logo free as well.
  final side = max(width, height);
  final margin = min(
    min(left, width - 1 - right) + (side - width) / 2,
    min(top, height - 1 - bottom) + (side - height) / 2,
  );
  // A tiny mark in a big empty picture stays small rather than blurry.
  return min(side / (side - 2 * margin), 1.6);
}

/// A logo without the empty border app icons ship with, which showed as a
/// square floating inside the circle.
class _TrimmedLogo extends StatefulWidget {
  const _TrimmedLogo({
    required this.url,
    required this.image,
    required this.loading,
  });

  final String url;
  final ImageProvider image;
  final Widget loading;

  @override
  State<_TrimmedLogo> createState() => _TrimmedLogoState();
}

class _TrimmedLogoState extends State<_TrimmedLogo> {
  /// By url, so each logo is measured once.
  static final _zooms = <String, double>{};

  ImageStream? _stream;
  late final _listener = ImageStreamListener(
    _measure,
    onError: (_, _) => _done(widget.url, 1),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _listen();
  }

  @override
  void didUpdateWidget(_TrimmedLogo old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _listen();
  }

  void _listen() {
    _stream?.removeListener(_listener);
    _stream = null;
    if (_zooms.containsKey(widget.url)) return;
    _stream = widget.image.resolve(createLocalImageConfiguration(context))
      ..addListener(_listener);
  }

  Future<void> _measure(ImageInfo info, bool _) async {
    final url = widget.url;
    if (_zooms.containsKey(url)) return info.dispose();
    var zoom = 1.0;
    try {
      final image = info.image;
      final data = await image.toByteData();
      if (data != null) zoom = logoZoom(data, image.width, image.height);
    } catch (_) {
      // Shown as it is.
    } finally {
      info.dispose();
    }
    _done(url, zoom);
  }

  void _done(String url, double zoom) {
    _zooms[url] = zoom;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final zoom = _zooms[widget.url];
    if (zoom == null) return widget.loading;
    return Transform.scale(
      scale: zoom,
      child: Image(image: widget.image, fit: BoxFit.contain),
    );
  }
}
