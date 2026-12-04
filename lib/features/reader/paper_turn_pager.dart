import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show PaintingContext, PaintingContextCallback;

/// Paints a curved paper fold over the two pages already laid out by PageView.
class PaperTurnPager extends StatefulWidget {
  const PaperTurnPager({
    super.key,
    required this.controller,
    required this.enabled,
    this.reverse = false,
    this.physics,
    this.pageViewKey,
    required this.pageCount,
    required this.itemCount,
    required this.onPageChanged,
    required this.itemBuilder,
  });

  final PageController controller;
  final bool enabled;
  final bool reverse;
  final ScrollPhysics? physics;
  final Key? pageViewKey;
  final int pageCount;
  final int itemCount;
  final ValueChanged<int> onPageChanged;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<PaperTurnPager> createState() => _PaperTurnPagerState();
}

class _PaperTurnPagerState extends State<PaperTurnPager> {
  int? _origin;
  int? _pointer;
  final _fingerY = ValueNotifier(0.5);

  @override
  void dispose() {
    _fingerY.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (notification is ScrollStartNotification && metrics is PageMetrics) {
      _origin = metrics.page?.round();
    } else if (notification is ScrollEndNotification) {
      _origin = null;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final mirrored =
          widget.reverse != (Directionality.of(context) == TextDirection.rtl);
      final motion = Listenable.merge([widget.controller, _fingerY]);
      void trackFinger(PointerEvent event) {
        if (event.pointer != _pointer) return;
        _fingerY.value = (event.localPosition.dy / constraints.maxHeight).clamp(
          0.0,
          1.0,
        );
      }

      void releaseFinger(PointerEvent event) {
        if (event.pointer == _pointer) _pointer = null;
      }

      return Listener(
        onPointerDown: widget.enabled
            ? (event) {
                _pointer ??= event.pointer;
                trackFinger(event);
              }
            : null,
        onPointerMove: widget.enabled ? trackFinger : null,
        onPointerUp: releaseFinger,
        onPointerCancel: releaseFinger,
        child: NotificationListener<ScrollNotification>(
          onNotification: widget.enabled ? _onScroll : (_) => false,
          child: PageView.custom(
            key: widget.pageViewKey,
            controller: widget.controller,
            reverse: widget.reverse,
            physics: widget.physics,
            dragStartBehavior: widget.enabled
                ? DragStartBehavior.down
                : DragStartBehavior.start,
            onPageChanged: widget.onPageChanged,
            childrenDelegate: SliverChildBuilderDelegate(
              (context, index) => !widget.enabled
                  ? widget.itemBuilder(context, index)
                  : AnimatedBuilder(
                      animation: motion,
                      // Cache artwork before translating, so the cached paint bounds
                      // stay on the page instead of moving outside its sliver slot.
                      child: RepaintBoundary(
                        child: widget.itemBuilder(context, index),
                      ),
                      builder: (context, child) {
                        final page = widget.controller.page;
                        final origin = _origin;
                        _PaperFold? fold;
                        var shift = 0.0;
                        final outgoing = index == origin;
                        if (page != null && origin != null) {
                          final delta = page - origin;
                          final target = origin + (delta < 0 ? -1 : 1);
                          if (delta.abs() > 0.001 &&
                              delta.abs() < 0.999 &&
                              origin < widget.pageCount &&
                              target >= 0 &&
                              target < widget.pageCount &&
                              (outgoing || index == target)) {
                            final sign = mirrored ? -1 : 1;
                            shift =
                                (page - index) * constraints.maxWidth * sign;
                            fold = _PaperFold(
                              progress: delta.abs(),
                              fingerY: _fingerY.value,
                              revealRight: delta * sign > 0,
                              outgoing: outgoing,
                            );
                          }
                        }
                        return Transform.translate(
                          offset: Offset(shift, 0),
                          transformHitTests: false,
                          child: ClipPath(
                            clipper: fold,
                            clipBehavior: fold == null
                                ? Clip.none
                                : Clip.antiAlias,
                            child: _CurlSurface(
                              fold: outgoing ? fold : null,
                              child: child!,
                            ),
                          ),
                        );
                      },
                    ),
              childCount: widget.itemCount,
              addRepaintBoundaries: !widget.enabled,
            ),
          ),
        ),
      );
    },
  );
}

class _PaperFold extends CustomClipper<Path> {
  const _PaperFold({
    required this.progress,
    required this.fingerY,
    required this.revealRight,
    required this.outgoing,
  });

  final double progress;
  final double fingerY;
  final bool revealRight;
  final bool outgoing;

  double get _bend => math.min(progress, 1 - progress);
  // The fold's nearest point to the turning edge is under the finger.
  double get _top => 1 - progress + _bend * fingerY * fingerY;
  double get _bottom => 1 - progress + _bend * (1 - fingerY) * (1 - fingerY);
  double get _middle => 1 - progress - _bend * fingerY * (1 - fingerY);

  double _x(Size size, double x) => size.width * (revealRight ? x : 1 - x);

  @override
  Path getClip(Size size) {
    final side = _x(size, outgoing ? 0 : 1);
    // An overlap keeps two antialiased edges from exposing the background.
    final overlap = outgoing ? 0.0 : 2 / size.width;
    return Path()
      ..moveTo(side, 0)
      ..lineTo(_x(size, _top - overlap), 0)
      ..quadraticBezierTo(
        _x(size, _middle - overlap),
        size.height / 2,
        _x(size, _bottom - overlap),
        size.height,
      )
      ..lineTo(side, size.height)
      ..close();
  }

