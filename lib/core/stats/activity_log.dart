import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';

import '../profiles/profile_scope.dart';

/// Parts of the day, used for the "when do you watch" insight.
enum DayPart { morning, afternoon, evening, night }

DayPart dayPartOf(int hour) {
  if (hour >= 5 && hour < 12) return DayPart.morning;
  if (hour >= 12 && hour < 17) return DayPart.afternoon;
  if (hour >= 17 && hour < 22) return DayPart.evening;
  return DayPart.night;
}

/// What happened on one calendar day.
class DayActivity {
  const DayActivity({
    required this.day,
    this.episodes = 0,
    this.chapters = 0,
    this.watchedMs = 0,
    this.episodeParts = const [0, 0, 0, 0],
    this.chapterParts = const [0, 0, 0, 0],
  });

  /// Local midnight of the day.
  final DateTime day;
  final int episodes;
  final int chapters;
  final int watchedMs;
  final List<int> episodeParts;
  final List<int> chapterParts;
}

/// A tiny per-day tally of what the profile finished, kept on the phone. One
/// row per day (not per event), so it stays small for years. It only counts
/// from the day it was added; the all-time totals come from the stores.
class StatsActivityLog {
  StatsActivityLog({
    String? Function()? currentProfileId,
    DateTime Function()? now,
  }) : _currentProfileId = currentProfileId,
       _now = now ?? DateTime.now;

  final String? Function()? _currentProfileId;
  final DateTime Function() _now;
  String get _profileId => _currentProfileId?.call() ?? kDefaultProfileId;

  static const String boxName = 'stats_activity';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
  }

  static int _dayNumber(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

  static DateTime _dayFromNumber(int n) =>
      DateTime(n ~/ 10000, n ~/ 100 % 100, n % 100);

  String _key(int dayNumber) => profileScopedKey(_profileId, 'd:$dayNumber');

  /// Notes one finished episode ([ms] long) or chapter, right now.
  Future<void> record({required bool episode, int ms = 0, DateTime? at}) async {
    if (!Hive.isBoxOpen(boxName)) return;
    final now = at ?? _now();
    final n = _dayNumber(now);
    final box = Hive.box(boxName);
    final key = _key(n);
    final prev = box.get(key);
    List<int> parts(String k) => prev is Map && prev[k] is List
        ? [for (final v in prev[k] as List) (v as num).toInt()]
        : [0, 0, 0, 0];
    final ep = parts('ep');
    final cp = parts('cp');
    final part = dayPartOf(now.hour).index;
    if (episode) {
      ep[part]++;
    } else {
      cp[part]++;
    }
    int num0(String k) => prev is Map ? ((prev[k] as num?)?.toInt() ?? 0) : 0;
    await box.put(key, {
      'day': n,
      'e': num0('e') + (episode ? 1 : 0),
      'c': num0('c') + (episode ? 0 : 1),
      'ms': num0('ms') + (episode ? ms : 0),
      'ep': ep,
      'cp': cp,
    });
  }

  /// One time per profile (true when it ran): seeds the log from what the app already knows (the
  /// last finished episode / chapter of each title and when it happened), so
  /// the page isn't empty on day one. Older finishes of the same title can't
  /// be recovered, so this is a floor, not the full history.
  Future<bool> backfillOnce({
    required Iterable<({DateTime at, int ms})> episodes,
    required Iterable<DateTime> chapters,
  }) async {
    if (!Hive.isBoxOpen(boxName)) return false;
    final flag = profileScopedKey(_profileId, 'backfilled');
    final box = Hive.box(boxName);
    if (box.get(flag) == true) return false;
    await box.put(flag, true);
    for (final e in episodes) {
      await record(episode: true, ms: e.ms, at: e.at);
    }
    for (final c in chapters) {
      await record(episode: false, at: c);
    }
    return true;
  }

  /// Every recorded day for the active profile, oldest first.
  List<DayActivity> all() {
    if (!Hive.isBoxOpen(boxName)) return const [];
    final box = Hive.box(boxName);
    final out = <DayActivity>[];
    for (final key in box.keys) {
      if (!profileOwnsKey(key, _profileId)) continue;
      final v = box.get(key);
      if (v is! Map || v['day'] is! num) continue;
      List<int> parts(String k) => v[k] is List
          ? [for (final p in v[k] as List) (p as num).toInt()]
          : [0, 0, 0, 0];
      out.add(
        DayActivity(
          day: _dayFromNumber((v['day'] as num).toInt()),
          episodes: (v['e'] as num?)?.toInt() ?? 0,
          chapters: (v['c'] as num?)?.toInt() ?? 0,
          watchedMs: (v['ms'] as num?)?.toInt() ?? 0,
          episodeParts: parts('ep'),
          chapterParts: parts('cp'),
        ),
      );
    }
    out.sort((a, b) => a.day.compareTo(b.day));
    return out;
  }
}
