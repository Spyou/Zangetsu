import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/home_section.dart';
import 'package:watch_app/core/models/media_detail.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/provider/base_provider.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';

/// Answers each getVideoSources call from a queue of futures, and counts calls.
class _QueuedProvider implements BaseProvider {
  _QueuedProvider(this.sourceId, this.answers);

  @override
  final String sourceId;
  final List<Future<List<VideoSource>> Function()> answers;
  final List<String> calls = [];

  @override
  String get displayName => sourceId;

  @override
  Future<List<VideoSource>> getVideoSources(
    String episodeUrl, {
    bool fast = false,
  }) {
    calls.add(episodeUrl);
    return answers[calls.length - 1]();
  }

  @override
  Future<ProviderInfo> getInfo() => throw UnimplementedError();
  @override
  Future<List<HomeSection>?> getHome({String category = 'sub'}) =>
      throw UnimplementedError();
  @override
  Future<List<MediaItem>> popular({
    String category = 'sub',
    int dateRange = 7,
    int page = 1,
  }) => throw UnimplementedError();
  @override
  Future<List<MediaItem>> search(
    String query,
    int page, {
    String category = '',
  }) => throw UnimplementedError();
  @override
  Future<MediaDetail> getDetail(String url, {String category = 'sub'}) =>
      throw UnimplementedError();
  @override
  Future<List<Episode>> getEpisodes(String url, {String category = 'sub'}) =>
      throw UnimplementedError();
}

const _a = VideoSource(url: 'https://cdn/a.m3u8');
const _b = VideoSource(url: 'https://cdn/b.m3u8');

(SourceRepository, _QueuedProvider) _harness(
  List<Future<List<VideoSource>> Function()> answers,
) {
  final ani = AniyomiManager();
  final fake = _QueuedProvider('ani:x', answers);
  ani.register(fake);
  final repo = SourceRepository(
    manager: ProviderManager(dio: Dio()),
    csManager: CloudStreamManager(),
    aniManager: ani,
    activeSource: ActiveSourceCubit(),
    prefs: PlaybackPrefs(),
  );
  return (repo, fake);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<List<VideoSource>> fast(SourceRepository r, String ep) =>
      r.sources(ep, sourceId: 'ani:x', fast: true);

  test('two overlapping fast lookups make one request', () async {
    final gate = Completer<List<VideoSource>>();
    final (repo, fake) = _harness([() => gate.future]);

    final early = fast(repo, 'ep2'); // the look-up near the end of ep 1
    final tap = fast(repo, 'ep2'); // the user tapping Next meanwhile
    await Future<void>.delayed(Duration.zero);
    gate.complete([_a]);

    expect(await early, [_a]);
    expect(await tap, [_a]);
    expect(fake.calls, ['ep2']);
  });

  test('a finished lookup is served from the cache, not repeated', () async {
    final (repo, fake) = _harness([
      () async => [_a],
    ]);
    await fast(repo, 'ep2');
    expect(await fast(repo, 'ep2'), [_a]);
    expect(fake.calls, ['ep2']);
  });

  // The guard behind the whole change: sharing must never make Play worse
  // than before, so a failed shared lookup is not inherited.
  test('a failed shared lookup does not fail the joiner', () async {
    final gate = Completer<List<VideoSource>>();
    final (repo, fake) = _harness([
      () => gate.future,
      () async => [_b],
    ]);

    final owner = fast(repo, 'ep2');
    final ownerResult = expectLater(owner, throwsA(isA<StateError>()));
    final joiner = fast(repo, 'ep2');
    await Future<void>.delayed(Duration.zero);
    gate.completeError(StateError('source down'));

    await ownerResult;
    expect(await joiner, [_b]); // resolved fresh by itself
    expect(fake.calls, ['ep2', 'ep2']);
  });

  test('a joiner of an empty answer resolves fresh', () async {
    final gate = Completer<List<VideoSource>>();
    final (repo, fake) = _harness([
      () => gate.future,
      () async => [_b],
    ]);

    final owner = fast(repo, 'ep2');
    final joiner = fast(repo, 'ep2');
    await Future<void>.delayed(Duration.zero);
    gate.complete(const []);

    expect(await owner, isEmpty);
    expect(await joiner, [_b]);
    expect(fake.calls, ['ep2', 'ep2']);
  });

  test('an empty answer is never cached', () async {
    final (repo, fake) = _harness([
      () async => const [],
      () async => [_a],
    ]);
    expect(await fast(repo, 'ep2'), isEmpty);
    expect(await fast(repo, 'ep2'), [_a]);
    expect(fake.calls, ['ep2', 'ep2']);
  });

  test('different episodes are never joined', () async {
    final g1 = Completer<List<VideoSource>>();
    final g2 = Completer<List<VideoSource>>();
    final (repo, fake) = _harness([() => g1.future, () => g2.future]);

    final one = fast(repo, 'ep2');
    final two = fast(repo, 'ep3');
    await Future<void>.delayed(Duration.zero);
    g1.complete([_a]);
    g2.complete([_b]);

    expect(await one, [_a]);
    expect(await two, [_b]);
    expect(fake.calls, ['ep2', 'ep3']);
  });

  // Reload/Retry: the links are dead, so it must not join the old lookup and
  // the old lookup's late answer must not refill the cache.
  test('a reload does not join a lookup that started before it', () async {
    final stale = Completer<List<VideoSource>>();
    final (repo, fake) = _harness([
      () => stale.future,
      () async => [_b],
    ]);

    final before = fast(repo, 'ep2');
    await Future<void>.delayed(Duration.zero);
    repo.invalidateSources('ep2', sourceId: 'ani:x', includePrefetch: true);

    expect(await fast(repo, 'ep2'), [_b]); // its own lookup
    expect(fake.calls, ['ep2', 'ep2']);

    stale.complete([_a]); // late answer from before the reload
    expect(await before, [_a]); // its own caller still gets it
    expect(await fast(repo, 'ep2'), [_b]); // but the cache keeps the new links
    expect(fake.calls, ['ep2', 'ep2']);
  });

  // A caller already waiting when the reload happens must not come back with
  // the links from before it.
  test(
    'a caller waiting during a reload does not return the old links',
    () async {
      final stale = Completer<List<VideoSource>>();
      final (repo, fake) = _harness([
        () => stale.future,
        () async => [_b],
      ]);

      final owner = fast(repo, 'ep2');
      final waiter = fast(repo, 'ep2'); // joined, now waiting on the owner
      await Future<void>.delayed(Duration.zero);
      repo.invalidateSources('ep2', sourceId: 'ani:x', includePrefetch: true);
      stale.complete([_a]); // answer from before the reload

      expect(await owner, [_a]); // the owner's own caller still gets it
      expect(await waiter, [_b]); // the waiter resolves fresh instead
      expect(fake.calls, ['ep2', 'ep2']);
    },
  );

  // A lookup that never answers must not hold every later caller forever.
  test('a hung lookup is not waited on forever', () async {
    final never = Completer<List<VideoSource>>();
    final (repo, fake) = _harness([
      () => never.future,
      () async => [_b],
    ]);
    repo.fastJoinWait = const Duration(milliseconds: 50);

    final stuck = fast(repo, 'ep2');
    final next = fast(repo, 'ep2');

    expect(await next, [_b]);
    expect(fake.calls, ['ep2', 'ep2']);
    never.complete(const []);
    await stuck;
  });
}
