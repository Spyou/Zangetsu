import 'activity_log.dart';

/// Everything the Stats page shows for ONE track (watching or reading), worked
/// out from plain inputs so it can be tested without any storage.
class StatsInputs {
  const StatsInputs({
    required this.reading,
    required this.total,
    required this.watchedMs,
    required this.titlesStarted,
    required this.titlesFinished,
    required this.days,
    required this.today,
    this.genreCounts = const {},
    this.genreTitles = 0,
    this.balanceA = 0,
    this.balanceB = 0,
  });

  /// False = watching (episodes), true = reading (chapters).
  final bool reading;

  /// Episodes finished or chapters read, all time.
  final int total;

  /// Runtime of the finished episodes (watching only).
  final int watchedMs;

  final int titlesStarted;
  final int titlesFinished;

  /// The activity log for this profile (any order).
  final List<DayActivity> days;
  final DateTime today;

  /// Genre name -> how many titles carry it, and how many titles had genres.
  final Map<String, int> genreCounts;
  final int genreTitles;

  /// Series / movies, or manga / novels.
  final int balanceA;
  final int balanceB;
}

class GenreShare {
  const GenreShare(this.name, this.percent);
  final String name;
  final int percent;
}

class TrackStats {
  const TrackStats({
    required this.total,
    required this.watchedMs,
    required this.titlesStarted,
    required this.titlesFinished,
    required this.thisMonth,
    required this.lastMonth,
    required this.weeks,
    required this.grid,
    required this.streak,
    required this.bestStreak,
    required this.activeDays,
    required this.thisWeek,
    required this.weekdays,
    required this.busiestWeekday,
    required this.parts,
    required this.busiestPart,
    required this.genres,
    required this.genreTitles,
    required this.titlesStartedForGenres,
    required this.balanceA,
    required this.balanceB,
    required this.chips,
    required this.perActiveDay,
    required this.perTitle,
    required this.avgEpisodeMs,
    required this.hasActivity,
  });

  final int total;
  final int watchedMs;
  final int titlesStarted;
  final int titlesFinished;

  /// Finished this month and last month (from the log).
  final int thisMonth;
  final int lastMonth;

  /// Finished per week for the last 12 weeks, oldest first.
  final List<int> weeks;

  /// 12 columns (weeks, oldest first) x 7 rows (Mon..Sun): 0 = nothing, 1-4 =
  /// how busy, -1 = a day that hasn't happened yet.
  final List<List<int>> grid;
  final int streak;
  final int bestStreak;
  final int activeDays;
  final int thisWeek;

  /// Finished per weekday (Mon..Sun) and the busiest one (null with no data).
  final List<int> weekdays;
  final int? busiestWeekday;

  /// Finished per part of the day, in [DayPart] order, and the busiest.
  final List<int> parts;
  final DayPart? busiestPart;

  final List<GenreShare> genres;
  final int genreTitles;
  final int titlesStartedForGenres;
  final int balanceA;
  final int balanceB;
  final List<String> chips;

  final double perActiveDay;
  final double perTitle;
  final int avgEpisodeMs;

  /// False until the log has recorded anything.
  final bool hasActivity;
}

DateTime _midnight(DateTime d) => DateTime(d.year, d.month, d.day);

/// Monday of the week [d] is in.
DateTime _weekStart(DateTime d) =>
    _midnight(d).subtract(Duration(days: d.weekday - 1));

