import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/ui/steady_gif.dart';

class _Frame extends Fake implements ui.FrameInfo {
  @override
  Duration get duration => const Duration(milliseconds: 100);
}

class _Codec extends Fake implements ui.Codec {
  @override
  Future<ui.FrameInfo> getNextFrame() async => _Frame();
}

void main() {
  testWidgets('hands over each frame when it is due', (tester) async {
    final codec = SteadyGifCodec(_Codec());
    ui.FrameInfo? first, second, again;

    codec.getNextFrame().then((f) => first = f);
    await tester.pump(const Duration(milliseconds: 1));
    expect(first, isNotNull, reason: 'the first frame shows at once');

    codec.getNextFrame().then((f) => second = f);
    await tester.pump(const Duration(milliseconds: 90));
    expect(second, isNull);

    codec.getNextFrame().then((f) => again = f);
    await tester.pump(const Duration(milliseconds: 20));
    expect(second, isNotNull);
    expect(again, same(second));
  });
}
