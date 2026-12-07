import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/theme/app_colors.dart';
import 'package:watch_app/features/player/wavy_seekbar.dart';

void _paintWithRecorder(WavySeekbarPainter painter, Size size) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  painter.paint(canvas, size);
  final picture = recorder.endRecording();
  picture.dispose();
}

void main() {
  group('WavySeekbarPainter math & edge cases', () {
    test('envelope tucks flat at endpoints and peaks at midpoint', () {
      expect(WavySeekbarPainter.envelope(0.0), 0.0);
      expect(WavySeekbarPainter.envelope(1.0), 0.0);
      expect(WavySeekbarPainter.envelope(0.5), closeTo(1.0, 1e-6));
    });

    test('ribbons rise strictly above baseY within 8.5-10dp cap', () {
      const baseY = 15.0;
      for (final spec in WavySeekbarPainter.ribbonSpecs) {
        expect(spec.ampDp, inInclusiveRange(8.5, 10.0));
        for (var i = 0; i <= 100; i++) {
          final u = i / 100.0;
          for (var p = 0; p < 8; p++) {
            final y = WavySeekbarPainter.ribbonY(
              baseY: baseY,
              u: u,
              phase: p * 0.9,
              ampMultiplier: 1.0,
              spec: spec,
            );
            expect(y, lessThanOrEqualTo(baseY + 1e-6));
            expect(y, greaterThanOrEqualTo(baseY - spec.ampDp - 1e-6));
          }
        }
        expect(
          WavySeekbarPainter.ribbonY(
            baseY: baseY,
            u: 0.0,
            phase: 1.7,
            ampMultiplier: 1.0,
            spec: spec,
          ),
          baseY,
        );
        expect(
          WavySeekbarPainter.ribbonY(
            baseY: baseY,
            u: 1.0,
            phase: 1.7,
            ampMultiplier: 1.0,
            spec: spec,
          ),
          baseY,
        );
      }
    });

    test('ampMultiplier == 0 flattens all ribbons to baseY', () {
      const baseY = 14.0;
      for (final spec in WavySeekbarPainter.ribbonSpecs) {
        for (var i = 0; i <= 20; i++) {
          final y = WavySeekbarPainter.ribbonY(
            baseY: baseY,
            u: i / 20.0,
            phase: 2.3,
            ampMultiplier: 0.0,
            spec: spec,
          );
          expect(y, baseY);
        }
      }
    });

    test('paints cleanly at thumbX == 0, thumbX < 24dp, and active span', () {
      const primary = Color(0xFF8AB4F8);
      for (final progress in [0.0, 0.05, 0.5, 1.0]) {
        _paintWithRecorder(
          WavySeekbarPainter(
            progress: progress,
            buffered: (progress + 0.2).clamp(0.0, 1.0),
            primaryColor: primary,
            phase: math.pi * 0.5,
            ampMultiplier: 1.0,
            marks: const [0.15, 0.85],
          ),
          const Size(300, 28),
        );
      }
      expect(
        () => _paintWithRecorder(
          WavySeekbarPainter(
            progress: 0.5,
            primaryColor: primary,
            ampMultiplier: 0.0,
          ),
          Size.zero,
        ),
        returnsNormally,
      );
    });
  });

  group('WavySeekbar widget motion & accessibility', () {
    testWidgets('respects disableAnimations and stops ticker when HUD hides', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            home: Scaffold(
              body: WavySeekbar(
                min: 0,
                max: 100,
                value: 50,
                buffered: 0.75,
                primaryColor: Color(0xFF9B6DFF),
                isPlaying: true,
                hudVisible: true,
                isScrubbing: false,
              ),
            ),
          ),
        ),
      );
      expect(SchedulerBinding.instance.transientCallbackCount, 0);

      // With animations enabled while playing & HUD visible, ticker runs;
      // hiding HUD immediately cancels all frame callbacks.
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: false),
          child: MaterialApp(
            home: Scaffold(
              body: WavySeekbar(
                min: 0,
                max: 100,
                value: 50,
                buffered: 0.75,
                primaryColor: Color(0xFF9B6DFF),
                isPlaying: true,
                hudVisible: true,
                isScrubbing: false,
              ),
            ),
          ),
        ),
      );
      expect(SchedulerBinding.instance.transientCallbackCount, greaterThan(0));

      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: false),
          child: MaterialApp(
            home: Scaffold(
              body: WavySeekbar(
                min: 0,
                max: 100,
                value: 50,
                buffered: 0.75,
                primaryColor: Color(0xFF9B6DFF),
                isPlaying: true,
                hudVisible: false,
                isScrubbing: false,
              ),
            ),
          ),
        ),
      );
      expect(SchedulerBinding.instance.transientCallbackCount, 0);
    });

    testWidgets('resolveWavyPrimaryColor uses AppColors.accent under white scheme', (
      tester,
    ) async {
      late Color resolvedDefault;
      late Color resolvedCustom;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme: const ColorScheme.dark(primary: Colors.white),
          ),
          home: Builder(
            builder: (context) {
              resolvedDefault = resolveWavyPrimaryColor(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(resolvedDefault, AppColors.accent);

      const seeded = Color(0xFF4D8DFF);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme: const ColorScheme.dark(primary: seeded),
          ),
          home: Builder(
            builder: (context) {
              resolvedCustom = resolveWavyPrimaryColor(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(resolvedCustom, seeded);
    });
  });
}
