import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/ui/ink_slash.dart';

final _ink = find.byWidgetPredicate(
  (w) => w is CustomPaint && w.painter is InkSlashPainter,
);

Future<void> _pump(
  WidgetTester tester,
  Future<void> Function() onCovered, {
  bool animations = true,
}) => tester.pumpWidget(
  MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: !animations),
      child: child!,
    ),
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () =>
            playInkSlash(context, label: 'Manga', onCovered: onCovered),
        child: const Text('Switch'),
      ),
    ),
  ),
);

/// Steps like a real 60 Hz screen, so every part of the slash gets a frame.
Future<void> _run(WidgetTester tester, int ms) async {
  for (var t = 0; t < ms; t += 16) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  testWidgets('switches once, behind the ink, then clears', (tester) async {
    var switches = 0;
    await _pump(tester, () async => switches++);
    await tester.tap(find.text('Switch'));
    await _run(tester, 200);
    expect(_ink, findsOneWidget);
    expect(switches, 0, reason: 'the old page is still visible');

    await tester.tap(find.text('Switch'), warnIfMissed: false);
    await _run(tester, 1000);
    expect(switches, 1);
    expect(_ink, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a switch that hangs or fails never leaves the ink up', (
    tester,
  ) async {
    for (final broken in <Future<void> Function()>[
      () => Completer<void>().future,
      () async => throw StateError('no'),
      () => throw StateError('no'),
    ]) {
      await _pump(tester, broken);
      await tester.tap(find.text('Switch'));
      await _run(tester, 1900);
      expect(_ink, findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('still switches when frames stop half way', (tester) async {
    var switches = 0;
    await _pump(tester, () async => switches++);
    await tester.tap(find.text('Switch'));
    await _run(tester, 100);
    await tester.pump(const Duration(seconds: 4));
    await _run(tester, 1000);
    expect(switches, 1);
    expect(_ink, findsNothing);
  });

  testWidgets('no ink with animations off', (tester) async {
    var switches = 0;
    await _pump(tester, () async => switches++, animations: false);
    await tester.tap(find.text('Switch'));
    await tester.pump();
    expect(switches, 1);
    expect(_ink, findsNothing);
  });

  testWidgets('covers the whole screen, on any shape', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    for (final size in const [Size(360, 800), Size(1280, 800)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        Center(
          child: RepaintBoundary(
            child: SizedBox.expand(
              child: CustomPaint(
                painter: InkSlashPainter(const AlwaysStoppedAnimation(1)),
              ),
            ),
          ),
        ),
      );
      final box = tester.renderObject(find.byType(RepaintBoundary).last);
      await tester.runAsync(() async {
        // ignore: invalid_use_of_protected_member
        final image = await (box as dynamic).toImage();
        final bytes = await image.toByteData();
        var holes = 0;
        for (var i = 3; i < bytes.lengthInBytes; i += 4) {
          if (bytes.getUint8(i) < 250) holes++;
        }
        image.dispose();
        expect(holes, 0, reason: '$size must be fully black');
      });
    }
  });
}
