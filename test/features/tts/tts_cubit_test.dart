import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/l10n/l10n.dart';
import 'package:watch_app/features/tts/tts_cubit.dart';
import 'package:watch_app/features/tts/tts_view.dart';

class _Voice implements TtsOutput {
  final calls = <(String, double)>[];
  final prefetched = <List<String>>[];
  Completer<bool>? pending;

  @override
  void prefetch(List<String> upcoming, double speed) =>
      prefetched.add(upcoming);

  @override
  Future<bool> activate() async => true;

  @override
  Future<void> deactivate() async {}

  @override
  Future<void> halt() async {
    pending?.complete(false);
    pending = null;
  }

  void Function(TtsWord)? onWord;

  @override
  Future<bool> speak(String text, double speed, void Function(TtsWord) onWord) {
    this.onWord = onWord;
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

  test('seekTo jumps to a sentence and keeps playing from there', () async {
    final voice = _Voice();
    final cubit = TtsCubit(voice);
    await cubit.load([
      ['One.', 'Two.', 'Three.'],
      ['Four.'],
    ]);
    await cubit.play();
    await cubit.seekTo(3);
    expect(cubit.state.index, 3);
    expect(voice.calls.last.$1, 'Four.');
    await cubit.seekTo(99); // out of range: ignored
    expect(cubit.state.index, 3);
    await cubit.close();
  });

  test(
    'asks for the next sentences ahead of time, after the current one',
    () async {
      final voice = _Voice();
      final cubit = TtsCubit(voice);
      await cubit.load([
        ['One.', 'Two.', 'Three.'],
        ['Four.', 'Five.'],
      ]);
      await cubit.play();
      expect(voice.calls.single.$1, 'One.');
      expect(voice.prefetched.single, ['Two.', 'Three.', 'Four.']);
      voice.finish();
      await Future<void>.delayed(Duration.zero);
      expect(voice.prefetched.last, ['Three.', 'Four.', 'Five.']);
      await cubit.close();
    },
  );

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
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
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

    voice.onWord!((start: 4, end: 8));
    await tester.pumpAndSettle();
    final rich = tester.widget<RichText>(paragraph);
    final highlighted = <String?>[];
    rich.text.visitChildren((span) {
      if (span is TextSpan && span.style?.backgroundColor != null) {
        highlighted.add(span.text);
      }
      return true;
    });
    expect(highlighted, ['here']);

    await cubit.startAt(70, 0);
    await tester.pumpAndSettle();
    expect(find.text('Paragraph 70.', findRichText: true), findsOneWidget);
    expect(voice.calls.last.$1, 'Paragraph 70.');
    await cubit.close();
  });

  testWidgets('listening controls fit a narrow display with enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final cubit = TtsCubit(_Voice());
    await cubit.load(chapter);
    await cubit.setSleep(TtsSleep.endOfChapter);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.4)),
          child: child!,
        ),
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
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Play').hitTestable(), findsOneWidget);
    expect(find.text('End of chapter').hitTestable(), findsOneWidget);
    expect(find.text('1×'), findsOneWidget);
    await tester.tap(find.byTooltip('Playback speed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('0.5×'));
    await tester.pumpAndSettle();
    expect(cubit.state.speed, 0.5);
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
      expect(voice.calls, [('Two.', 1.0)]);
      await tester.pump(const Duration(milliseconds: 449));
      expect(cubit.state.paragraph, 0);
      await tester.pump(const Duration(milliseconds: 1));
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

  testWidgets('pausing between paragraphs resumes at the next paragraph', (
    tester,
  ) async {
    final voice = _Voice();
    final cubit = TtsCubit(voice);
    await cubit.load(chapter, index: 1);
    await cubit.play();
    final previousWordHandler = voice.onWord!;
    voice.finish();
    await tester.pump();
    await cubit.pause();
    await tester.pump(const Duration(milliseconds: 450));
    expect(voice.calls, [('Two.', 1.0)]);
    await cubit.play();
    previousWordHandler((start: 0, end: 3));
    expect(cubit.word.value, isNull);
    expect(voice.calls.last, ('Three.', 1.0));
    await cubit.close();
  });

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
