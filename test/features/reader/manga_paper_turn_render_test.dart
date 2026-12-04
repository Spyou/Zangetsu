import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/reader/paper_turn_pager.dart';

void main() {
  testWidgets('paper curl shows shaded page artwork and the next page', (
    tester,
  ) async {
    final controller = PageController();
    addTearDown(controller.dispose);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: boundary,
            child: SizedBox(
              width: 400,
              height: 500,
              child: PaperTurnPager(
                controller: controller,
                enabled: true,
                reverse: false,
                physics: null,
                pageCount: 2,
                itemCount: 2,
                onPageChanged: (_) {},
                itemBuilder: (_, index) => index == 0
                    ? const ColoredBox(
                        color: Color(0xFFFF0000),
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: SizedBox(
                            width: 144,
                            height: double.infinity,
                            child: ColoredBox(color: Color(0xFF0000FF)),
                          ),
                        ),
                      )
                    : const ColoredBox(color: Color(0xFF00FF00)),
              ),
            ),
          ),
        ),
      ),
    );

    Future<TestGesture> pullFrom(double y) async {
      final finger = await tester.startGesture(
        tester.getTopRight(find.byKey(boundary)) + Offset(-24, y),
      );
      await finger.moveBy(const Offset(-160, 0));
      await tester.pump();
      return finger;
    }

    Future<ByteData> capture() async {
      final pixels = await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()
                as RenderRepaintBoundary;
        final image = await render.toImage();
        try {
          return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        } finally {
          image.dispose();
        }
      });
      return pixels!;
    }

    int firstGreenAt(ByteData pixels, int y) => Iterable<int>.generate(
      400,
    ).firstWhere((x) => pixels.getUint8((y * 400 + x) * 4 + 1) == 255);

    final finger = await pullFrom(455);
    final pixels = await capture();
    int channel(int x, int channel) =>
        pixels.getUint8((250 * 400 + x) * 4 + channel);
    expect(channel(60, 0), 255);
    expect(channel(360, 1), 255);
    expect(
      firstGreenAt(pixels, 40) - firstGreenAt(pixels, 460),
      greaterThan(100),
    );
    expect(
      Iterable<int>.generate(26, (i) => channel(230 + i, 2)),
      contains(predicate<int>((blue) => blue > 100 && blue < 240)),
    );
    await finger.cancel();
    await tester.pumpAndSettle();

    final centerFinger = await pullFrom(250);
    final middle = await capture();
    final top = firstGreenAt(middle, 40);
    final bottom = firstGreenAt(middle, 460);
    final center = firstGreenAt(middle, 250);
    expect(top, closeTo(bottom, 2));
    expect(center, lessThan(top - 20));
    for (var x = center - 3; x <= center + 1; x++) {
      final offset = (250 * 400 + x) * 4;
      final light =
          middle.getUint8(offset) +
          middle.getUint8(offset + 1) +
          middle.getUint8(offset + 2);
      expect(light, greaterThan(145), reason: 'Seam pixel at x=$x');
    }
    await centerFinger.cancel();
    await tester.pumpAndSettle();

    final upperFinger = await tester.startGesture(
      tester.getTopRight(find.byKey(boundary)) + const Offset(-24, 45),
    );
    await upperFinger.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(controller.page, closeTo(0.25, 0.025));
    final upper = await capture();
    expect(firstGreenAt(upper, 45), closeTo(300, 4));
    expect(firstGreenAt(upper, 460), greaterThan(360));

    await upperFinger.moveBy(const Offset(0, 205));
    await tester.pump();
    final centered = await capture();
    expect(firstGreenAt(centered, 40), closeTo(firstGreenAt(centered, 460), 2));
    await upperFinger.cancel();
    await tester.pumpAndSettle();
  });
}