TrackStats computeTrackStats(StatsInputs i) {
  final today = _midnight(i.today);
  final perDay = <DateTime, int>{};
  final partsTotals = [0, 0, 0, 0];
  final weekdayTotals = List<int>.filled(7, 0);
  var monthCount = 0;
  var lastMonthCount = 0;
  final lastMonthStart = DateTime(today.year, today.month - 1);
  for (final d in i.days) {
    final n = i.reading ? d.chapters : d.episodes;
    if (n <= 0) continue;
    final day = _midnight(d.day);
    perDay[day] = (perDay[day] ?? 0) + n;
    final parts = i.reading ? d.chapterParts : d.episodeParts;
    for (var p = 0; p < 4 && p < parts.length; p++) {
      partsTotals[p] += parts[p];
    }
    weekdayTotals[day.weekday - 1] += n;
    if (day.year == today.year && day.month == today.month) monthCount += n;
    if (day.year == lastMonthStart.year && day.month == lastMonthStart.month) {
      lastMonthCount += n;
    }
  }

  // 12 weeks ending with the current one.
  final firstWeek = _weekStart(today).subtract(const Duration(days: 7 * 11));
  final weeks = List<int>.filled(12, 0);
  final grid = [for (var w = 0; w < 12; w++) List<int>.filled(7, 0)];
  var maxDay = 1;
  for (final n in perDay.values) {
    if (n > maxDay) maxDay = n;
  }
  for (var w = 0; w < 12; w++) {
    for (var r = 0; r < 7; r++) {
      final day = firstWeek.add(Duration(days: w * 7 + r));
      if (day.isAfter(today)) {
        grid[w][r] = -1;
        continue;
      }
      final n = perDay[day] ?? 0;
      weeks[w] += n;
      grid[w][r] = n == 0 ? 0 : (1 + (n * 3 / maxDay).ceil().clamp(0, 3));
    }
  }

  // Streak: consecutive active days ending today (or yesterday, if today is
  // still empty, so the number doesn't vanish at midnight).
  var streak = 0;
  var cursor = today;
  if ((perDay[cursor] ?? 0) == 0) {
    cursor = cursor.subtract(const Duration(days: 1));
  }
  while ((perDay[cursor] ?? 0) > 0) {
    streak++;
    cursor = cursor.subtract(const Duration(days: 1));
  }
  final active = perDay.keys.toList()..sort();
  var best = 0;
  var run = 0;
  DateTime? prev;
  for (final d in active) {
    run = prev != null && d.difference(prev).inDays == 1 ? run + 1 : 1;
    if (run > best) best = run;
    prev = d;
  }

  int? argMax(List<int> v) {
    var bi = -1;
    var bv = 0;
    for (var k = 0; k < v.length; k++) {
      if (v[k] > bv) {
        bv = v[k];
        bi = k;
      }
    }
    return bi < 0 ? null : bi;
  }

  final partIdx = argMax(partsTotals);
  final bestDay = perDay.values.fold<int>(0, (a, b) => b > a ? b : a);

  // Genres: top four, the rest as "Others".
  final tags = i.genreCounts.values.fold<int>(0, (a, b) => a + b);
  final sorted = i.genreCounts.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final genres = <GenreShare>[];
  if (tags > 0) {
    var used = 0;
    for (final e in sorted.take(4)) {
      final pct = (e.value * 100 / tags).round();
      genres.add(GenreShare(e.key, pct));
      used += pct;
    }
    final rest = 100 - used;
    if (sorted.length > 4 && rest > 0) genres.add(GenreShare('Others', rest));
  }

  final chips = <String>[];
  if (bestDay >= (i.reading ? 10 : 3)) {
    chips.add(i.reading ? 'Marathon reader' : 'Binge-ready');
  }
  if (i.titlesStarted >= 5 && i.titlesFinished * 2 >= i.titlesStarted) {
    chips.add('Finisher');
  }
  if (perDay.length >= 30) chips.add('Very active');

  return TrackStats(
    total: i.total,
    watchedMs: i.watchedMs,
    titlesStarted: i.titlesStarted,
    titlesFinished: i.titlesFinished,
    thisMonth: monthCount,
    lastMonth: lastMonthCount,
    weeks: weeks,
    grid: grid,
    streak: streak,
    bestStreak: best,
    activeDays: perDay.length,
    thisWeek: weeks.last,
    weekdays: weekdayTotals,
    busiestWeekday: argMax(weekdayTotals),
    parts: partsTotals,
    busiestPart: partIdx == null ? null : DayPart.values[partIdx],
    genres: genres,
    genreTitles: i.genreTitles,
    titlesStartedForGenres: i.titlesStarted,
    balanceA: i.balanceA,
    balanceB: i.balanceB,
    chips: chips,
    perActiveDay: perDay.isEmpty ? 0 : i.total / perDay.length,
    perTitle: i.titlesStarted == 0 ? 0 : i.total / i.titlesStarted,
    avgEpisodeMs: i.total == 0 ? 0 : (i.watchedMs / i.total).round(),
    hasActivity: perDay.isNotEmpty,
  );
}

/// "3 days and 7 hours", "7 hours and 20 minutes", "40 minutes".
String watchTimeText(int ms) {
  final minutes = ms ~/ 60000;
  final days = minutes ~/ 1440;
  final hours = minutes % 1440 ~/ 60;
  final mins = minutes % 60;
  String u(int n, String w) => '$n $w${n == 1 ? '' : 's'}';
  if (days > 0) {
    return hours > 0
        ? '${u(days, 'day')} and ${u(hours, 'hour')}'
        : u(days, 'day');
  }
  if (hours > 0) {
    return mins > 0
        ? '${u(hours, 'hour')} and ${u(mins, 'minute')}'
        : u(hours, 'hour');
  }
  return u(mins, 'minute');
}
