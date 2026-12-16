import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/di/injector.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/models/watch_status.dart';
import '../../core/playback/list_status_store.dart';
import '../../core/playback/my_list.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/watch_history.dart';
import '../../core/reading/read_history.dart';
import '../../core/reading/read_store.dart';
import '../../core/stats/activity_log.dart';
import '../../core/stats/genre_cache.dart';
import '../../core/tracker/tracker.dart' show MediaKind;
import '../../core/stats/stats_model.dart';

class StatsState {
  const StatsState({required this.watching, required this.reading});
  final TrackStats watching;
  final TrackStats reading;
}

/// Works out the active profile's stats once when the page opens. Everything
/// is read from data already on the phone; nothing here touches the network.
class StatsCubit extends Cubit<StatsState> {
  StatsCubit() : super(_compute()) {
    _backfill();
    _fillGenres();
  }

  /// Looks up genres for finished titles AniList hasn't been asked about yet,
  /// then redraws. Quietly does nothing when offline.
  Future<void> _fillGenres() async {
    if (!sl.isRegistered<StatsGenreCache>()) return;
    final cache = sl<StatsGenreCache>();
    final a = await cache.fill(MediaKind.anime, _malIds(false));
    final m = await cache.fill(MediaKind.manga, _malIds(true));
    final t = await cache.fillTmdb(_tmdbIds());
    if ((a || m || t) && !isClosed) emit(_compute());
  }

  /// Genres the library already holds for finished titles: no lookup needed.
  static Map<String, List<String>> _libraryGenres(bool reading) {
    if (!sl.isRegistered<MyListStore>()) return {};
    final done = reading
        ? (sl.isRegistered<ReadStore>()
              ? sl<ReadStore>().finishedShowKeys()
              : <String>{})
        : (sl.isRegistered<ResumeStore>()
              ? sl<ResumeStore>().finishedShowKeys()
              : <String>{});
    return {
      for (final m in sl<MyListStore>().all())
        if (m.genres.isNotEmpty && done.contains('${m.sourceId}::${m.id}'))
          '${m.sourceId}::${m.id}': m.genres,
    };
  }

  static List<int> _malIds(bool reading) {
    final have = _libraryGenres(reading).keys.toSet();
    if (reading) {
      final done = sl.isRegistered<ReadStore>()
          ? sl<ReadStore>().finishedShowKeys()
          : <String>{};
      final entries = sl.isRegistered<ReadHistory>()
          ? sl<ReadHistory>().all()
          : <ReadEntry>[];
      return [
        for (final r in entries)
          if (done.contains('${r.sourceId}::${r.showId}')) ?_malOf(r.showId),
      ];
    }
    final done = sl.isRegistered<ResumeStore>()
        ? sl<ResumeStore>().finishedShowKeys()
        : <String>{};
    final entries = sl.isRegistered<WatchHistory>()
        ? sl<WatchHistory>().all()
        : <HistoryEntry>[];
    return [
      for (final h in entries)
        if (h.malId != null &&
            done.contains('${h.sourceId}::${h.showId}') &&
            !have.contains('${h.sourceId}::${h.showId}'))
          h.malId!,
    ];
  }

  /// TMDB ids of watched movies / shows (from My List, which carries them).
  static List<int> _tmdbIds() {
    final have = _libraryGenres(false).keys.toSet();
    if (!sl.isRegistered<MyListStore>() || !sl.isRegistered<WatchHistory>()) {
      return [];
    }
    final done = sl.isRegistered<ResumeStore>()
        ? sl<ResumeStore>().finishedShowKeys()
        : <String>{};
    return [
      for (final m in sl<MyListStore>().all())
        if (m.tmdbId != null &&
            m.type == ProviderType.movie &&
            !have.contains('${m.sourceId}::${m.id}') &&
            done.contains('${m.sourceId}::${m.id}'))
          m.tmdbId!,
    ];
  }

  static int? _malOf(String showId) {
    final m = RegExp(r'^mal:(\d+)$').firstMatch(showId);
    return m == null ? null : int.parse(m.group(1)!);
  }

  /// Genre -> how many finished titles carry it, plus how many titles had any.
  static ({Map<String, int> counts, int titles}) _genreTally(
    List<int> malIds,
    MediaKind kind, {
    List<int> tmdb = const [],
    Map<String, List<String>> library = const {},
  }) {
    final counts = <String, int>{};
    var titles = 0;
    for (final g in library.values) {
      titles++;
      for (final name in g) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
    }
    for (final id in malIds.toSet()) {
      final g = StatsGenreCache.cached(kind, id);
      if (g == null || g.isEmpty) continue;
      titles++;
      for (final name in g) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
    }
    for (final id in tmdb.toSet()) {
      final g = StatsTmdbGenres.cachedTmdb(id);
      if (g == null || g.isEmpty) continue;
      titles++;
      for (final name in g) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
    }
    return (counts: counts, titles: titles);
  }

