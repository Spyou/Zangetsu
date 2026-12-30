import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'tile_decoder.dart';
import 'tile_pyramid.dart';

/// Draws a page from tiles: a coarse base layer, with sharper tiles over it
/// for whatever is on screen.
///
/// When tiling is not possible — an old Android, a format the platform
/// declines, an unreadable file — this builds [fallbackBuilder] instead and
/// never shows anything of its own. Half a tiled page is worse than none.
class TiledPageImage extends StatefulWidget {
  const TiledPageImage({
    super.key,
    required this.path,
    required this.imageWidth,
    required this.imageHeight,
    required this.decoder,
    required this.fallbackBuilder,
    this.placeholder,
  });

  final String path;
  final int imageWidth;
  final int imageHeight;
  final TileSource decoder;
  final Widget Function() fallbackBuilder;

  /// The page as it was already on screen, kept there until the sharp tiles for
  /// what is visible are in. Without it, zooming in on a page went black until
  /// the first tile landed, then blurry until the rest did.
  final ImageProvider? placeholder;

  @override
  State<TiledPageImage> createState() => _TiledPageImageState();
}

class _TiledPageImageState extends State<TiledPageImage> {
  late final TilePyramid _pyramid = TilePyramid(
    imageWidth: widget.imageWidth,
    imageHeight: widget.imageHeight,
  );

  final _tiles = <TileSpec, TileImage>{};
  bool _failed = false;
  bool _baseRequested = false;
  bool _refining = false;
  bool _refinePending = false;

  /// Whether the visible part has had its sharp tiles; the placeholder is done.
  bool _sharp = false;

  /// The scrollable this page sits in. Refinement is driven from here rather
  /// than from rebuilds: a sliver TRANSLATES its children while you scroll, it
  /// does not rebuild them, so a post-frame callback in [build] only ran when
  /// something else happened to rebuild the page — a tap on the reader chrome,
  /// say. That is the "blurry until I touch it" bug: the sharp tiles were
  /// never asked for until you interacted.
  ScrollPosition? _position;
  Timer? _refineTimer;

