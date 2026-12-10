import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/player/landscape_ambient_glow.dart';
import 'package:watch_app/features/player/watch_page_info.dart';

AmbientEdgeColors _edges({
  required Color left,
  required Color right,
  required Color top,
  required Color bottom,
  Color? leftTop,
  Color? leftBottom,
  Color? rightTop,
  Color? rightBottom,
}) => (
  left: left,
  right: right,
  top: top,
  bottom: bottom,
  leftTop: leftTop ?? left,
  leftBottom: leftBottom ?? left,
  rightTop: rightTop ?? right,
  rightBottom: rightBottom ?? right,
);

void main() {
  final samplePng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  );

  group('shouldShowLandscapeAmbient', () {
    bool eval({
      bool ambientEnabled = true,
      bool isTv = false,
      bool isWatchPage = false,
      bool portraitMode = false,
      bool isLandscape = true,
      bool inPip = false,
      bool docked = false,
      bool appResumed = true,
      BoxFit fit = BoxFit.contain,
    }) => shouldShowLandscapeAmbient(
      ambientEnabled: ambientEnabled,
      isTv: isTv,
      isWatchPage: isWatchPage,
      portraitMode: portraitMode,
      isLandscape: isLandscape,
      inPip: inPip,
      docked: docked,
      appResumed: appResumed,
      fit: fit,
    );

    test('returns true only when landscape fullscreen contain ambient is active', () {
      expect(eval(), isTrue);
      expect(eval(ambientEnabled: false), isFalse);
      expect(eval(isTv: true), isFalse);
      expect(eval(isWatchPage: true), isFalse);
      expect(eval(portraitMode: true), isFalse);
      expect(eval(isLandscape: false), isFalse);
      expect(eval(inPip: true), isFalse);
      expect(eval(docked: true), isFalse);
      expect(eval(appResumed: false), isFalse);
      expect(eval(fit: BoxFit.cover), isFalse);
      expect(eval(fit: BoxFit.fill), isFalse);
    });

    test('uses 900ms sampling cadence, 480/750ms crossfade, and #000000 base tokens', () {
      expect(kLandscapeAmbientInterval, const Duration(milliseconds: 900));
      expect(kLandscapeAmbientFadeDuration, const Duration(milliseconds: 750));
      expect(
        kLandscapeAmbientSceneCutFadeDuration,
        const Duration(milliseconds: 480),
      );
      expect(kLandscapeAmbientBaseColor, const Color(0xFF000000));
    });
  });

  group('LandscapeAmbientGlow widget', () {
    testWidgets('renders soft wave-like multi-zone glow and hides when deactivated', (
      tester,
    ) async {
      final frames = StreamController<Uint8List?>.broadcast();
      var active = true;
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              hostSetState = setState;
              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: LandscapeAmbientGlow(
                      active: active,
                      frameStream: frames.stream,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );

      // Hidden before the first frame arrives.
      expect(find.byKey(const ValueKey('landscape-ambient-glow')), findsNothing);

      frames.add(samplePng);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();

      final glowFinder = find.byKey(const ValueKey('landscape-ambient-glow'));
      expect(glowFinder, findsOneWidget);
      expect(
        find.byKey(const ValueKey('landscape-ambient-base-wash')),
        findsNothing,
      );
      for (final edgeKey in const [
        'landscape-ambient-left-top',
        'landscape-ambient-left-bottom',
        'landscape-ambient-right-top',
        'landscape-ambient-right-bottom',
        'landscape-ambient-top',
        'landscape-ambient-bottom',
      ]) {
        final box = tester.widget<DecoratedBox>(find.byKey(ValueKey(edgeKey)));
        final gradient = (box.decoration as BoxDecoration).gradient! as RadialGradient;
        expect(gradient.stops, const [0.0, 0.18, 0.38, 0.60, 0.82, 1.0]);
        expect(gradient.colors.first.a, closeTo(0.34, 0.02));
        expect(gradient.colors[1].a, closeTo(0.26, 0.02));
        expect(gradient.colors[2].a, closeTo(0.17, 0.02));
        expect(gradient.colors[3].a, closeTo(0.09, 0.02));
        expect(gradient.colors[4].a, closeTo(0.03, 0.02));
        expect(gradient.colors.last, Colors.transparent);
      }

      // Toggling active off (ambientPlayer=false / cover / PiP / background) hides immediately.
      hostSetState(() => active = false);
      await tester.pump();
      expect(glowFinder, findsNothing);
      expect(frames.hasListener, isFalse);

      // Toggling active back on restores glow and re-subscribes.
      hostSetState(() => active = true);
      await tester.pump();
      expect(glowFinder, findsOneWidget);
      expect(frames.hasListener, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(frames.hasListener, isFalse);
      await frames.close();
    });

    testWidgets('paints distinct edge-matched zones and ignores micro-flicker deadband', (
      tester,
    ) async {
      final frames = StreamController<Uint8List?>.broadcast();
      AmbientEdgeColors? reported;
      final expectedEdges = _edges(
        left: const Color(0xFFCC3333),
        right: const Color(0xFF3333CC),
        top: const Color(0xFF33CC33),
        bottom: const Color(0xFFCCCC33),
        leftTop: const Color(0xFFD04040),
        leftBottom: const Color(0xFF4090A0),
        rightTop: const Color(0xFF3333CC),
        rightBottom: const Color(0xFF5533AA),
      );
      var nextEmit = expectedEdges;

      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: LandscapeAmbientGlow(
                  active: true,
                  frameStream: frames.stream,
                  decodeColors: (_) async => nextEmit,
                  onColorsChanged: (c) => reported = c,
                ),
              ),
            ],
          ),
        ),
      );

      frames.add(Uint8List.fromList([1, 2, 3, 4]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));

      expect(reported, expectedEdges);

      Color edgeBaseColor(String key) {
        final box = tester.widget<DecoratedBox>(find.byKey(ValueKey(key)));
        final g = (box.decoration as BoxDecoration).gradient! as RadialGradient;
        return g.colors.first.withValues(alpha: 1.0);
      }

      // Mid-480ms glide should be between black and target.
      expect(
        edgeBaseColor('landscape-ambient-left-top').r,
        inInclusiveRange(0.15, 0.85),
      );

      await tester.pumpAndSettle();
      expect(edgeBaseColor('landscape-ambient-left-top'), expectedEdges.leftTop);
      expect(
        edgeBaseColor('landscape-ambient-left-bottom'),
        expectedEdges.leftBottom,
      );
      expect(
        edgeBaseColor('landscape-ambient-right-top'),
        expectedEdges.rightTop,
      );
      expect(
        edgeBaseColor('landscape-ambient-right-bottom'),
        expectedEdges.rightBottom,
      );
      expect(edgeBaseColor('landscape-ambient-top'), expectedEdges.top);
      expect(edgeBaseColor('landscape-ambient-bottom'), expectedEdges.bottom);

      // Tiny delta (<10) should be ignored by deadband without firing onColorsChanged.
      reported = null;
      nextEmit = _edges(
        left: const Color(0xFFCE3333),
        right: const Color(0xFF3333CC),
        top: const Color(0xFF33CC33),
        bottom: const Color(0xFFCCCC33),
        leftTop: const Color(0xFFD24040),
        leftBottom: const Color(0xFF4090A0),
        rightTop: const Color(0xFF3333CC),
        rightBottom: const Color(0xFF5533AA),
      );
      frames.add(Uint8List.fromList([5, 6, 7, 8]));
      await tester.pumpAndSettle();
      expect(reported, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await frames.close();
    });

    testWidgets('responds to portrait <-> landscape rotation and fit mode changes', (
      tester,
    ) async {
      final frames = StreamController<Uint8List?>.broadcast();
      var ambientEnabled = true;
      var fit = BoxFit.contain;
      late StateSetter hostSetState;

      Widget buildHarness(Size size) {
        return MediaQuery(
          data: MediaQueryData(size: size),
          child: MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                hostSetState = setState;
                final isLandscape =
                    MediaQuery.orientationOf(context) == Orientation.landscape;
                final active = shouldShowLandscapeAmbient(
                  ambientEnabled: ambientEnabled,
                  isTv: false,
                  isWatchPage: !isLandscape,
                  portraitMode: !isLandscape,
                  isLandscape: isLandscape,
                  inPip: false,
                  docked: false,
                  appResumed: true,
                  fit: fit,
                );
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned.fill(
                      child: LandscapeAmbientGlow(
                        active: active,
                        frameStream: frames.stream,
                        initialColors: _edges(
                          left: const Color(0xFFCC4422),
                          right: const Color(0xFF2244CC),
                          top: const Color(0xFFCC4422),
                          bottom: const Color(0xFF702512),
                        ),
                      ),
                    ),
                    ColoredBox(
                      key: const ValueKey('video-fill'),
                      color: active ? Colors.transparent : Colors.black,
                    ),
                  ],
                );
              },
            ),
          ),
        );
      }

      // Start in portrait -> landscape ambient is inactive and video fill is black.
      await tester.pumpWidget(buildHarness(const Size(400, 800)));
      expect(find.byKey(const ValueKey('landscape-ambient-glow')), findsNothing);
      expect(
        tester.widget<ColoredBox>(find.byKey(const ValueKey('video-fill'))).color,
        Colors.black,
      );

      // Rotate to landscape -> landscape ambient activates and video fill becomes transparent.
      await tester.pumpWidget(buildHarness(const Size(800, 400)));
      expect(find.byKey(const ValueKey('landscape-ambient-glow')), findsOneWidget);
      expect(
        tester.widget<ColoredBox>(find.byKey(const ValueKey('video-fill'))).color,
        Colors.transparent,
      );

      // Switch fit to cover -> landscape ambient hides and video fill reverts to black.
      hostSetState(() => fit = BoxFit.cover);
      await tester.pump();
      expect(find.byKey(const ValueKey('landscape-ambient-glow')), findsNothing);
      expect(
        tester.widget<ColoredBox>(find.byKey(const ValueKey('video-fill'))).color,
        Colors.black,
      );

      // Back to contain -> landscape ambient restores; toggling ambient off hides again.
      hostSetState(() => fit = BoxFit.contain);
      await tester.pump();
      expect(find.byKey(const ValueKey('landscape-ambient-glow')), findsOneWidget);

      hostSetState(() => ambientEnabled = false);
      await tester.pump();
      expect(find.byKey(const ValueKey('landscape-ambient-glow')), findsNothing);
      expect(
        tester.widget<ColoredBox>(find.byKey(const ValueKey('video-fill'))).color,
        Colors.black,
      );

      // Rotate back to portrait and dispose.
      await tester.pumpWidget(buildHarness(const Size(400, 800)));
      expect(find.byKey(const ValueKey('landscape-ambient-glow')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(frames.hasListener, isFalse);
      await frames.close();
    });
  });
}
