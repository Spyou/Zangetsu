import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/stats/activity_log.dart';
import 'package:watch_app/core/stats/stats_model.dart';

// Wednesday 2026-12-16.
final _today = DateTime(2026, 12, 16, 20);

DayActivity _d(int y, int m, int d, {int e = 0, int c = 0, List<int>? ep}) =>
    DayActivity(
      day: DateTime(y, m, d),
      episodes: e,
      chapters: c,
      episodeParts: ep ?? [0, 0, e, 0],
      chapterParts: const [0, 0, 0, 0],
    );

StatsInputs _in(
  List<DayActivity> days, {
  bool reading = false,
  int total = 10,
}) => StatsInputs(
  reading: reading,
  total: total,
  watchedMs: total * 23 * 60000,
  titlesStarted: 6,
  titlesFinished: 3,
  days: days,
  today: _today,
);

void main() {
  test('no activity: everything is empty and nothing crashes', () {
    final s = computeTrackStats(_in(const []));
    expect(s.hasActivity, isFalse);
    expect(s.streak, 0);
    expect(s.bestStreak, 0);
    expect(s.busiestWeekday, isNull);
    expect(s.busiestPart, isNull);
    expect(s.weeks, everyElement(0));
    expect(s.chips, ['Finisher'], reason: 'from the title counts alone');
    expect(s.perActiveDay, 0);
  });

  test(
    'streak counts back from today, or from yesterday if today is empty',
    () {
      final withToday = computeTrackStats(
        _in([
          _d(2026, 12, 14, e: 1),
          _d(2026, 12, 15, e: 2),
          _d(2026, 12, 16, e: 1),
        ]),
      );
      expect(withToday.streak, 3);
      final noToday = computeTrackStats(
        _in([_d(2026, 12, 14, e: 1), _d(2026, 12, 15, e: 2)]),
      );
      expect(
        noToday.streak,
        2,
        reason: 'not broken until a full day is missed',
      );
      final broken = computeTrackStats(_in([_d(2026, 12, 13, e: 1)]));
      expect(broken.streak, 0);
    },
  );

  test('best streak, active days and month totals', () {
    final s = computeTrackStats(
      _in([
        _d(2026, 11, 28, e: 4),
        _d(2026, 11, 29, e: 1),
        _d(2026, 11, 30, e: 1),
        _d(2026, 12, 2, e: 2),
        _d(2026, 12, 16, e: 3),
      ]),
    );
    expect(s.bestStreak, 3);
    expect(s.activeDays, 5);
    expect(s.thisMonth, 5);
    expect(s.lastMonth, 6);
  });

  test('watching ignores chapters and reading ignores episodes', () {
    final days = [_d(2026, 12, 16, e: 2, c: 7)];
    expect(computeTrackStats(_in(days)).thisMonth, 2);
    expect(computeTrackStats(_in(days, reading: true)).thisMonth, 7);
  });

  test('busiest weekday and time of day', () {
    final s = computeTrackStats(
      _in([
        _d(2026, 12, 11, e: 5, ep: const [0, 0, 5, 0]), // Friday evening
        _d(2026, 12, 14, e: 1, ep: const [1, 0, 0, 0]), // Monday morning
      ]),
    );
    expect(s.busiestWeekday, 4, reason: 'Friday');
    expect(s.busiestPart, DayPart.evening);
  });

  test('weeks and grid cover 12 weeks and mark future days', () {
    final s = computeTrackStats(
      _in([_d(2026, 12, 16, e: 2), _d(2026, 12, 8, e: 1)]),
    );
    expect(s.weeks.length, 12);
    expect(s.weeks.last, 2);
    expect(s.weeks[10], 1);
    expect(s.grid.length, 12);
    expect(s.grid.last[2], greaterThan(0), reason: 'today is a Wednesday');
    expect(s.grid.last[3], -1, reason: 'Thursday has not happened');
    expect(s.thisWeek, 2);
  });

  test('genres: top four plus Others, adding to 100', () {
    final s = computeTrackStats(
      StatsInputs(
        reading: false,
        total: 1,
        watchedMs: 0,
        titlesStarted: 8,
        titlesFinished: 0,
        days: const [],
        today: _today,
        genreCounts: const {
          'Action': 10,
          'Fantasy': 6,
          'Comedy': 4,
          'Drama': 3,
          'Romance': 2,
          'Horror': 1,
        },
        genreTitles: 7,
      ),
    );
    expect(s.genres.map((g) => g.name), [
      'Action',
      'Fantasy',
      'Comedy',
      'Drama',
      'Others',
    ]);
    expect(s.genres.fold<int>(0, (a, g) => a + g.percent), 100);
    expect(s.genreTitles, 7);
  });

  test('chips only appear when earned', () {
    final busy = computeTrackStats(
      _in([for (var d = 1; d <= 30; d++) _d(2026, 11, d, e: d == 5 ? 4 : 1)]),
    );
    expect(busy.chips, containsAll(['Binge-ready', 'Finisher', 'Very active']));
    final quiet = computeTrackStats(_in([_d(2026, 12, 16, e: 1)]));
    expect(quiet.chips, isNot(contains('Binge-ready')));
    expect(quiet.chips, isNot(contains('Very active')));
  });

  test('watch time reads naturally', () {
    expect(watchTimeText(((3 * 24 + 7) * 60) * 60000), '3 days and 7 hours');
    expect(watchTimeText((7 * 60 + 20) * 60000), '7 hours and 20 minutes');
    expect(watchTimeText(40 * 60000), '40 minutes');
    expect(watchTimeText(24 * 60 * 60000), '1 day');
    expect(watchTimeText(0), '0 minutes');
  });

  test('averages', () {
    final s = computeTrackStats(
      _in([_d(2026, 12, 16, e: 2), _d(2026, 12, 15, e: 1)]),
    );
    expect(s.perActiveDay, 5, reason: '10 total over 2 active days');
    expect(s.perTitle, closeTo(10 / 6, 0.001));
    expect(s.avgEpisodeMs, 23 * 60000);
  });
}
