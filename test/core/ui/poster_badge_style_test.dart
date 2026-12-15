import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/theme/app_colors.dart';
import 'package:watch_app/core/ui/continue_card.dart';
import 'package:watch_app/core/ui/poster_card.dart';

Widget _poster({bool showTopBadges = true}) => MaterialApp(
  home: Scaffold(
    body: SizedBox(
      width: 180,
      height: 270,
      child: PosterCard(
        title: 'Poster',
        tags: const ['SUB'],
        scoreBadge: showTopBadges ? 86 : null,
        topLeftBadge: showTopBadges ? '3/12' : null,
      ),
    ),
  ),
);

BoxDecoration _pill(WidgetTester tester, String label) {
  final container = find
      .ancestor(of: find.text(label), matching: find.byType(Container))
      .first;
  return tester.widget<Container>(container).decoration! as BoxDecoration;
}

List<LinearGradient> _scrims(WidgetTester tester) => tester
    .widgetList<DecoratedBox>(
      find.descendant(
        of: find.byType(PosterCard),
        matching: find.byType(DecoratedBox),
      ),
    )
    .map((widget) => (widget.decoration as BoxDecoration).gradient)
    .whereType<LinearGradient>()
    .toList();

void main() {
  late Directory directory;
  late PlaybackPrefs prefs;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('poster_badge_style');
    Hive.init(directory.path);
    await Hive.openBox(PlaybackPrefs.boxName);
    prefs = PlaybackPrefs();
    GetIt.I.registerSingleton<PlaybackPrefs>(prefs);
  });

  tearDown(() async {
    await GetIt.I.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('default style uses pastel pills and top and bottom scrims', (
    tester,
  ) async {
    await tester.pumpWidget(_poster());
    final palette = continueCardColorsFor(null);
    expect(prefs.posterBadgeStyle, PosterBadgeStyle.tinted);
    for (final label in ['SUB', '8.6', '3/12']) {
      expect(_pill(tester, label).color, palette.pillBackground);
      expect(_pill(tester, label).borderRadius, BorderRadius.circular(999));
      expect(
        tester.widget<Text>(find.text(label)).style!.color,
        palette.pillForeground,
      );
    }
    expect(
      tester.widget<Icon>(find.byIcon(Icons.star_rounded)).color,
      palette.pillForeground,
    );
    final scrims = _scrims(tester);
    expect(scrims, hasLength(2));
    expect(scrims[0].begin, Alignment.bottomCenter);
    expect(scrims[0].colors.first, palette.scrimColor.withValues(alpha: 0.96));
    expect(scrims[1].begin, Alignment.topCenter);
    expect(scrims[1].colors.first, palette.scrimColor.withValues(alpha: 0.52));
  });

  testWidgets('switching to Classic restyles mounted cards', (tester) async {
    await tester.pumpWidget(_poster());
    await tester.runAsync(
      () => prefs.setPosterBadgeStyle(PosterBadgeStyle.classic),
    );
    await tester.pump();

    expect(PlaybackPrefs().posterBadgeStyle, PosterBadgeStyle.classic);
    for (final label in ['SUB', '8.6']) {
      expect(_pill(tester, label).color, Colors.black.withValues(alpha: 0.6));
      expect(_pill(tester, label).borderRadius, BorderRadius.circular(4));
    }
    expect(_pill(tester, '3/12').color, AppColors.accent);
    expect(_scrims(tester).single.colors.first, const Color(0x8C0B0B0F));
  });

  testWidgets(
    'tinted cards only draw the top scrim when a top badge is visible',
    (tester) async {
      await tester.pumpWidget(_poster(showTopBadges: false));
      expect(_scrims(tester).single.begin, Alignment.bottomCenter);
    },
  );
}
