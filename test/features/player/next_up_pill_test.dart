import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/playback/skip_service.dart';
import 'package:watch_app/features/player/next_up_helpers.dart';
import 'package:watch_app/features/player/next_up_pill.dart';

void main() {
  const min = 60000;

  group('nextUpTriggerMs', () {
    test('uses the start of a real ending', () {
      expect(
        nextUpTriggerMs(
          skips: const [
            SkipInterval(
              start: Duration(minutes: 21, seconds: 30),
              end: Duration(minutes: 23),
              type: 'ed',
            ),
          ],
          durationMs: 24 * min,
          countdownSeconds: 6,
        ),
        21 * min + 30000,
      );
    });

    test('takes mixed endings and the earliest valid one', () {
      expect(
        nextUpTriggerMs(
          skips: const [
            SkipInterval(
              start: Duration(minutes: 22),
              end: Duration(minutes: 24),
              type: 'ed',
            ),
            SkipInterval(
              start: Duration(minutes: 20),
              end: Duration(minutes: 22),
              type: 'mixed-ed',
            ),
          ],
          durationMs: 24 * min,
          countdownSeconds: 6,
        ),
        20 * min,
      );
    });

    test('ignores an ending that starts too early or an opening', () {
      const dur = 24 * min;
      expect(
        nextUpTriggerMs(
          skips: const [
            SkipInterval(
              start: Duration(seconds: 5),
              end: Duration(seconds: 95),
              type: 'ed',
            ),
            SkipInterval(
              start: Duration(minutes: 22),
              end: Duration(minutes: 23),
              type: 'op',
            ),
          ],
          durationMs: dur,
          countdownSeconds: 6,
        ),
        dur - 12000,
      );
    });

    test('falls back to the last seconds, capped at 34', () {
      const dur = 24 * min;
      expect(
        nextUpTriggerMs(skips: const [], durationMs: dur, countdownSeconds: 6),
        dur - 12000,
      );
      expect(
        nextUpTriggerMs(skips: const [], durationMs: dur, countdownSeconds: 60),
        dur - 34000,
      );
    });

    test('never triggers without a usable duration', () {
      expect(
        nextUpTriggerMs(skips: const [], durationMs: 0, countdownSeconds: 6),
        isNull,
      );
      expect(
        nextUpTriggerMs(
          skips: const [],
          durationMs: 20000,
          countdownSeconds: 6,
        ),
        isNull,
      );
    });
  });

  group('NextUpPill', () {
    Future<void> pump(
      WidgetTester tester, {
      required ValueNotifier<int> remaining,
      VoidCallback? onPlay,
      VoidCallback? onDismiss,
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: NextUpPill(
              remainingMs: remaining,
              totalMs: 6000,
              header: (s) => 'UP NEXT · ${s}s',
              title: 'Ep 6 · Liriope',
              thumbUrl: '',
              onPlay: onPlay ?? () {},
              onDismiss: onDismiss ?? () {},
            ),
          ),
        ),
      ),
    );

    testWidgets('shows the countdown and the title, and follows the clock', (
      tester,
    ) async {
      final remaining = ValueNotifier<int>(6000);
      await pump(tester, remaining: remaining);
      expect(find.text('UP NEXT · 6s'), findsOneWidget);
      expect(find.text('Ep 6 · Liriope'), findsOneWidget);
      remaining.value = 2500; // rounds up, like a countdown
      await tester.pump();
      expect(find.text('UP NEXT · 3s'), findsOneWidget);
    });

    testWidgets('play and dismiss call their own callbacks', (tester) async {
      var played = 0;
      var dismissed = 0;
      await pump(
        tester,
        remaining: ValueNotifier<int>(6000),
        onPlay: () => played++,
        onDismiss: () => dismissed++,
      );
      await tester.tap(find.byIcon(Icons.close_rounded));
      expect(dismissed, 1);
      expect(played, 0);
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      expect(played, 1);
      expect(dismissed, 1);
    });
  });
}
