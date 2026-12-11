import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:watch_app/features/player/playback_loading_title.dart';

void main() {
  test('artwork keeps cover headers only for the same origin', () {
    const cover = 'https://images.example/cover.jpg';
    const headers = {'Cookie': 'example'};
    expect(
      playbackArtworkHeaders(
        'https://images.example/still.jpg',
        cover,
        headers,
      ),
      headers,
    );
    expect(
      playbackArtworkHeaders('https://other.example/still.jpg', cover, headers),
      isNull,
    );
    expect(
      playbackArtworkHeaders('http://images.example/still.jpg', cover, headers),
      isNull,
    );
    expect(
      playbackArtworkHeaders(
        'https://images.example:8443/still.jpg',
        cover,
        headers,
      ),
      isNull,
    );
  });

  testWidgets('shows the mark and the status, not the show title', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: PlaybackLoadingTitle(title: 'Series', status: 'Starting…'),
      ),
    );
    expect(find.text('Starting…'), findsOneWidget);
    expect(find.text('Series'), findsNothing);
    expect(find.byKey(const ValueKey('loading-mark')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the mark does not move when the speed line comes and goes', (
    tester,
  ) async {
    var bytes = '0';
    await tester.pumpWidget(
      MaterialApp(
        home: PlaybackLoadingTitle(
          title: 'Series',
          status: 'Starting…',
          speed: () async => bytes,
        ),
      ),
    );
    final mark = find.byKey(const ValueKey('loading-mark'));
    final status = find.text('Starting…');
    final markAt = tester.getTopLeft(mark);
    final statusAt = tester.getTopLeft(status);

    bytes = '2097152';
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(find.text('2.0 MB/s'), findsOneWidget);
    expect(tester.getTopLeft(mark), markAt);
    expect(tester.getTopLeft(status), statusAt);

    // A short dip keeps the last value instead of blinking.
    bytes = '0';
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(find.text('2.0 MB/s'), findsOneWidget);

    // Long silence lets it go, still without moving anything.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(tester.getTopLeft(mark), markAt);
    expect(tester.getTopLeft(status), statusAt);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a speed reader wired late does not shift the layout', (
    tester,
  ) async {
    Widget app(Future<String?> Function()? speed) => MaterialApp(
      home: PlaybackLoadingTitle(
        title: 'Series',
        status: 'Starting…',
        speed: speed,
      ),
    );
    await tester.pumpWidget(app(null));
    final mark = find.byKey(const ValueKey('loading-mark'));
    final before = tester.getTopLeft(mark);
    await tester.pumpWidget(app(() async => '0'));
    expect(tester.getTopLeft(mark), before);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reduced motion shows the finished mark and no replay timer', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: PlaybackLoadingTitle(
            title: 'Episode title',
            status: 'Starting playback…',
          ),
        ),
      ),
    );
    expect(find.text('Starting playback…'), findsOneWidget);
    expect(find.byKey(const ValueKey('loading-mark')), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
