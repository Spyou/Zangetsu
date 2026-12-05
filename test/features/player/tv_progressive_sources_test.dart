import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/features/player/tv_progressive_sources.dart';

void main() {
  const first = VideoSource(url: 'https://example.com/first', quality: '720p');
  const later = VideoSource(url: 'https://example.com/later', quality: '1080p');

  test(
    'starts with the first result and keeps later sources for the picker',
    () async {
      final events = StreamController<List<VideoSource>>();
      var calls = 0;
      final lookup = TvProgressiveSources((url, category) {
        calls++;
        expect(url, 'zm://anime/mal:1/ep/1');
        expect(category, 'sub');
        return events.stream;
      });

      final opening = lookup.first('zm://anime/mal:1/ep/1', 'sub');
      events.add(const [first]);
      expect(await opening, const [first]);

      events.add(const [first, later]);
      await Future<void>.delayed(Duration.zero);
      expect(await lookup.latest('zm://anime/mal:1/ep/1', 'sub'), const [
        first,
        later,
      ]);
      expect(calls, 1);

      await lookup.dispose();
      await events.close();
    },
  );

  test('keeps sub and dub resolution separate', () async {
    final lookup = TvProgressiveSources((url, category) {
      return Stream.value(category == 'sub' ? const [first] : const [later]);
    });

    expect(await lookup.first('zm://anime/mal:1/ep/1', 'sub'), const [first]);
    expect(await lookup.first('zm://anime/mal:1/ep/1', 'dub'), const [later]);
    await lookup.dispose();
  });

  test('late mirror metadata replaces the same URL in the picker', () async {
    const enriched = VideoSource(
      url: 'https://example.com/first',
      quality: '720p',
      subtitles: [Subtitle(url: 'https://example.com/hi.vtt', lang: 'hi')],
    );
    final lookup = TvProgressiveSources(
      (url, category) => Stream.value(const [first]),
      poll: (url, category) async => const [enriched],
    );

    expect(await lookup.first('zm://anime/mal:1/ep/1', 'sub'), const [first]);
    expect(await lookup.latest('zm://anime/mal:1/ep/1', 'sub'), const [
      enriched,
    ]);
    await lookup.dispose();
  });

  test(
    'the source picker also includes late mirrors of the winning source',
    () async {
      var polls = 0;
      final lookup = TvProgressiveSources(
        (url, category) => Stream.value(const [first]),
        poll: (url, category) async =>
            ++polls == 1 ? const [first, later] : const <VideoSource>[],
      );

      expect(await lookup.first('zm://anime/mal:1/ep/1', 'sub'), const [first]);
      expect(await lookup.latest('zm://anime/mal:1/ep/1', 'sub'), const [
        first,
        later,
      ]);
      expect(await lookup.latest('zm://anime/mal:1/ep/1', 'sub'), const [
        first,
        later,
      ]);
      await lookup.dispose();
    },
  );

  test('prefetch reuses a successful result for the next episode', () async {
    var calls = 0;
    final lookup = TvProgressiveSources((url, category) {
      calls++;
      return Stream.value(const [first]);
    });
    await lookup.prefetch('episode-2', 'dub');
    await lookup.prefetch('episode-2', 'dub');
    expect(await lookup.first('episode-2', 'dub'), [first]);
    expect(calls, 1);
    await lookup.dispose();
  });

  test(
    'failed prefetch leaves explicit episode playback able to retry',
    () async {
      var calls = 0;
      final lookup = TvProgressiveSources((url, category) {
        return ++calls == 1
            ? Stream.error(StateError('offline'))
            : Stream.value(const [first]);
      });
      await lookup.prefetch('episode-2', 'sub');
      expect(await lookup.first('episode-2', 'sub'), [first]);
      expect(calls, 2);
      await lookup.dispose();
    },
  );

  test('an empty completed sweep does not hang playback', () async {
    final lookup = TvProgressiveSources(
      (url, category) => const Stream.empty(),
    );
    expect(await lookup.first('zm://anime/mal:1/ep/1', 'sub'), isEmpty);
    await lookup.dispose();
  });

  test('addMirrors merges fresh links into latest by url', () async {
    const refreshed = VideoSource(
      url: 'https://example.com/later',
      quality: '1080p',
      label: 'fresh',
    );
    const extra = VideoSource(url: 'https://example.com/extra');
    final lookup = TvProgressiveSources(
      (url, category) => Stream.value(const [first, later]),
    );
    await lookup.first('ep', 'sub');

    lookup.addMirrors('ep', 'sub', const [refreshed, extra]);

    final latest = await lookup.latest('ep', 'sub');
    expect(latest.map((s) => s.url), [first.url, later.url, extra.url]);
    expect(latest[1].label, 'fresh');
    expect(await lookup.latest('ep', 'dub'), const [first, later]);
    await lookup.dispose();
  });

  test('waits for dub links when the first batch is only sub', () async {
    const sub = VideoSource(
      url: 'https://example.com/sub',
      quality: '1080p',
      kind: AudioKind.sub,
    );
    const dub = VideoSource(
      url: 'https://example.com/dub',
      quality: '1080p',
      kind: AudioKind.dub,
    );
    final lookup = TvProgressiveSources(
      (url, category) => Stream.value(const [sub]),
      poll: (url, category) async => const [sub, dub],
    );

    final picked = await lookup.first('zm://anime/mal:1/ep/1', 'dub');
    expect(picked.any((s) => s.kind == AudioKind.dub), isTrue);
    await lookup.dispose();
  });

  test('stops waiting for dub after the time limit', () async {
    const sub = VideoSource(
      url: 'https://example.com/sub',
      quality: '1080p',
      kind: AudioKind.sub,
    );
    final lookup = TvProgressiveSources(
      (url, category) => Stream.value(const [sub]),
      poll: (url, category) async => const [sub],
    );

    final picked = await lookup.first(
      'zm://anime/mal:1/ep/1',
      'dub',
      dubWait: const Duration(milliseconds: 50),
    );
    expect(picked, const [sub]);
    await lookup.dispose();
  });
}
