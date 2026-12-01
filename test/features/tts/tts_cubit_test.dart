import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/tts/tts_cubit.dart';
import 'package:watch_app/features/tts/tts_view.dart';

class _Voice implements TtsOutput {
  final calls = <(String, double)>[];
  Completer<bool>? pending;

  @override
  Future<bool> activate() async => true;

  @override
  Future<void> deactivate() async {}

  @override
  Future<void> halt() async {
    pending?.complete(false);
    pending = null;
  }

  @override
  Future<bool> speak(String text, double speed) {
    calls.add((text, speed));
    return (pending = Completer<bool>()).future;
  }

  void finish() {
    pending!.complete(true);
    pending = null;
  }
}

void main() {
  const chapter = [
    ['One.', 'Two.'],
    ['Three.'],
  ];

  testWidgets('tapping a sentence speaks it and follows playback offscreen', (
    tester,
  ) async {
    final voice = _Voice();
    final cubit = TtsCubit(voice);
    await cubit.load([
      ['First. Second?', 'Tap here.'],
      for (var index = 1; index <= 80; index++) ['Paragraph $index.'],
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TtsView(
            cubit: cubit,
            style: const TextStyle(fontSize: 18),
            names: const {},
            onNamesChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final paragraph = find.text('First. Second? Tap here.', findRichText: true);
    final origin = tester.getTopLeft(paragraph);
    await tester.tapAt(origin + const Offset(280, 8));
    await tester.pumpAndSettle();
    expect(voice.calls.last.$1, 'Tap here.');
    expect(cubit.state.sentence, 1);

    await cubit.startAt(70, 0);
    await tester.pumpAndSettle();
    expect(find.text('Paragraph 70.', findRichText: true), findsOneWidget);
    expect(voice.calls.last.$1, 'Paragraph 70.');
    await cubit.close();
  });

  testWidgets(
    'resumes, advances, skips and restarts a sentence at the new speed',
    (tester) async {
      final voice = _Voice();
      final cubit = TtsCubit(voice);
      await cubit.load(chapter, index: 1);
      await cubit.play();
      expect(voice.calls, [('Two.', 1.0)]);
      voice.finish();
      await tester.pump();
      expect((cubit.state.paragraph, cubit.state.sentence), (1, 0));

      await cubit.previous();
      expect(cubit.state.index, 1);
      await cubit.setSpeed(1.5);
      expect(voice.calls.last, ('Two.', 1.5));
      await cubit.pause();
      await tester.pump();
      expect(cubit.state.index, 1);
      expect(cubit.state.playing, isFalse);

      await cubit.startAt(1, 0);
      expect(voice.calls.last, ('Three.', 1.5));
      voice.finish();
      await tester.pump();
      expect(cubit.state.continueChapter, isTrue);
      await cubit.close();
    },
  );

  testWidgets('end-of-chapter timer suppresses auto-continue once', (
    tester,
  ) async {
    final voice = _Voice();
    final cubit = TtsCubit(voice);
    await cubit.load(chapter, index: 2);
    await cubit.setSleep(TtsSleep.endOfChapter);
    await cubit.play();
    voice.finish();
    await tester.pump();

    expect(cubit.state.completed, isTrue);
    expect(cubit.state.continueChapter, isFalse);
    expect(cubit.state.sleep, TtsSleep.off);
    await cubit.close();
  });

  for (final (mode, minutes) in [
    (TtsSleep.minutes15, 15),
    (TtsSleep.minutes30, 30),
  ]) {
    testWidgets('pauses after $minutes minutes', (tester) async {
      final voice = _Voice();
      final cubit = TtsCubit(voice);
      await cubit.load(chapter);
      await cubit.play();
      await cubit.setSleep(mode);
      await tester.pump(Duration(minutes: minutes - 1));
      expect(cubit.state.playing, isTrue);
      await tester.pump(const Duration(minutes: 1));
      expect(cubit.state.playing, isFalse);
      expect(cubit.state.sleep, TtsSleep.off);
      expect(cubit.state.index, 0);
      await cubit.close();
    });
  }
}
