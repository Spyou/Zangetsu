import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

// The app's normal narration pace as a fraction of each engine's default.
const novelNarrationBaseRate = 0.75;

enum TtsSleep { off, minutes15, minutes30, endOfChapter }

typedef TtsState = ({
  int paragraph,
  int sentence,
  int index,
  bool playing,
  bool completed,
  bool continueChapter,
  bool failed,
  bool stopped,
  double speed,
  TtsSleep sleep,
});

typedef TtsWord = ({int start, int end});

abstract interface class TtsOutput {
  Future<bool> activate();
  Future<bool> speak(String text, double speed, ValueChanged<TtsWord> onWord);
  // Sentences coming up, so a neural voice can render them ahead of time.
  void prefetch(List<String> upcoming, double speed);
  Future<void> halt();
  Future<void> deactivate();
}

class TtsCubit extends Cubit<TtsState> {
  TtsCubit(this._output)
    : super((
        paragraph: 0,
        sentence: 0,
        index: 0,
        playing: false,
        completed: false,
        continueChapter: false,
        failed: false,
        stopped: false,
        speed: 1.0,
        sleep: TtsSleep.off,
      ));

  final TtsOutput _output;
  List<List<String>> paragraphs = const [];
  List<({int paragraph, int sentence, String text})> _sentences = const [];
  Future<void> _commands = Future.value();
  int _generation = 0;
  Timer? _timer;
  Timer? _paragraphPause;
  final _word = ValueNotifier<TtsWord?>(null);
  ValueListenable<TtsWord?> get word => _word;
  bool _closing = false;

  int get sentenceCount => _sentences.length;

  Future<void> _run(Future<void> Function() command) {
    return _commands = _commands.then((_) async {
      if (isClosed) return;
      try {
        await command();
      } catch (_) {
        _generation++;
        _update(playing: false, failed: true);
        try {
          await _output.halt();
          await _output.deactivate();
        } catch (_) {
          // Platform teardown can fail after the audio engine disconnects.
        }
      }
    });
  }

  void _update({
    int? index,
    bool? playing,
    bool? completed,
    bool? continueChapter,
    bool? failed,
    bool? stopped,
    double? speed,
    TtsSleep? sleep,
  }) {
    final position = index ?? state.index;
    if (position != state.index || playing == false) _word.value = null;
    final location = _sentences.isEmpty ? null : _sentences[position];
    emit((
      paragraph: location?.paragraph ?? 0,
      sentence: location?.sentence ?? 0,
      index: position,
      playing: playing ?? state.playing,
      completed: completed ?? state.completed,
      continueChapter: continueChapter ?? state.continueChapter,
      failed: failed ?? state.failed,
      stopped: stopped ?? state.stopped,
      speed: speed ?? state.speed,
      sleep: sleep ?? state.sleep,
    ));
  }

  Future<void> load(List<List<String>> chapter, {int index = 0}) =>
      _run(() async {
        if (state.playing) await _pause();
        paragraphs = chapter;
        _sentences = [
          for (final (paragraph, sentences) in chapter.indexed)
            for (final (sentence, text) in sentences.indexed)
              (paragraph: paragraph, sentence: sentence, text: text),
        ];
        _update(
          index: _sentences.isEmpty ? 0 : index.clamp(0, _sentences.length - 1),
          completed: false,
          continueChapter: false,
          failed: false,
          stopped: false,
        );
      });

  Future<void> play() => _run(_play);

  Future<void> _play() async {
    if (_closing || state.playing || _sentences.isEmpty) return;
    if (!await _output.activate()) {
      _update(failed: true);
      return;
    }
    _update(
      playing: true,
      completed: false,
      continueChapter: false,
      failed: false,
      stopped: false,
    );
    _speak();
  }

