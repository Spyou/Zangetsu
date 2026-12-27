import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/shell/dock_icons.dart';

void main() {
  testWidgets('every icon looks the same size and sits in the middle', (
    tester,
  ) async {
    const scale = 10.0;
    for (final filled in [false, true]) {
      for (final glyph in DockGlyph.values) {
        await tester.pumpWidget(
          Center(
            child: RepaintBoundary(
              child: DockIcon(
                glyph,
                color: const Color(0xFFFFFFFF),
                filled: filled,
                size: 24,
              ),
            ),
          ),
        );
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byType(RepaintBoundary).last,
        );
        final box = (await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: scale);
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final box = _drawn(data!, image.width, image.height, scale);
          image.dispose();
          return box;
        }))!;
        final reason = '$glyph filled=$filled $box';
        expect(box.height, inInclusiveRange(17, 19.2), reason: reason);
        expect(box.width, inInclusiveRange(15.5, 19.2), reason: reason);
        expect(box.center.dx, closeTo(12, 0.4), reason: reason);
        expect(box.center.dy, closeTo(12, 0.4), reason: reason);
      }
    }
  });
}

/// The rectangle that has anything drawn in it, in logical pixels.
Rect _drawn(ByteData pixels, int width, int height, double scale) {
  var left = width, top = height, right = 0, bottom = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (pixels.getUint8((y * width + x) * 4 + 3) < 128) continue;
      if (x < left) left = x;
      if (x + 1 > right) right = x + 1;
      if (y < top) top = y;
      if (y + 1 > bottom) bottom = y + 1;
    }
  }
  return Rect.fromLTRB(
    left / scale,
    top / scale,
    right / scale,
    bottom / scale,
  );
}