  @override
  void initState() {
    super.initState();
    if (!widget.decoder.available) _failed = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_failed) return;
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _position)) return;
    _position?.removeListener(_onScroll);
    _position = position;
    _position?.addListener(_onScroll);
  }

  void _onScroll() {
    _refinePending = true;
    _scheduleRefine();
  }

  void _scheduleRefine() {
    // Throttle without restarting: continuous scrolling must still get detail.
    if (_refineTimer?.isActive ?? false) return;
    _refineTimer = Timer(const Duration(milliseconds: 40), () {
      if (mounted) _refineForViewport();
    });
  }

  @override
  void dispose() {
    _refineTimer?.cancel();
    _position?.removeListener(_onScroll);
    for (final tile in _tiles.values) {
      tile.dispose();
    }
    _tiles.clear();
    widget.decoder.release(widget.path);
    super.dispose();
  }

  Future<void> _requestBase() async {
    if (_baseRequested) return;
    _baseRequested = true;
    final tile = await widget.decoder.decode(widget.path, _pyramid.baseTile);
    if (!mounted) {
      tile?.dispose();
      return;
    }
    if (tile == null) {
      // The base layer is the proof that this page can tile at all. If it
      // cannot be had, this page uses the old path entirely.
      setState(() => _failed = true);
      return;
    }
    setState(() => _tiles[tile.spec] = tile);
    _refineForViewport();
  }

  /// The part of this page currently on screen, in full-image pixels.
  ///
  /// The page lives inside a sliver, so the widget cannot know what part of
  /// itself is visible without asking the viewport it sits in.
  Rect? _sourceBand({double viewportMargin = 0}) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || box.size.isEmpty) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;

    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null) return null;
    final offsetToTop =
        viewport.getOffsetToReveal(box, 0.0).offset -
        scrollable.position.pixels;
    final screenHeight = scrollable.position.viewportDimension;

    // Where the page's own top sits relative to the screen, converted back
    // into image pixels.
    final pxPerImagePx = box.size.height / widget.imageHeight;
    if (pxPerImagePx <= 0) return null;
    final topImagePx = (-offsetToTop) / pxPerImagePx;
    final heightImagePx = screenHeight / pxPerImagePx;

    return Rect.fromLTWH(
      0,
      topImagePx - heightImagePx * viewportMargin,
      widget.imageWidth.toDouble(),
      heightImagePx * (1 + 2 * viewportMargin),
    ).intersect(
      Rect.fromLTWH(
        0,
        0,
        widget.imageWidth.toDouble(),
        widget.imageHeight.toDouble(),
      ),
    );
  }

  /// Asks for sharp tiles covering what is on screen, and drops tiles for
  /// what is not. The base layer is never dropped — it is what stops the page
  /// going blank.
  Future<void> _refineForViewport() async {
    if (_failed || !mounted) return;
    if (_refining) {
      _refinePending = true;
      return;
    }
    _refining = true;
    _refinePending = false;
    try {
      final visible = _sourceBand();
      final band = _sourceBand(viewportMargin: 0.75);
      if (visible == null || band == null || band.isEmpty) return;
      final retained = _sourceBand(viewportMargin: 1.25) ?? band;

      final box = context.findRenderObject() as RenderBox?;
      if (box == null) return;
      // box.size is in LOGICAL pixels and imageWidth is in IMAGE pixels, so
      // the ratio between them is short by the device pixel ratio. Without it
      // a 2.75x screen picks a sample 2.75x too coarse and the page is drawn
      // at roughly a quarter of the resolution it is displayed at — which
      // looks like a big memory win and is really just a blurrier page.
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final scale = box.size.width * dpr / widget.imageWidth;
      final sample = _pyramid.sampleFor(scale);

      // Visible detail first; the off-screen margin must not delay reading.
      final wanted = {
        ..._pyramid.tilesFor(visible, sample),
        ..._pyramid.tilesFor(band, sample),
      };

      // Rebuild the painter when evicting, before it can draw released images.
      final base = _pyramid.baseTile;
      final stale = _tiles.keys
          .where(
            (spec) =>
                spec != base &&
                (spec.sample != sample || !spec.source.overlaps(retained)),
          )
          .toList();
      if (stale.isNotEmpty) {
        setState(() {
          for (final spec in stale) {
            _tiles.remove(spec)?.dispose();
          }
        });
      }

      for (final spec in wanted) {
        if (_refinePending) break;
        if (_tiles.containsKey(spec)) continue;
        final tile = await widget.decoder.decode(widget.path, spec);
        if (tile == null) continue;
        if (!mounted || _tiles.containsKey(spec)) {
          tile.dispose();
          if (!mounted) return;
          continue;
        }
        setState(() => _tiles[spec] = tile);
      }
      if (mounted && !_sharp && !_refinePending) {
        setState(() => _sharp = true);
      }
    } finally {
      _refining = false;
      if (mounted && _refinePending) {
        // A decode already yielded to the platform; catch up without another delay.
        scheduleMicrotask(_refineForViewport);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.fallbackBuilder();

    if (!_baseRequested) {
      // Off the build phase.
      WidgetsBinding.instance.addPostFrameCallback((_) => _requestBase());
    }

    return AspectRatio(
      aspectRatio: widget.imageWidth / widget.imageHeight,
      child: CustomPaint(
        painter: _TilePainter(
          tiles: _tiles.values.toList(growable: false),
          imageWidth: widget.imageWidth.toDouble(),
          imageHeight: widget.imageHeight.toDouble(),
        ),
        child: _sharp || widget.placeholder == null
            ? null
            : Image(image: widget.placeholder!, fit: BoxFit.fill),
      ),
    );
  }
}

/// Paints tiles coarsest-first, so a sharper tile always lands on top of the
/// blurry one it replaces rather than the other way round.
class _TilePainter extends CustomPainter {
  _TilePainter({
    required this.tiles,
    required this.imageWidth,
    required this.imageHeight,
  });

  final List<TileImage> tiles;
  final double imageWidth;
  final double imageHeight;

  @override
  void paint(Canvas canvas, Size size) {
    if (tiles.isEmpty) return;
    final sorted = [...tiles]
      ..sort((a, b) => b.spec.sample.compareTo(a.spec.sample));
    final scaleX = size.width / imageWidth;
    final scaleY = size.height / imageHeight;
    final paint = Paint()..filterQuality = FilterQuality.low;

    for (final tile in sorted) {
      final src = Rect.fromLTWH(
        0,
        0,
        tile.image.width.toDouble(),
        tile.image.height.toDouble(),
      );
      final dst = Rect.fromLTRB(
        tile.spec.source.left * scaleX,
        tile.spec.source.top * scaleY,
        tile.spec.source.right * scaleX,
        tile.spec.source.bottom * scaleY,
      );
      canvas.drawImageRect(tile.image, src, dst, paint);
    }
  }

  @override
  bool shouldRepaint(_TilePainter old) =>
      !listEquals(old.tiles, tiles) ||
      old.imageWidth != imageWidth ||
      old.imageHeight != imageHeight;
}
