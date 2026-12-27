import 'package:flutter/material.dart';

import '../../core/ui/nav_prefs.dart';

/// The navbar icons, shared by all three bars: one hand-drawn set on a 24 grid,
/// all 17-19 tall with the same line and corners, so no tab looks bigger than
/// the next.
enum DockGlyph {
  home,
  list,
  downloads,
  history,
  sources,
  search,
  profile,
  anime,
  movie,
  manga,
  novel;

  static DockGlyph forTab(DockTab tab) => switch (tab) {
    DockTab.home => home,
    DockTab.myList => list,
    DockTab.downloads => downloads,
    DockTab.history => history,
    DockTab.sources => sources,
    DockTab.search => search,
    DockTab.profile => profile,
  };
}

/// An outline, or with [filled] a solid shape with the detail cut out of it.
class DockIcon extends StatelessWidget {
  const DockIcon(
    this.glyph, {
    super.key,
    required this.color,
    this.filled = false,
    this.size = 23,
  });

  final DockGlyph glyph;
  final Color color;
  final bool filled;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _DockIconPainter(glyph, color, filled),
  );
}

/// [shape] is the outline that gets filled. [lines] and [solid] are the detail
/// inside it, cut out when filled. [outside] never fills.
typedef _Drawing = ({Path shape, Path? lines, Path? solid, Path? outside});

_Drawing _drawing(Path shape, {Path? lines, Path? solid, Path? outside}) =>
    (shape: shape, lines: lines, solid: solid, outside: outside);

Path _circle(double x, double y, double radius) =>
    Path()..addOval(Rect.fromCircle(center: Offset(x, y), radius: radius));

Path _box(
  double x,
  double y,
  double width,
  double height, [
  double radius = 3.6,
]) => Path()
  ..addRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(x, y, width, height),
      Radius.circular(radius),
    ),
  );

Path _line(List<List<Offset>> lines) {
  final path = Path();
  for (final line in lines) {
    path.addPolygon(line, false);
  }
  return path;
}

final Map<DockGlyph, _Drawing> _drawings = {
  DockGlyph.home: _drawing(
    _home,
    lines: _line(const [
      [Offset(9.3, 16.2), Offset(14.7, 16.2)],
    ]),
  ),
  DockGlyph.list: _drawing(
    _list,
    lines: _line(const [
      [Offset(9.3, 8.3), Offset(14.7, 8.3)],
    ]),
  ),
  DockGlyph.downloads: _drawing(
    _circle(12, 12, 8.5),
    lines: _line(const [
      [Offset(12, 8), Offset(12, 15.4)],
      [Offset(8.9, 12.5), Offset(12, 15.6), Offset(15.1, 12.5)],
    ]),
  ),
  DockGlyph.history: _drawing(
    _circle(12, 12, 8.5),
    lines: _line(const [
      [Offset(12, 7.6), Offset(12, 12), Offset(15, 14)],
    ]),
  ),
  // Two shelves, with a gap that survives at navbar size.
  DockGlyph.sources: _drawing(
    _box(3.5, 3.6, 17, 6.6, 2.6)
      ..addPath(_box(3.5, 13.8, 17, 6.6, 2.6), Offset.zero),
    lines: _line(const [
      [Offset(12, 6.9), Offset(16.4, 6.9)],
      [Offset(12, 17.1), Offset(16.4, 17.1)],
    ]),
    solid: _circle(7.6, 6.9, 1)..addPath(_circle(7.6, 17.1, 1), Offset.zero),
  ),
  DockGlyph.search: _drawing(
    _circle(11, 11, 7.2),
    outside: _line(const [
      [Offset(16.4, 16.4), Offset(20.4, 20.4)],
    ]),
  ),
  DockGlyph.profile: _drawing(
    _circle(12, 7.4, 3.9)..addPath(_shoulders, Offset.zero),
  ),
  DockGlyph.anime: _drawing(_circle(12, 12, 8.5), solid: _play),
  DockGlyph.movie: _drawing(
    _box(3.5, 7, 17, 13.2),
    outside: _line(const [
      [Offset(8.6, 3.6), Offset(12, 7), Offset(15.4, 3.6)],
    ]),
  ),
  DockGlyph.manga: _drawing(
    _book,
    lines: _line(const [
      [Offset(12, 7), Offset(12, 19.6)],
    ]),
  ),
  DockGlyph.novel: _drawing(
    _box(4.8, 3.5, 14.4, 17),
    lines: _line(const [
      [Offset(8.9, 8.4), Offset(15.1, 8.4)],
      [Offset(8.9, 12), Offset(15.1, 12)],
      [Offset(8.9, 15.6), Offset(12.1, 15.6)],
    ]),
  ),
};

