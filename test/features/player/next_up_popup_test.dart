import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/theme/app_theme.dart';
import 'package:watch_app/features/player/next_up_popup.dart';
import 'package:watch_app/l10n/app_localizations.dart';

void main() {
  testWidgets('NextUpPopup renders spec geometry, deduplicated title, and actions', (
    tester,
  ) async {
    var played = 0;
    var dismissed = 0;
    const ep = Episode(
      id: '2',
      url: 'https://example.com/2',
      title: 'Ep 2 · Sukuna · Sukuna',
      number: 2,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: NextUpPopup(
              episode: ep,
              episodeIndex: 1,
              secondsLeft: 6,
              progress: 0.75,
              preloadState: const NextUpPreloadState(
                targetIndex: 1,
                status: NextUpPreloadStatus.ready,
                sourceLabel: 'TorBox',
              ),
              showTitle: 'Jujutsu Kaisen',
              onPlayNow: () => played++,
              onDismiss: () => dismissed++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('UP NEXT · 6s'), findsOneWidget);
    expect(find.text('Ep 2 · Sukuna'), findsOneWidget);
    expect(find.text('● Ready · TorBox'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);

    final size = tester.getSize(find.byType(NextUpPopup));
    expect(size.width, 212.0);
    expect(size.height, 44.0);

    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    expect(played, 1);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    expect(dismissed, 1);
  });
}
