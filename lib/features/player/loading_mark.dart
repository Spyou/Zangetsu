import 'package:flutter/material.dart';

import '../../core/brand/zangetsu_mark.dart';

/// The finished Zangetsu mark (white crescent and blade, red slash) — the same
/// artwork as the Home app-bar logo — drawn from the vector shapes so it stays
/// sharp at any size. Drawn once; the loader only scales it.
class LoadingMarkPaint extends StatelessWidget {
  const LoadingMarkPaint({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: const CustomPaint(painter: _MarkPainter()),
  );
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter();

  static const Color _red = Color(0xFFF80C19);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / ZangetsuMark.side);
    final white = Paint()..color = Colors.white;
    canvas.drawPath(ZangetsuMark.crescent, white);
    canvas.drawPath(ZangetsuMark.blade, white);
    canvas.drawPath(ZangetsuMark.slash, Paint()..color = _red);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => false;
}
