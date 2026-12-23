import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/playback/watch_history.dart';
import 'package:watch_app/features/home/continue_opening.dart';
import 'package:watch_app/features/player/episode_loading_card.dart';
import 'package:watch_app/l10n/app_localizations.dart';

const _from = Rect.fromLTWH(16, 480, 190, 107);
const _list = [
  Episode(id: 'a', title: 'Episode 7', number: 7, url: '/7'),
  Episode(id: 'b', title: 'Episode 8 - The River', number: 8, url: '/8'),
];

HistoryEntry _entry({String id = 'b', double? number = 8}) => HistoryEntry(
  sourceId: 's',
  showId: 'show',
  showTitle: 'Harbor',
  showUrl: '/show',
  category: 'sub',
  episodeId: id,
  episodeNumber: number,
  episodeUrl: '/8',
  position: const Duration(minutes: 12),
  duration: const Duration(minutes: 24),
  updatedAt: 0,
);

class _Opened {
  final list = Completer<List<Episode>>();
  List<Episode>? played;
  int empty = 0;
  int shownMs = 0;
}

Future<_Opened> _open(WidgetTester tester, {bool upright = true}) async {
  tester.view
    ..physicalSize = const Size(393, 852)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final opened = _Opened();
  late BuildContext home;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Builder(
        builder: (context) {
          home = context;
          return const Scaffold(body: SizedBox.expand());
        },
      ),
    ),
  );
  unawaited(
    Navigator.of(home).push(
      ContinueOpeningRoute(
        entry: _entry(),
        tap: (from: _from, imageUrl: null),
        upright: upright,
        load: () => opened.list.future,
        onReady: (episodes, run) {
          opened.played = episodes;
          opened.shownMs = run.shownMs ?? 0;
        },
        onEmpty: () => opened.empty++,
      ),
    ),
  );
  await tester.pump();
  return opened;
}

Future<void> _pass(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms; i += 20) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  final card = find.byType(EpisodeLoadingCard);

  testWidgets('grows out of the tapped card and ends up where the video goes', (
    tester,
  ) async {
    final opened = await _open(tester);
    expect(tester.getRect(find.byType(ClipRRect).last), _from);
    await _pass(tester, 800);
    expect(find.text('Harbor'), findsWidgets);
    expect(opened.played, isNull);
    opened.list.complete(_list);
    await _pass(tester, 500);
    expect(opened.played, _list);
    expect(opened.shownMs, greaterThan(900));
    expect(find.text('The River'), findsOneWidget);
    expect(
      tester.getRect(find.byType(ClipRRect).last),
      portraitVideoRect(const Size(393, 852), 0),
    );
    // Too late to call off: the player is opening.
    await tester.tapAt(const Offset(200, 800));
    await _pass(tester, 500);
    expect(card, findsOneWidget);
  });

  testWidgets('the player opens as the card arrives, not after', (
    tester,
  ) async {
    final opened = await _open(tester);
    await _pass(tester, 600);
    opened.list.complete(_list);
    await _pass(tester, 100);
    expect(opened.played, isNull);
    await _pass(tester, 100);
    final video = portraitVideoRect(const Size(393, 852), 0);
    expect(opened.played, _list);
    final at = tester.getRect(find.byType(ClipRRect).last);
    expect((at.top - video.top).abs(), lessThan(4));
    await _pass(tester, 400);
    expect(tester.getRect(find.byType(ClipRRect).last), video);
  });

  testWidgets('a landscape player keeps it where it is', (tester) async {
    final opened = await _open(tester, upright: false);
    await _pass(tester, 600);
    final before = tester.getRect(find.byType(ClipRRect).last);
    opened.list.complete(_list);
    await _pass(tester, 500);
    expect(opened.played, _list);
    expect(tester.getRect(find.byType(ClipRRect).last), before);
  });

  for (final (name, close) in <(String, Future<void> Function(WidgetTester))>[
    ('a tap outside', (t) => t.tapAt(const Offset(200, 60))),
    ('the close button', (t) => t.tap(find.byIcon(Icons.close))),
    ('a pull down', (t) => t.drag(card, const Offset(0, 160))),
    ('Back', (t) async => t.binding.handlePopRoute()),
  ]) {
    testWidgets('$name calls it off and nothing plays', (tester) async {
      final opened = await _open(tester);
      await _pass(tester, 600);
      await close(tester);
      await _pass(tester, 600);
      expect(card, findsNothing);
      opened.list.complete(_list);
      await _pass(tester, 600);
      expect(opened.played, isNull);
      expect(opened.empty, 0);
    });
  }

  testWidgets('no episodes, or a failing source, closes it with a message', (
    tester,
  ) async {
    final opened = await _open(tester);
    await _pass(tester, 600);
    opened.list.complete(const []);
    await _pass(tester, 600);
    expect(card, findsNothing);
    expect(opened.empty, 1);
    expect(opened.played, isNull);
  });

  test('finds the saved episode by id, then by number', () {
    expect(continueEpisodeIndex(_entry(), _list), 1);
    expect(continueEpisodeIndex(_entry(id: 'old', number: 7), _list), 0);
    expect(continueEpisodeIndex(_entry(id: 'old', number: null), _list), -1);
  });
}