class _DockIconPainter extends CustomPainter {
  const _DockIconPainter(this.glyph, this.color, this.filled);

  final DockGlyph glyph;
  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    final drawing = _drawings[glyph]!;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;

    // Cutting needs a layer of its own, or it would cut the bar as well.
    final cuts = filled && (drawing.lines != null || drawing.solid != null);
    if (cuts) canvas.saveLayer(Offset.zero & size, Paint());
    canvas
      ..save()
      ..scale(size.width / 24)
      ..drawPath(drawing.shape, stroke);
    if (filled) canvas.drawPath(drawing.shape, fill);
    if (drawing.outside case final outside?) canvas.drawPath(outside, stroke);
    if (cuts) {
      stroke.blendMode = BlendMode.clear;
      fill.blendMode = BlendMode.clear;
    }
    if (drawing.lines case final lines?) canvas.drawPath(lines, stroke);
    if (drawing.solid case final solid?) canvas.drawPath(solid, fill);
    canvas.restore();
    if (cuts) canvas.restore();
  }

  @override
  bool shouldRepaint(_DockIconPainter old) =>
      glyph != old.glyph || color != old.color || filled != old.filled;
}

final Path _home = Path()
  ..moveTo(4, 11.1)
  ..cubicTo(4, 10.2, 4.4, 9.3, 5.1, 8.7)
  ..lineTo(10, 4.5)
  ..arcToPoint(const Offset(14, 4.5), radius: const Radius.circular(3.1))
  ..lineTo(18.9, 8.7)
  ..cubicTo(19.6, 9.3, 20, 10.2, 20, 11.1)
  ..lineTo(20, 17)
  ..arcToPoint(const Offset(16.5, 20.5), radius: const Radius.circular(3.5))
  ..lineTo(7.5, 20.5)
  ..arcToPoint(const Offset(4, 17), radius: const Radius.circular(3.5))
  ..close();

final Path _list = Path()
  ..moveTo(5, 7)
  ..arcToPoint(const Offset(8.5, 3.5), radius: const Radius.circular(3.5))
  ..lineTo(15.5, 3.5)
  ..arcToPoint(const Offset(19, 7), radius: const Radius.circular(3.5))
  ..lineTo(19, 19)
  ..cubicTo(19, 20.2, 17.7, 20.9, 16.7, 20.2)
  ..lineTo(12, 17.1)
  ..lineTo(7.3, 20.2)
  ..cubicTo(6.3, 20.9, 5, 20.2, 5, 19)
  ..close();

final Path _play = Path()
  ..moveTo(10, 9.2)
  ..lineTo(10, 14.8)
  ..cubicTo(10, 15.4, 10.7, 15.8, 11.2, 15.5)
  ..lineTo(15.6, 12.7)
  ..cubicTo(16.1, 12.4, 16.1, 11.7, 15.6, 11.3)
  ..lineTo(11.2, 8.5)
  ..cubicTo(10.7, 8.2, 10, 8.5, 10, 9.2)
  ..close();

final Path _book = Path()
  ..moveTo(12, 6.6)
  ..cubicTo(10.3, 5.2, 8, 4.5, 5.4, 4.5)
  ..cubicTo(4.3, 4.5, 3.5, 5.3, 3.5, 6.4)
  ..lineTo(3.5, 16.1)
  ..cubicTo(3.5, 17.2, 4.3, 18, 5.4, 18)
  ..cubicTo(8, 18, 10.3, 18.7, 12, 20.1)
  ..cubicTo(13.7, 18.7, 16, 18, 18.6, 18)
  ..cubicTo(19.7, 18, 20.5, 17.2, 20.5, 16.1)
  ..lineTo(20.5, 6.4)
  ..cubicTo(20.5, 5.3, 19.7, 4.5, 18.6, 4.5)
  ..cubicTo(16, 4.5, 13.7, 5.2, 12, 6.6)
  ..close();

final Path _shoulders = Path()
  ..moveTo(4.6, 17.7)
  ..cubicTo(4.6, 15.2, 7.9, 13.7, 12, 13.7)
  ..cubicTo(16.1, 13.7, 19.4, 15.2, 19.4, 17.7)
  ..cubicTo(19.4, 19.5, 18.1, 20.5, 16.4, 20.5)
  ..lineTo(7.6, 20.5)
  ..cubicTo(5.9, 20.5, 4.6, 19.5, 4.6, 17.7)
  ..close();
