import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/features/player/episode_loading_card.dart';
import 'package:watch_app/l10n/app_localizations.dart';

const _info = EpisodeCardInfo(
  number: '8',
  show: 'Show',
  name: 'The River',
  meta: 'Season 2 · Episode 8',
);

Widget _app(
  EpisodeCardRun run, {
  Key? key,
  bool still = false,
  Future<String?> Function()? speed,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Center(
      key: key,
      child: SizedBox(
        width: 760,
        height: 352,
        child: EpisodeLoadingCard(
          run: run,
          info: _info,
          status: 'Starting stream…',
          speed: speed,
        ),
      ),
    ),
  ),
);

Future<void> _pass(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms; i += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('a fast video never shows the card', (tester) async {
    final run = EpisodeCardRun()..begin();
    await tester.pumpWidget(_app(run));
    await _pass(tester, 300);
    expect(find.text('The River'), findsNothing);
    run.leave();
    await _pass(tester, 1000);
    expect(find.text('The River'), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('a slow video shows it, and it fades away when ready', (
    tester,
  ) async {
    final run = EpisodeCardRun()..begin();
    await tester.pumpWidget(_app(run));
    await _pass(tester, 1600);
    expect(find.text('The River'), findsOneWidget);
    expect(find.text('Starting stream…'), findsOneWidget);
    run.leave();
    await _pass(tester, 100);
    expect(run.active, isTrue);
    await _pass(tester, 200);
    expect(run.active, isFalse);
    expect(find.text('The River'), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('carries on when it is rebuilt in another place', (tester) async {
    final run = EpisodeCardRun()..begin();
    await tester.pumpWidget(_app(run, key: const ValueKey(1)));
    await _pass(tester, 600);
    expect(run.up, isTrue);
    await tester.pumpWidget(_app(run, key: const ValueKey(2)));
    expect(find.text('The River'), findsOneWidget);
    run.dismiss();
    await tester.pump();
    expect(find.text('The River'), findsNothing);
  });

  testWidgets('the next episode keeps the old picture during the hold', (
    tester,
  ) async {
    final run = EpisodeCardRun()..begin(from: '7', solid: false);
    await tester.pumpWidget(_app(run));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.descendant(
        of: find.byType(EpisodeLoadingCard),
        matching: find.byType(ColoredBox),
      ),
      findsNothing,
    );
    await _pass(tester, 1200);
    expect(find.text('The River'), findsOneWidget);
    // Tapping Next again while it is up goes straight to the new number.
    run.begin(from: '8', solid: false);
    expect(run.up, isTrue);
    run.dismiss();
    await tester.pump();
  });

  testWidgets('without motion it stands still and leaves at once', (
    tester,
  ) async {
    final run = EpisodeCardRun()..begin();
    await tester.pumpWidget(_app(run, still: true));
    await _pass(tester, 500);
    expect(find.text('The River'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    run.leave();
    await _pass(tester, 100);
    expect(run.active, isFalse);
  });

  testWidgets('shows the speed and holds it over a short dip', (tester) async {
    var bytes = '2097152';
    final run = EpisodeCardRun()..begin();
    await tester.pumpWidget(_app(run, speed: () async => bytes));
    await _pass(tester, 1600);
    expect(find.text('2.0 MB/s'), findsOneWidget);
    bytes = '0';
    await _pass(tester, 800);
    expect(find.text('2.0 MB/s'), findsOneWidget);
    await _pass(tester, 3000);
    expect(find.text('2.0 MB/s'), findsNothing);
    run.dismiss();
    await tester.pump();
  });

  testWidgets('says what the episode is', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    EpisodeCardInfo info(Episode? ep, {bool movie = false}) =>
        EpisodeCardInfo.of(context, show: 'Show', isMovie: movie, episode: ep);
    const ep = Episode(
      id: 'e',
      title: 'Episode 7 - The River',
      number: 7,
      season: 2,
      url: '/e',
    );
    expect(info(ep).number, '7');
    expect(info(ep).name, 'The River');
    expect(info(ep).meta, 'Season 2 · Episode 7');
    expect(info(ep, movie: true).number, isNull);
    expect(info(ep, movie: true).name, 'Show');
    expect(info(null).name, 'Show');
    expect(episodeCardNumber(12.5), '12.5');
    expect(episodeCardNumber(double.nan), isNull);
  });
}