  void _speak() {
    _paragraphPause?.cancel();
    _word.value = null;
    final generation = ++_generation;
    final text = _sentences[state.index].text;
    final speed = state.speed;
    final future = Future.sync(
      () => _output.speak(text, speed, (word) {
        if (generation != _generation || _closing || !state.playing) return;
        if (word.start >= 0 &&
            word.end > word.start &&
            word.end <= text.length) {
          _word.value = word;
        }
      }),
    );
    // After speak() so the sentence being said is rendered first.
    _output.prefetch([
      for (final s in _sentences.skip(state.index + 1).take(3)) s.text,
    ], speed);
    unawaited(
      future.then(
        (spoken) => _speechEnded(generation, spoken),
        onError: (Object error, StackTrace stack) =>
            _speechEnded(generation, false),
      ),
    );
  }

  Future<void> _speechEnded(int generation, bool spoken) => _run(() async {
    if (generation != _generation || !state.playing || _closing) return;
    if (!spoken) {
      await _pause();
      _update(failed: true);
      return;
    }
    if (state.index + 1 < _sentences.length) {
      final next = state.index + 1;
      if (_sentences[next].paragraph == state.paragraph) {
        _update(index: next);
        _speak();
      } else {
        _paragraphPause = Timer(const Duration(milliseconds: 450), () {
          unawaited(
            _run(() async {
              if (generation != _generation || !state.playing || _closing) {
                return;
              }
              _update(index: next);
              _speak();
            }),
          );
        });
      }
      return;
    }
    final stopAtEnd = state.sleep == TtsSleep.endOfChapter;
    _update(
      playing: false,
      completed: true,
      continueChapter: !stopAtEnd,
      sleep: stopAtEnd ? TtsSleep.off : null,
    );
    if (stopAtEnd) await _output.deactivate();
  });

  Future<void> pause() => _run(_pause);

  Future<void> _pause({bool stopping = false}) async {
    final betweenParagraphs = _paragraphPause?.isActive ?? false;
    _paragraphPause?.cancel();
    _generation++;
    _update(
      index: betweenParagraphs ? state.index + 1 : null,
      playing: false,
      continueChapter: false,
      stopped: stopping ? true : null,
      sleep: stopping ? TtsSleep.off : null,
    );
    await _output.halt();
    await _output.deactivate();
  }

  Future<void> stop() => _run(() async {
    if (state.stopped) return;
    _timer?.cancel();
    await _pause(stopping: true);
  });

  Future<void> next() => _run(() => _seek(state.index + 1));
  Future<void> previous() => _run(() => _seek(state.index - 1));
  Future<void> seekTo(int index) => _run(() => _seek(index));

  Future<void> startAt(int paragraph, int sentence) => _run(() async {
    final index = _sentences.indexWhere(
      (entry) => entry.paragraph == paragraph && entry.sentence == sentence,
    );
    if (index < 0) return;
    await _seek(index);
    await _play();
  });

  Future<void> _seek(int index) async {
    if (index < 0 || index >= _sentences.length || index == state.index) return;
    if (state.playing) {
      _generation++;
      await _output.halt();
    }
    _update(index: index, completed: false, continueChapter: false);
    if (state.playing) _speak();
  }

  Future<void> setSpeed(double speed) => _run(() async {
    if (!speed.isFinite || speed == state.speed) return;
    _update(speed: speed.clamp(0.5, 2.0));
    if (state.playing && !(_paragraphPause?.isActive ?? false)) {
      _generation++;
      await _output.halt();
      _speak();
    }
  });

  Future<void> setSleep(TtsSleep sleep) => _run(() async {
    _timer?.cancel();
    _update(sleep: sleep);
    final minutes = switch (sleep) {
      TtsSleep.minutes15 => 15,
      TtsSleep.minutes30 => 30,
      _ => null,
    };
    if (minutes != null) {
      _timer = Timer(Duration(minutes: minutes), () {
        unawaited(
          _run(() async {
            _update(sleep: TtsSleep.off);
            await _pause();
          }),
        );
      });
    }
  });

  @override
  Future<void> close() async {
    _closing = true;
    await stop();
    await super.close();
    _word.dispose();
  }
}