  Future<void> _backfill() async {
    if (!sl.isRegistered<StatsActivityLog>()) return;
    final history = sl.isRegistered<WatchHistory>()
        ? sl<WatchHistory>().all().where((h) => h.finished)
        : <HistoryEntry>[];
    final reads = sl.isRegistered<ReadHistory>()
        ? sl<ReadHistory>().all().where((r) => r.finished)
        : <ReadEntry>[];
    await sl<StatsActivityLog>().backfillOnce(
      episodes: [
        for (final h in history)
          (
            at: DateTime.fromMillisecondsSinceEpoch(h.updatedAt),
            ms: h.duration.inMilliseconds,
          ),
      ],
      chapters: [
        for (final r in reads) DateTime.fromMillisecondsSinceEpoch(r.updatedMs),
      ],
    );
    if (!isClosed) emit(_compute());
  }

  static StatsState _compute() {
    final today = DateTime.now();
    final wTally = _genreTally(
      _malIds(false),
      MediaKind.anime,
      tmdb: _tmdbIds(),
      library: _libraryGenres(false),
    );
    final rTally = _genreTally(
      _malIds(true),
      MediaKind.manga,
      library: _libraryGenres(true),
    );
    final days = sl.isRegistered<StatsActivityLog>()
        ? sl<StatsActivityLog>().all()
        : <DayActivity>[];
    final myList = sl.isRegistered<MyListStore>()
        ? sl<MyListStore>().all()
        : <MediaItem>[];
    final statuses = sl.isRegistered<ListStatusStore>()
        ? sl<ListStatusStore>()
        : null;

    bool done(MediaItem m) => statuses?.statusOf(m) == WatchStatus.completed;
    bool isReading(MediaItem m) =>
        m.type == ProviderType.manga || m.type == ProviderType.novel;

    // ---- watching
    final history = sl.isRegistered<WatchHistory>()
        ? sl<WatchHistory>().all()
        : <HistoryEntry>[];
    final finishedEps = sl.isRegistered<ResumeStore>()
        ? sl<ResumeStore>().finishedShowKeys()
        : <String>{};
    final startedWatching = {
      for (final h in history)
        if (finishedEps.contains('${h.sourceId}::${h.showId}'))
          '${h.sourceId}::${h.showId}',
    };
    final watched = {for (final h in history) '${h.sourceId}::${h.showId}'};
    final watchedItems = [
      for (final m in myList)
        if (!isReading(m) && watched.contains('${m.sourceId}::${m.id}')) m,
    ];
    final resume = sl.isRegistered<ResumeStore>() ? sl<ResumeStore>() : null;
    final watching = computeTrackStats(
      StatsInputs(
        reading: false,
        total: resume?.finishedCount() ?? 0,
        watchedMs: resume?.finishedWatchedMs() ?? 0,
        titlesStarted: startedWatching.length,
        titlesFinished: myList.where((m) => !isReading(m) && done(m)).length,
        days: days,
        today: today,
        genreCounts: wTally.counts,
        genreTitles: wTally.titles,
        balanceA: watchedItems
            .where((m) => m.type == ProviderType.anime)
            .length,
        balanceB: watchedItems
            .where((m) => m.type == ProviderType.movie)
            .length,
      ),
    );

    // ---- reading
    final readEntries = sl.isRegistered<ReadHistory>()
        ? sl<ReadHistory>().all()
        : <ReadEntry>[];
    final finishedChs = sl.isRegistered<ReadStore>()
        ? sl<ReadStore>().finishedShowKeys()
        : <String>{};
    final startedReading = {
      for (final r in readEntries)
        if (finishedChs.contains('${r.sourceId}::${r.showId}'))
          '${r.sourceId}::${r.showId}',
    };
    final readStore = sl.isRegistered<ReadStore>() ? sl<ReadStore>() : null;
    final reading = computeTrackStats(
      StatsInputs(
        reading: true,
        total: readStore?.readCount() ?? 0,
        watchedMs: 0,
        titlesStarted: startedReading.length,
        titlesFinished: myList.where((m) => isReading(m) && done(m)).length,
        days: days,
        today: today,
        genreCounts: rTally.counts,
        genreTitles: rTally.titles,
        balanceA: readEntries.where((r) => r.type == ProviderType.manga).length,
        balanceB: readEntries.where((r) => r.type == ProviderType.novel).length,
      ),
    );
    return StatsState(watching: watching, reading: reading);
  }
}
