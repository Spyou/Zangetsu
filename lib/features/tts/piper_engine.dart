import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' show Media;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../player/engine/z_player.dart';
import '../player/engine/z_player_factory.dart';
import 'piper_store.dart';
import 'tts_cubit.dart';

// What the worker isolate needs to boot a voice.
class _Boot {
  _Boot(this.reply, this.engineDir, this.voiceDir, this.clipDir, this.android);
  final SendPort reply;
  final String engineDir;
  final String voiceDir;
  final String clipDir;
  final bool android;
}

class _Job {
  _Job(this.id, this.text, this.speed);
  final int id;
  final String text;
  final double speed;
}

// Runs the model off the UI thread. Jobs come in order and are answered with
// the path of a finished WAV, or null if the model produced nothing.
void _worker(_Boot boot) {
  final jobs = ReceivePort();
  try {
    if (boot.android) {
      // The linker can't find onnxruntime in a download folder by itself, so
      // open it by absolute path before the c-api that depends on it.
      DynamicLibrary.open('${boot.engineDir}/libonnxruntime.so');
      sherpa.initBindings(boot.engineDir);
    } else {
      sherpa.initBindings();
    }
    final dir = boot.voiceDir;
    final onnx = Directory(dir)
        .listSync()
        .whereType<File>()
        .firstWhere((f) => f.path.endsWith('.onnx'))
        .path;
    final tts = sherpa.OfflineTts(
      sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(
            model: onnx,
            tokens: '$dir/tokens.txt',
            dataDir: '$dir/espeak-ng-data',
          ),
          numThreads: 2, // leave cores for the UI
          provider: 'cpu',
        ),
        maxNumSenetences: 1,
      ),
    );
    boot.reply.send(jobs.sendPort);
    jobs.listen((m) {
      if (m is! _Job) {
        tts.free();
        jobs.close();
        return;
      }
      try {
        final audio = tts.generate(
          text: m.text,
          speed: novelNarrationBaseRate * m.speed,
        );
        if (audio.samples.isEmpty) {
          boot.reply.send([m.id, null]);
          return;
        }
        final path = '${boot.clipDir}/${m.id}.wav';
        sherpa.writeWave(
          filename: path,
          samples: audio.samples,
          sampleRate: audio.sampleRate,
        );
        boot.reply.send([m.id, path]);
      } catch (_) {
        boot.reply.send([m.id, null]);
      }
    });
  } catch (e) {
    boot.reply.send('$e');
  }
}

/// Speaks one sentence at a time with a downloaded Piper voice. Sentences
/// after the current one are rendered ahead, so playback rarely waits.
class PiperEngine {
  PiperEngine._(this._jobs, this._replies, this._clipDir);

  final SendPort _jobs;
  final ReceivePort _replies;
  final String _clipDir;
  final _pending = <int, Completer<String?>>{};
  final _clips = <String, Future<String?>>{}; // "speed|text" -> wav path
  ZPlayer? _player;
  String? _current;
  Completer<bool>? _playing;
  int _nextId = 0;
  int _generation = 0;

  /// Null when the engine or voice can't start (caller falls back to the
  /// system voice).
  static Future<PiperEngine?> start(PiperVoice voice) async {
    try {
      const store = PiperStore();
      if (!await store.engineReady() || !await store.voiceReady(voice)) {
        return null;
      }
      final clips = Directory(
        '${(await getTemporaryDirectory()).path}/tts_clips',
      );
      if (clips.existsSync()) clips.deleteSync(recursive: true);
      clips.createSync(recursive: true);
      final replies = ReceivePort();
      final first = Completer<Object?>();
      PiperEngine? engine;
      // One listener for the whole life: the first message is the worker's
      // port (or its error), the rest are finished clips.
      replies.listen((m) {
        if (!first.isCompleted) {
          first.complete(m);
        } else {
          engine?._onReply(m);
        }
      });
      final isolate = await Isolate.spawn(
        _worker,
        _Boot(
          replies.sendPort,
          await store.engineDir(),
          await store.voiceDir(voice),
          clips.path,
          Platform.isAndroid,
        ),
      );
      final boot = await first.future.timeout(const Duration(seconds: 10));
      if (boot is! SendPort) {
        isolate.kill(priority: Isolate.immediate);
        replies.close();
        return null;
      }
      return engine = PiperEngine._(boot, replies, clips.path);
    } catch (_) {
      return null;
    }
  }

  void _onReply(Object? m) {
    if (m is List) _pending.remove(m[0] as int)?.complete(m[1] as String?);
  }

  Future<String?> _clip(String text, double speed) {
    return _clips.putIfAbsent('$speed|$text', () {
      final id = _nextId++;
      final done = _pending[id] = Completer<String?>();
      _jobs.send(_Job(id, text, speed));
      return done.future;
    });
  }

  /// Start rendering what comes next, and forget clips we've moved past.
  void prefetch(List<String> upcoming, double speed) {
    final keep = {for (final t in upcoming) '$speed|$t'};
    for (final t in upcoming) {
      _clip(t, speed);
    }
    for (final k in _clips.keys.toList()) {
      if (keep.contains(k) || k == _current) continue;
      _clips.remove(k)?.then((p) {
        if (p != null) File(p).delete().ignore();
      });
    }
  }

  /// true = finished, false = interrupted, null = the engine failed.
  Future<bool?> speak(
    String text,
    double speed,
    ValueChanged<TtsWord> onWord,
  ) async {
    final gen = ++_generation;
    _current = '$speed|$text';
    final path = await _clip(text, speed);
    if (gen != _generation) return false;
    if (path == null) return null;
    final player = _player ??= createZPlayer(audioOnly: true);
    final done = _playing = Completer<bool>();
    final sub = player.stream.completed.listen((c) {
      if (c && !done.isCompleted) done.complete(true);
    });
    final words = RegExp(r'\S+').allMatches(text).toList();
    var lastWord = -1;
    var opened = false;
    // Piper returns audio without word timestamps. Approximate using the
    // actual playback position and each word's offset in the input.
    final progress = player.stream.position.listen((position) {
      final duration = player.state.duration.inMicroseconds;
      if (!opened || gen != _generation || duration <= 0 || words.isEmpty) {
        return;
      }
      final offset = position.inMicroseconds * text.length / duration;
      var index = lastWord < 0 ? 0 : lastWord;
      while (index + 1 < words.length && words[index + 1].start <= offset) {
        index++;
      }
      if (index == lastWord) return;
      lastWord = index;
      final word = words[index];
      onWord((start: word.start, end: word.end));
    });
    try {
      await player.open(Media(path));
      opened = true;
      return await done.future && gen == _generation;
    } finally {
      await sub.cancel();
      await progress.cancel();
    }
  }

  Future<void> halt() async {
    _generation++;
    final playing = _playing;
    if (playing != null && !playing.isCompleted) playing.complete(false);
    await _player?.stop();
  }

  Future<void> dispose() async {
    await halt();
    // The worker frees the model and closes its port, which ends the isolate.
    _jobs.send('free');
    _replies.close();
    await _player?.dispose();
    final dir = Directory(_clipDir);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}
