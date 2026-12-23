import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/watch_history.dart';
import 'package:watch_app/core/theme/app_colors.dart';
import 'package:watch_app/core/theme/app_theme.dart';
import 'package:watch_app/core/ui/content_row.dart';
import 'package:watch_app/core/ui/continue_card.dart';
import 'package:watch_app/core/ui/poster_card.dart';
import 'package:watch_app/features/home/continue_section.dart';
import 'package:watch_app/l10n/app_localizations.dart';

void main() {
  setUp(() {
    ContinueCard.clearPaletteCache();
  });

  group('ContinueCard redesign', () {
    testWidgets(
      'applies poster-tinted scrim, pastel pill, bold title, and pastel subtitle',
      (tester) async {
        const posterRed = Color(0xFFE10600);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 190,
                  height: 107,
                  child: ContinueCard(
                    title: 'Abu Dhabi GP',
                    imageUrl: 'https://example.com/f1.jpg',
                    progress: 0.35,
                    position: const Duration(minutes: 2),
                    duration: const Duration(minutes: 24),
                    seasonNumber: 1,
                    episodeNumber: 1,
                    cellWidth: 190,
                    paletteLoader: (_, _) async => posterRed,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('22m left'), findsOneWidget);
        expect(find.text('Abu Dhabi GP'), findsOneWidget);
        expect(find.text('S1 E1 · Episode 1'), findsOneWidget);

        // Top ~60% remains clear while bottom ~40% uses a poster-tinted scrim.
        final scrim = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('continueCardScrim')),
        );
        final grad = (scrim.decoration as BoxDecoration).gradient!
            as LinearGradient;
        expect(grad.begin, Alignment.bottomCenter);
        expect(grad.end, Alignment.topCenter);
        expect(grad.stops, const [0.0, 0.22, 0.40]);
        expect(grad.colors.last.a, 0.0);
        expect(
          grad.colors.first.toARGB32(),
          isNot(AppColors.defaultBg.withValues(alpha: 0.96).toARGB32()),
        );

        // Top-left pastel pill: r: 999, 8dp inset, light pastel fill + dark bold text.
        final pillPos = tester.widget<Positioned>(
          find.ancestor(
            of: find.byKey(const ValueKey('continueCardPill')),
            matching: find.byType(Positioned),
          ),
        );
        expect(pillPos.top, 8);
        expect(pillPos.left, 8);

        final pillBox = tester.widget<Container>(
          find.byKey(const ValueKey('continueCardPill')),
        );
        final pillDeco = pillBox.decoration! as BoxDecoration;
        expect(pillDeco.borderRadius, BorderRadius.circular(999));
        final expectedColors = continueCardColorsFor(posterRed);
        expect(pillDeco.color, expectedColors.pillBackground);
        expect(pillDeco.color!.computeLuminance(), greaterThan(0.45));

        final pillText = tester.widget<Text>(find.text('22m left'));
        expect(pillText.style?.fontSize, 10);
        expect(pillText.style?.fontWeight, FontWeight.w700);
        expect(pillText.style?.color, expectedColors.pillForeground);
        expect(
          pillText.style!.color!.computeLuminance(),
          lessThan(0.1),
        );

        // Extra-bold title (no logo artwork) + single-line pastel subtitle.
        final titleText = tester.widget<Text>(
          find.byKey(const ValueKey('continueCardTitle')),
        );
        expect(titleText.maxLines, 1);
        expect(titleText.overflow, TextOverflow.ellipsis);
        expect(titleText.style?.fontWeight, FontWeight.w800);
        expect(titleText.style?.color, Colors.white);
        expect(titleText.style?.fontSize, 14.5);

        final subtitleText = tester.widget<Text>(
          find.byKey(const ValueKey('continueCardSubtitle')),
        );
        expect(subtitleText.maxLines, 1);
        expect(subtitleText.overflow, TextOverflow.ellipsis);
        expect(subtitleText.style?.fontSize, 11.5);
        expect(subtitleText.style?.color, expectedColors.subtitleColor);
      },
    );

    testWidgets(
      'keeps Material You accent progress bar un-tinted by poster palette',
      (tester) async {
        final previousAccent = AppColors.accent;
        const materialYouLavender = Color(0xFF9D97F2);
        AppColors.accent = materialYouLavender;
        addTearDown(() => AppColors.accent = previousAccent);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 190,
                  height: 107,
                  child: ContinueCard(
                    title: 'Shinja Zero no Megami',
                    imageUrl: 'https://example.com/blue.jpg',
                    progress: 0.72,
                    position: const Duration(minutes: 6),
                    duration: const Duration(minutes: 24),
                    episodeNumber: 1,
                    episodeTitle: 'Awakening',
                    cellWidth: 190,
                    paletteLoader: (_, _) async => const Color(0xFF2E7DFF),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('18m left'), findsOneWidget);
        expect(find.text('Ep 1 · Awakening'), findsOneWidget);

        final progressPos = tester.widget<Positioned>(
          find.ancestor(
            of: find.byKey(const ValueKey('continueCardProgressTrack')),
            matching: find.byType(Positioned),
          ),
        );
        expect(progressPos.left, 10);
        expect(progressPos.right, 10);
        expect(progressPos.bottom, 4);
        expect(progressPos.height, 3);

        final textPos = tester.widget<Positioned>(
          find.ancestor(
            of: find.byKey(const ValueKey('continueCardTitle')),
            matching: find.byType(Positioned),
          ),
        );
        expect(textPos.bottom, 13);
        expect(
          textPos.bottom!,
          greaterThan(progressPos.bottom! + progressPos.height!),
        );

        final trackClip = tester.widget<ClipRRect>(
          find.ancestor(
            of: find.byKey(const ValueKey('continueCardProgressTrack')),
            matching: find.byType(ClipRRect),
          ).first,
        );
        expect(trackClip.borderRadius, BorderRadius.circular(999));

        final track = tester.widget<ColoredBox>(
          find.byKey(const ValueKey('continueCardProgressTrack')),
        );
        expect(track.color, Colors.white.withValues(alpha: 0.22));

        final fill = tester.widget<ColoredBox>(
          find.byKey(const ValueKey('continueCardProgressFill')),
        );
        expect(fill.color, materialYouLavender);
      },
    );

    testWidgets(
      'falls back cleanly when palette, duration, or episode metadata are missing',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 190,
                  height: 107,
                  child: ContinueCard(
                    title: 'Fallback Show',
                    progress: 0.0,
                    position: Duration.zero,
                    duration: Duration.zero,
                    cellWidth: 190,
                    paletteLoader: (_, _) async => null,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Duration == 0 hides the remaining-time pill; missing episode omits subtitle.
        expect(
          find.byKey(const ValueKey('continueCardPill')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('continueCardSubtitle')),
          findsNothing,
        );

        // Scrim falls back cleanly to dark obsidian.
        final scrim = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('continueCardScrim')),
        );
        final grad = (scrim.decoration as BoxDecoration).gradient!
            as LinearGradient;
        expect(
          grad.colors.first.toARGB32(),
          AppColors.defaultBg.withValues(alpha: 0.96).toARGB32(),
        );
      },
    );

    testWidgets(
      'custom poster hides overlay labels and keeps 3dp progress bar at 4dp bottom',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 190,
                  height: 107,
                  child: ContinueCard(
                    title: 'Custom Art Show',
                    imageUrl: 'https://custom.example/rpdb.jpg',
                    fallbackImageUrl: 'https://example.com/thumb.jpg',
                    progress: 0.45,
                    position: const Duration(minutes: 10),
                    duration: const Duration(minutes: 24),
                    episodeNumber: 2,
                    cellWidth: 190,
                    paletteLoader: (_, _) async => const Color(0xFFE10600),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('continueCardScrim')), findsNothing);
        expect(find.byKey(const ValueKey('continueCardPill')), findsNothing);
        expect(find.byKey(const ValueKey('continueCardTitle')), findsNothing);
        expect(find.byKey(const ValueKey('continueCardSubtitle')), findsNothing);

        final progressPos = tester.widget<Positioned>(
          find.ancestor(
            of: find.byKey(const ValueKey('continueCardProgressTrack')),
            matching: find.byType(Positioned),
          ),
        );
        expect(progressPos.left, 10);
        expect(progressPos.right, 10);
        expect(progressPos.bottom, 4);
        expect(progressPos.height, 3);
      },
    );

    test('formats remaining hours/minutes and episode fallbacks cleanly', () {
      final en = lookupAppLocalizations(const Locale('en'));
      expect(
        formatContinueRemaining(
          en,
          position: const Duration(minutes: 18),
          duration: const Duration(hours: 1, minutes: 30),
        ),
        '1h 12m left',
      );
      expect(
        formatContinueRemaining(
          en,
          position: Duration.zero,
          duration: const Duration(hours: 2),
        ),
        '2h left',
      );
      expect(
        formatContinueRemaining(
          en,
          position: const Duration(minutes: 23, seconds: 30),
          duration: const Duration(minutes: 24),
        ),
        '1m left',
      );
      expect(
        formatContinueRemaining(
          en,
          position: const Duration(minutes: 5),
          duration: Duration.zero,
        ),
        isNull,
      );
      expect(
        formatContinueSubtitle(en, episodeNumber: 4),
        'Episode 4',
      );
      expect(
        formatContinueSubtitle(
          en,
          episodeNumber: 4,
          episodeTitle: 'The Duel',
        ),
        'Ep 4 · The Duel',
      );
      expect(
        formatContinueSubtitle(
          en,
          seasonNumber: 2,
          episodeNumber: 5,
        ),
        'S2 E5 · Episode 5',
      );
    });
  });

  group('ContinueWatchingRow Poster Size scaling', () {
    late Directory temp;

    setUp(() async {
      await sl.reset();
      temp = await Directory.systemTemp.createTemp('continue_poster_size');
      Hive.init(temp.path);
      await PlaybackPrefs.init();
      sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
      sl.registerSingleton<AppMode>(const AppMode(isTv: false));
    });

    tearDown(() async {
      await sl.reset();
      await Hive.close();
      await temp.delete(recursive: true);
    });

    testWidgets(
      'scales 16:9 card dimensions proportionally across small, standard, and large without overflow',
      (tester) async {
        final textScale = ValueNotifier<double>(1.3);
        addTearDown(textScale.dispose);
        HistoryEntry? tapped;
        HistoryEntry? longPressed;
        final entry = HistoryEntry(
          sourceId: 'src',
          showId: 'long-id',
          showTitle:
              'A Very Long Anime Title That Must Ellipsize Cleanly Even On Small Cards',
          showUrl: '/long',
          category: 'sub',
          episodeId: 'ep1',
          episodeNumber: 12,
          episodeUrl: '/long/12',
          position: const Duration(minutes: 2),
          duration: const Duration(hours: 1, minutes: 14),
          updatedAt: 1,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: ValueListenableBuilder<double>(
              valueListenable: textScale,
              builder: (_, scale, child) => MediaQuery(
                data: MediaQueryData(
                  size: const Size(400, 800),
                  textScaler: TextScaler.linear(scale),
                ),
                child: child!,
              ),
              child: PosterCardScope(
                child: Scaffold(
                  body: CustomScrollView(
                    slivers: [
                      ContinueWatchingRow(
                        history: [entry],
                        onSeeAll: () {},
                        onResume: (e, _) => tapped = e,
                        onLongPress: (e) => longPressed = e,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('1h 12m left'), findsOneWidget);
        expect(find.text('Episode 12'), findsOneWidget);

        var row = tester.widget<ContentRow>(find.byType(ContentRow));
        expect(row.itemWidth, 190.0);
        expect(row.itemHeight, 107.0);

        Future<void> setLandscapeSize(PosterCardSize size) async {
          await tester.runAsync(
            () => sl<PlaybackPrefs>().setPosterLandscapeSize(size),
          );
          await tester.pumpAndSettle();
        }

        await setLandscapeSize(PosterCardSize.small);
        expect(tester.takeException(), isNull);
        row = tester.widget<ContentRow>(find.byType(ContentRow));
        expect(row.itemWidth, closeTo(161.5, 0.01));
        expect(row.itemHeight, 91.0);
        expect(row.itemWidth / row.itemHeight, closeTo(16 / 9, 0.01));

        await setLandscapeSize(PosterCardSize.large);
        expect(tester.takeException(), isNull);
        row = tester.widget<ContentRow>(find.byType(ContentRow));
        expect(row.itemWidth, closeTo(218.5, 0.01));
        expect(row.itemHeight, 123.0);
        expect(row.itemWidth / row.itemHeight, closeTo(16 / 9, 0.01));

        await setLandscapeSize(PosterCardSize.small);
        textScale.value = 2;
        await tester.pumpAndSettle();
        final title = find.byKey(const ValueKey('continueCardTitle'));
        final subtitle = find.byKey(const ValueKey('continueCardSubtitle'));
        final badge = find.byKey(const ValueKey('continueCardPill'));
        final fill = find.byKey(const ValueKey('continueCardProgressTrack'));
        final titleText = tester.widget<Text>(title);
        final scaler =
            titleText.textScaler ??
            MediaQuery.textScalerOf(tester.element(title));
        expect(scaler.scale(14.5), 29);
        expect(
          tester.getBottomLeft(badge).dy,
          lessThan(tester.getTopLeft(title).dy),
        );
        expect(
          tester.getBottomLeft(subtitle).dy,
          lessThan(tester.getTopLeft(fill).dy),
        );
        expect(tester.takeException(), isNull);

        // Preserve tap and long-press actions across scaling.
        await tester.tap(find.byType(ContinueCard));
        expect(tapped?.showId, 'long-id');
        await tester.longPress(find.byType(ContinueCard));
        expect(longPressed?.showId, 'long-id');
      },
    );
  });

  group('Continue Watching 12-locale l10n parity', () {
    const locales = [
      'en',
      'ar',
      'de',
      'es',
      'fr',
      'id',
      'it',
      'ja',
      'pt',
      'tr',
      'zh',
      'zh_TW',
    ];

    const requiredKeys = [
      'remainingMinutesLeft',
      'remainingHoursMinutesLeft',
      'remainingHoursLeft',
      'continueSeasonEpisode',
    ];

    test('all 12 ARB files define non-empty Continue Watching keys', () {
      for (final locale in locales) {
        final file = File('lib/l10n/app_$locale.arb');
        expect(file.existsSync(), isTrue, reason: 'Missing ARB for $locale');
        final decoded =
            jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        for (final key in requiredKeys) {
          final value = decoded[key];
          expect(value, isA<String>(), reason: '$locale missing $key');
          expect(
            (value as String).trim(),
            isNotEmpty,
            reason: '$locale has empty $key',
          );
        }
      }
    });

    test('AppLocalizations resolves all 12 locales without errors', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        expect(l10n.remainingMinutesLeft(22), isNotEmpty);
        expect(l10n.remainingHoursMinutesLeft(1, 12), isNotEmpty);
        expect(l10n.remainingHoursLeft(2), isNotEmpty);
        expect(l10n.continueSeasonEpisode(1, '1'), isNotEmpty);
      }
    });
  });
}