  double edgeAt(double y) {
    final inverse = 1 - y;
    return inverse * inverse * _top +
        2 * inverse * y * _middle +
        y * y * _bottom;
  }

  double radiusAt(double y, double edge) {
    // The curl bends most near the finger and tapers across the sheet.
    final proximity = 1 - (y - fingerY).abs();
    return math.min(
      math.min(_bend * 0.44 * proximity * proximity, edge * 0.7),
      (1 - edge) / (math.pi - 1),
    );
  }

  @override
  bool shouldReclip(_PaperFold oldClipper) =>
      progress != oldClipper.progress ||
      fingerY != oldClipper.fingerY ||
      revealRight != oldClipper.revealRight ||
      outgoing != oldClipper.outgoing;
}

class _CurlSurface extends StatefulWidget {
  const _CurlSurface({required this.fold, required this.child});

  final _PaperFold? fold;
  final Widget child;

  @override
  State<_CurlSurface> createState() => _CurlSurfaceState();
}

class _CurlSurfaceState extends State<_CurlSurface> {
  final _snapshot = SnapshotController();
  final _painter = _CurlPainter();

  @override
  void initState() {
    super.initState();
    _updateCurl();
  }

  @override
  void didUpdateWidget(_CurlSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateCurl();
  }

  void _updateCurl() {
    _painter.fold = widget.fold;
    _snapshot.allowSnapshotting = widget.fold != null;
  }

  @override
  void dispose() {
    _snapshot.dispose();
    _painter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // The raster is only used while moving. Bound its long edge on large screens.
    final longestSide = media.size.longestSide;
    final ratio = longestSide > 0
        ? math.min(media.devicePixelRatio, 1600 / longestSide)
        : media.devicePixelRatio;
    return MediaQuery(
      data: media.copyWith(devicePixelRatio: ratio),
      child: SnapshotWidget(
        controller: _snapshot,
        painter: _painter,
        autoresize: true,
        mode: SnapshotMode.permissive,
        child: MediaQuery(data: media, child: widget.child),
      ),
    );
  }
}

class _CurlPainter extends SnapshotPainter {
  static const _rows = 8;
  static const _arcs = 16;
  static const _columns = _arcs + 2;
  static final _indices = [
    for (var col = 0; col < _columns - 1; col++)
      for (var row = 0; row < _rows; row++) ...[
        row * _columns + col,
        row * _columns + col + 1,
        (row + 1) * _columns + col,
        row * _columns + col + 1,
        (row + 1) * _columns + col + 1,
        (row + 1) * _columns + col,
      ],
  ];

  _PaperFold? _fold;

  set fold(_PaperFold? value) {
    if (value == null ? _fold == null : !_needsUpdate(value)) return;
    _fold = value;
    notifyListeners();
  }

  bool _needsUpdate(_PaperFold value) =>
      _fold == null || value.shouldReclip(_fold!);

  @override
  void paint(
    PaintingContext context,
    Offset offset,
    Size size,
    PaintingContextCallback painter,
  ) => painter(context, offset);

  @override
  void paintSnapshot(
    PaintingContext context,
    Offset offset,
    Size size,
    ui.Image image,
    Size sourceSize,
    double pixelRatio,
  ) {
    final fold = _fold;
    if (fold == null) return;

    final positions = <Offset>[];
    final textureCoordinates = <Offset>[];
    final colors = <Color>[];

    // A cylindrical fold. The unbent page runs up to the tangent, and the
    // rest wraps around it. Paint the back-facing half over the front half.
    for (var row = 0; row <= _rows; row++) {
      final y = row / _rows;
      final edge = fold.edgeAt(y);
      final radius = fold.radiusAt(y, edge);
      final tangent = edge - radius;
      for (var col = 0; col < _columns; col++) {
        final theta = math.pi * math.max(0, col - 1) / _arcs;
        final x = col == 0 ? 0.0 : tangent + radius * math.sin(theta);
        final u = col == 0 ? 0.0 : tangent + radius * theta;
        positions.add(
          Offset(offset.dx + fold._x(size, x), offset.dy + y * size.height),
        );
        textureCoordinates.add(
          Offset(fold._x(sourceSize, u), y * sourceSize.height),
        );
        final shade =
            (255 - 70 * math.sin(theta) - 33 * math.max(0, -math.cos(theta)))
                .round();
        colors.add(Color.fromARGB(255, shade, shade, shade));
      }
    }
    final mesh = ui.Vertices(
      ui.VertexMode.triangles,
      positions,
      textureCoordinates: textureCoordinates,
      colors: colors,
      indices: _indices,
    );
    final shader = ui.ImageShader(
      image,
      TileMode.clamp,
      TileMode.clamp,
      Matrix4.identity().storage,
      filterQuality: FilterQuality.low,
    );
    context.canvas.drawVertices(
      mesh,
      BlendMode.modulate,
      Paint()..shader = shader,
    );
    mesh.dispose();
    shader.dispose();
  }

  @override
  bool shouldRepaint(_CurlPainter oldPainter) => true;
}
