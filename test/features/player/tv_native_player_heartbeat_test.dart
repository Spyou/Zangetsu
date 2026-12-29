import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/playback/watch_history.dart';
import 'package:watch_app/core/supabase/supabase_service.dart';
import 'package:watch_app/features/player/tv_native_player.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('zangetsu/tv_player');
  late Directory directory;
  late Completer<Map<String, dynamic>> closed;
  late WatchHistory history;
  late _Resume resume;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tv-heartbeat-test');
    Hive.init(directory.path);
    await PlaybackPrefs.init();
    await WatchHistory.init();
    sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
    history = WatchHistory(SupabaseService(), () => null); // signed out
    sl.registerSingleton<WatchHistory>(history);
    resume = _Resume();
    closed = Completer();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) {
      if (call.method == 'launch') return closed.future;
      return Future.value();
    });
    unawaited(
      TvNativePlayer.play(
        sourceId: 'src',
        episodes: const [Episode(id: '1', title: 'Episode 1', url: 'u/1')],
        startIndex: 0,
        resume: resume,
        resolveSources: (_) async => const [VideoSource(url: 'https://h/a')],
        showUrl: 'https://show',
        showTitle: 'Show',
        category: 'sub',
      ),
    );
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() async {
    if (!closed.isCompleted) closed.complete({'launched': true});
    await Future<void>.delayed(Duration.zero);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await sl.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> tick({
    required bool playing,
    int pos = 30000,
    int dur = 600000,
  }) async {
    await TvNativePlayer.debugHandleNativeCall(
      MethodCall('trackingTick', {
        'index': 0,
        'positionMs': pos,
        'durationMs': dur,
        'playing': playing,
      }),
    );
    await Future<void>.delayed(Duration.zero);
  }

  test(
    'the heartbeat puts the title in Continue Watching while it plays',
    () async {
      await tick(playing: true);
      final row = history.recent();
      expect(row.map((e) => e.showTitle), ['Show']);
      expect(row.single.position, const Duration(seconds: 30));
      expect(resume.saved, 1);
    },
  );

  test('a paused or not-yet-started heartbeat saves nothing', () async {
    await tick(playing: false);
    await tick(playing: true, pos: 0);
    await tick(playing: true, dur: 0);
    expect(history.recent(), isEmpty);
    expect(resume.saved, 0);
  });

  test("the user's own file resumes but stays out of history", () async {
    unawaited(
      TvNativePlayer.play(
        sourceId: 'local:file',
        episodes: const [Episode(id: 'f', title: 'a.mkv', url: 'content://f')],
        startIndex: 0,
        resume: resume,
        resolveSources: (_) async => const [VideoSource(url: 'content://f')],
        showTitle: 'a.mkv',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await tick(playing: true);
    expect(resume.saved, 1);
    expect(history.recent(), isEmpty);
  });
}

class _Resume implements ResumeStore {
  int saved = 0;

  @override
  Future<void> save(
    String sourceId,
    String showId,
    String episodeId,
    Duration position,
    Duration duration,
  ) async => saved++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
