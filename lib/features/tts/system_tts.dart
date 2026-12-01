import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../../core/platform/apple_tv.dart';
import 'piper_engine.dart';
import 'piper_store.dart';
import 'tts_cubit.dart';

bool get supportsNovelTts =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        (defaultTargetPlatform == TargetPlatform.iOS && !isAppleTv));

class SystemTts extends BaseAudioHandler implements TtsOutput {
  SystemTts._(this._session);

  static Future<SystemTts>? _initializing;

  static Future<SystemTts> instance() async {
    try {
      return await (_initializing ??= _init());
    } catch (_) {
      _initializing = null;
      rethrow;
    }
  }

  static Future<SystemTts> _init() async {
    final session = await AudioSession.instance;
    final handler = await AudioService.init(
      builder: () => SystemTts._(session),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.spyou.watch_app.novel_tts',
        androidNotificationChannelName: 'Novel read-aloud',
        androidStopForegroundOnPause: false,
      ),
    );
    session.interruptionEventStream.listen((event) {
      if (event.begin) unawaited(handler.pause());
    });
    session.becomingNoisyEventStream.listen((_) => unawaited(handler.pause()));
    return handler;
  }

  final AudioSession _session;
  final FlutterTts _voice = FlutterTts();
  final bool _isIOS = defaultTargetPlatform == TargetPlatform.iOS;
  TtsCubit? _cubit;
  StreamSubscription<TtsState>? _subscription;
  Completer<bool>? _utterance;
  bool _initialized = false;
  bool _active = false;
  int _speechGeneration = 0;
  double? _speechSpeed;
  PiperEngine? _piper;
  String _voiceId = '';

  /// The voice now in use: '' for the phone's own, else a Piper voice id.
  String get voiceId => _voiceId;

  /// Switch voice. Falls back to the phone's own voice if the downloaded one
  /// can't start; returns the id actually in use.
  Future<String> useVoice(String id) async {
    if (id == _voiceId && (_piper != null || id.isEmpty)) return _voiceId;
    final old = _piper;
    _piper = null;
    await old?.dispose();
    _voiceId = '';
    final voice = piperVoiceById(id);
    if (voice != null) {
      _piper = await PiperEngine.start(voice);
      if (_piper != null) _voiceId = id;
    }
    return _voiceId;
  }

  Future<void> attach(TtsCubit cubit) async {
    final previous = _cubit;
    if (previous != null && previous != cubit && !previous.isClosed) {
      await previous.stop();
    }
    await _subscription?.cancel();
    if (cubit.isClosed) return;
    _cubit = cubit;
    _subscription = cubit.stream.listen(_publish);
  }

  Future<void> detach(TtsCubit cubit) async {
    if (_cubit != cubit) return;
    _cubit = null;
    await _subscription?.cancel();
    _subscription = null;
    mediaItem.add(null);
  }

  void setChapter(String id, String title, String chapter) {
    mediaItem.add(MediaItem(id: id, title: chapter, album: title));
  }

  void _publish(TtsState state) {
    final current = playbackState.value;
    final processing = state.stopped
        ? AudioProcessingState.idle
        : AudioProcessingState.ready;
    if (current.playing == state.playing &&
        current.speed == state.speed &&
        current.processingState == processing) {
      return;
    }
    playbackState.add(
      PlaybackState(
        controls: state.stopped
            ? const []
            : [
                MediaControl.skipToPrevious,
                state.playing ? MediaControl.pause : MediaControl.play,
                MediaControl.skipToNext,
                MediaControl.stop,
              ],
        androidCompactActionIndices: state.stopped ? null : const [0, 1, 2],
        processingState: processing,
        playing: state.playing,
        speed: state.speed,
      ),
    );
  }

  @override
  Future<bool> activate() async {
    // Keep the session active through a chapter transition in the background.
    if (_active) return true;
    if (!_initialized) {
      if (_isIOS) {
        await _voice.autoStopSharedSession(false);
        // On iOS the plugin's awaited speak result never resolves on stop.
        _voice.setCompletionHandler(() => _finish(true));
      } else {
        await _voice.awaitSpeakCompletion(true);
      }
      _voice.setErrorHandler((_) => _finish(false));
      _initialized = true;
    }
    await _session.configure(const AudioSessionConfiguration.speech());
    return _active = await _session.setActive(true);
  }

  void _finish(bool success) {
    final pending = _utterance;
    _utterance = null;
    pending?.complete(success);
  }

  @override
  Future<bool> speak(
    String text,
    double speed,
    ValueChanged<TtsWord> onWord,
  ) async {
    final piper = _piper;
    if (piper != null) {
      final spoken = await piper.speak(text, speed, onWord);
      if (spoken != null) return spoken;
      // The voice failed on this sentence: use the phone's own from here on.
      _piper = null;
      _voiceId = '';
      unawaited(piper.dispose());
    }
    final generation = ++_speechGeneration;
    if (_speechSpeed != speed) {
      await _voice.setSpeechRate(0.5 * novelNarrationBaseRate * speed);
      _speechSpeed = speed;
    }
    // Stay below the Android input cap even for source text without punctuation.
    final chunks = RegExp(
      r'.{1,1500}(?:\s|$)|.{1,1500}',
      unicode: true,
      dotAll: true,
    );
    for (final chunk in chunks.allMatches(text)) {
      if (generation != _speechGeneration) return false;
      final raw = chunk[0]!;
      final utterance = raw.trim();
      if (utterance.isEmpty) continue;
      final offset = chunk.start + raw.indexOf(utterance);
      _voice.setProgressHandler((spoken, start, end, word) {
        if (generation == _speechGeneration &&
            spoken == utterance &&
            start >= 0 &&
            end > start &&
            end <= utterance.length &&
            !word.contains(RegExp(r'\s'))) {
          onWord((start: offset + start, end: offset + end));
        }
      });
      if (_isIOS) {
        final pending = _utterance = Completer<bool>();
        if (await _voice.speak(utterance) != 1) _finish(false);
        if (!await pending.future) return false;
      } else if (await _voice.speak(utterance) != 1) {
        return false;
      }
    }
    return generation == _speechGeneration;
  }

  @override
  void prefetch(List<String> upcoming, double speed) =>
      _piper?.prefetch(upcoming, speed);

  @override
  Future<void> halt() async {
    await _piper?.halt();
    _speechGeneration++;
    _finish(false);
    if (_initialized) await _voice.stop();
  }

  @override
  Future<void> deactivate() async {
    if (!_active) return;
    _active = false;
    await _session.setActive(false);
  }

  @override
  Future<void> play() async => _cubit?.play();

  @override
  Future<void> pause() async => _cubit?.pause();

  @override
  Future<void> stop() async => _cubit?.stop();

  @override
  Future<void> skipToNext() async => _cubit?.next();

  @override
  Future<void> skipToPrevious() async => _cubit?.previous();

  @override
  Future<void> setSpeed(double speed) async => _cubit?.setSpeed(speed);

  @override
  Future<void> onTaskRemoved() => stop();
}
