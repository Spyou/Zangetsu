import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/zmode/metadata_filters.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:watch_app/features/search/meta_filter_options.dart';

/// Builds the filter rows for [kind] and [filters] inside a real context.
Future<List<MetaFilterGroup>> _groups(
  WidgetTester tester,
  ZKind kind,
  MetaFilters filters, {
  bool showStatus = true,
}) async {
  late List<MetaFilterGroup> groups;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          groups = metaFilterGroups(
            context,
            kind,
            filters,
            showStatus: showStatus,
          );
          return const SizedBox();
        },
      ),
    ),
  );
  return groups;
}

void main() {
  group('metaFilterToggled', () {
    const none = MetaFilters();

    test('a genre toggles on and off and keeps the others', () {
      final one = metaFilterToggled(none, 'genres', 'Action')!;
      expect(one.genres, ['Action']);
      final two = metaFilterToggled(one, 'genres', 'Comedy')!;
      expect(two.genres, ['Action', 'Comedy']);
      expect(metaFilterToggled(two, 'genres', 'Action')!.genres, ['Comedy']);
    });

    test('sort always stays on its pick', () {
      final score = metaFilterToggled(none, 'sort', 'score')!;
      expect(score.sort, MetaSort.score);
      expect(metaFilterToggled(score, 'sort', 'score')!.sort, MetaSort.score);
    });

    test('format, status and season go back to Any on a second pick', () {
      final movie = metaFilterToggled(none, 'format', 'movie')!;
      expect(movie.format, MetaFormat.movie);
      expect(metaFilterToggled(movie, 'format', 'movie')!.format, isNull);
      expect(metaFilterToggled(movie, 'format', 'tv')!.format, MetaFormat.tv);

      final airing = metaFilterToggled(none, 'status', 'releasing')!;
      expect(airing.status, MetaStatus.releasing);
      expect(metaFilterToggled(airing, 'status', 'releasing')!.status, isNull);

      final fall = metaFilterToggled(none, 'season', 'fall')!;
      expect(fall.season, MetaSeason.fall);
      expect(metaFilterToggled(fall, 'season', 'fall')!.season, isNull);
    });

    test('year and score parse numbers and toggle back to Any', () {
      final year = metaFilterToggled(none, 'year', '2020')!;
      expect(year.year, 2020);
      expect(metaFilterToggled(year, 'year', '2020')!.year, isNull);

      final score = metaFilterToggled(none, 'score', '70')!;
      expect(score.minScore, 70);
      expect(metaFilterToggled(score, 'score', '70')!.minScore, isNull);
    });

    test('other picks are left alone', () {
      const start = MetaFilters(genres: ['Drama'], year: 2019, adult: true);
      final next = metaFilterToggled(start, 'format', 'tv')!;
      expect(next.genres, ['Drama']);
      expect(next.year, 2019);
      expect(next.adult, isTrue);
    });

    test('an unknown group or choice gives null', () {
      expect(metaFilterToggled(none, 'colour', 'red'), isNull);
      expect(metaFilterToggled(none, 'sort', 'loudest'), isNull);
      expect(metaFilterToggled(none, 'format', 'vinyl'), isNull);
      expect(metaFilterToggled(none, 'status', 'paused'), isNull);
      expect(metaFilterToggled(none, 'season', 'monsoon'), isNull);
      expect(metaFilterToggled(none, 'year', 'last'), isNull);
      expect(metaFilterToggled(none, 'score', 'high'), isNull);
    });
  });

  group('metaFilterGroups', () {
    testWidgets('anime rows come in page order with the picks marked', (
      tester,
    ) async {
      final groups = await _groups(
        tester,
        ZKind.anime,
        const MetaFilters(
          genres: ['Action'],
          sort: MetaSort.score,
          format: MetaFormat.movie,
          minScore: 80,
        ),
      );
      expect(groups.map((g) => g.key), [
        'genres',
        'sort',
        'format',
        'status',
        'season',
        'year',
        'score',
      ]);
      final genres = groups.first;
      expect(genres.multi, isTrue);
      expect(groups.where((g) => g.multi), [genres]);
      expect(genres.choices.map((c) => c.id), metaGenresFor(ZKind.anime));
      List<String> on(String key) => [
        for (final c in groups.firstWhere((g) => g.key == key).choices)
          if (c.on) c.id,
      ];
      expect(on('genres'), ['Action']);
      expect(on('sort'), ['score']);
      expect(on('format'), ['movie']);
      expect(on('status'), isEmpty);
      expect(on('score'), ['80']);
      expect(
        groups.firstWhere((g) => g.key == 'score').choices.map((c) => c.label),
        ['50+', '60+', '70+', '80+', '90+'],
      );
    });

    testWidgets('every choice flips through metaFilterToggled', (tester) async {
      final groups = await _groups(tester, ZKind.anime, const MetaFilters());
      for (final g in groups) {
        for (final c in g.choices) {
          expect(
            metaFilterToggled(const MetaFilters(), g.key, c.id),
            isNotNull,
            reason: '${g.key}/${c.id}',
          );
        }
      }
    });

    testWidgets('movies drop Season, offer two formats; Status can be hidden', (
      tester,
    ) async {
      final groups = await _groups(
        tester,
        ZKind.movie,
        const MetaFilters(),
        showStatus: false,
      );
      expect(groups.map((g) => g.key), [
        'genres',
        'sort',
        'format',
        'year',
        'score',
      ]);
      expect(
        groups.firstWhere((g) => g.key == 'format').choices.map((c) => c.id),
        ['tv', 'movie'],
      );
    });

    testWidgets('the adult genre is only offered with 18+ on', (tester) async {
      List<String> genreIds(List<MetaFilterGroup> groups) => [
        for (final c in groups.first.choices) c.id,
      ];
      final off = await _groups(tester, ZKind.anime, const MetaFilters());
      expect(genreIds(off), isNot(contains(kAdultGenre)));
      final on = await _groups(
        tester,
        ZKind.anime,
        const MetaFilters(adult: true),
      );
      expect(genreIds(on), contains(kAdultGenre));
    });

    testWidgets('groups turn into the JSON the phone remote reads', (
      tester,
    ) async {
      final groups = await _groups(
        tester,
        ZKind.anime,
        const MetaFilters(year: 2020),
      );
      final year = groups.firstWhere((g) => g.key == 'year').toJson();
      expect(year['key'], 'year');
      expect(year['multi'], isFalse);
      expect(year['title'], isA<String>());
      final choices = (year['choices'] as List).cast<Map<String, dynamic>>();
      expect(choices.where((c) => c['on'] == true).map((c) => c['id']), [
        '2020',
      ]);
      expect(choices.first.keys, containsAll(['id', 'label', 'on']));
    });
  });
}
