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
import '../../core/stats/stats_model.dart';
import '../../core/tracker/tracker.dart' show MediaKind;

class StatsState {
  const StatsState({required this.watching, required this.reading});
  final TrackStats watching;
  final TrackStats reading;
}

/// Everything the page reads, taken ONCE per refresh. The stores are scanned
/// a single time each, however many numbers are worked out from them.
class _Snap {
  _Snap._(
    this.myList,
    this.history,
    this.reads,
    this.eps,
    this.chs,
    this.days,
    this.statuses,
  );

  factory _Snap.take() => _Snap._(
    sl.isRegistered<MyListStore>() ? sl<MyListStore>().all() : <MediaItem>[],
    sl.isRegistered<WatchHistory>()
        ? sl<WatchHistory>().all()
        : <HistoryEntry>[],
    sl.isRegistered<ReadHistory>() ? sl<ReadHistory>().all() : <ReadEntry>[],
    sl.isRegistered<ResumeStore>()
        ? sl<ResumeStore>().finishedSummary()
        : (count: 0, ms: 0, shows: <String>{}),
    sl.isRegistered<ReadStore>()
        ? sl<ReadStore>().finishedSummary()
        : (count: 0, shows: <String>{}),
    sl.isRegistered<StatsActivityLog>()
        ? sl<StatsActivityLog>().all()
        : <DayActivity>[],
    sl.isRegistered<ListStatusStore>() ? sl<ListStatusStore>() : null,
  );

  final List<MediaItem> myList;
  final List<HistoryEntry> history;
  final List<ReadEntry> reads;
  final ({int count, int ms, Set<String> shows}) eps;
  final ({int count, Set<String> shows}) chs;
  final List<DayActivity> days;
  final ListStatusStore? statuses;

  static bool isReading(MediaItem m) =>
      m.type == ProviderType.manga || m.type == ProviderType.novel;

  static String keyOf(MediaItem m) => '${m.sourceId}::${m.id}';

  /// Genres the library already holds for finished titles: no lookup needed.
  Map<String, List<String>> libraryGenres({required bool reading}) {
    final done = reading ? chs.shows : eps.shows;
    return {
      for (final m in myList)
        if (isReading(m) == reading &&
            m.genres.isNotEmpty &&
            done.contains(keyOf(m)))
          keyOf(m): m.genres,
    };
  }

  /// MAL ids of finished titles that still need a genre lookup.
  List<int> malIds({required bool reading}) {
    final have = libraryGenres(reading: reading).keys.toSet();
    if (reading) {
      return [
        for (final r in reads)
          if (chs.shows.contains('${r.sourceId}::${r.showId}') &&
              !have.contains('${r.sourceId}::${r.showId}'))
            ?_malOf(r.showId),
      ];
    }
    return [
      for (final h in history)
        if (h.malId != null &&
            eps.shows.contains('${h.sourceId}::${h.showId}') &&
            !have.contains('${h.sourceId}::${h.showId}'))
          h.malId!,
    ];
  }

  /// TMDB ids of finished movies / shows (My List carries them).
  List<int> tmdbIds() {
    final have = libraryGenres(reading: false).keys.toSet();
    return [
      for (final m in myList)
        if (m.tmdbId != null &&
            m.type == ProviderType.movie &&
            !have.contains(keyOf(m)) &&
            eps.shows.contains(keyOf(m)))
          m.tmdbId!,
    ];
  }

  static int? _malOf(String showId) {
    final m = RegExp(r'^mal:(\d+)$').firstMatch(showId);
    return m == null ? null : int.parse(m.group(1)!);
  }
}

/// Works out the active profile's stats when the page opens. Everything comes
/// from data already on the phone; only the genre lookups may use the network,
/// once per title, and are cached.
class StatsCubit extends Cubit<StatsState> {
  StatsCubit() : super(_compute(_Snap.take())) {
    _refresh();
  }

  /// Seeds the log once and fills in missing genres, then redraws once if
  /// either changed anything.
  Future<void> _refresh() async {
    final snap = _Snap.take();
    var changed = await _backfill(snap);
    changed |= await _fillGenres(snap);
    if (changed && !isClosed) emit(_compute(_Snap.take()));
  }

  Future<bool> _backfill(_Snap s) async {
    if (!sl.isRegistered<StatsActivityLog>()) return false;
    return sl<StatsActivityLog>().backfillOnce(
      episodes: [
        for (final h in s.history)
          if (h.finished)
            (
              at: DateTime.fromMillisecondsSinceEpoch(h.updatedAt),
              ms: h.duration.inMilliseconds,
            ),
      ],
      chapters: [
        for (final r in s.reads)
          if (r.finished) DateTime.fromMillisecondsSinceEpoch(r.updatedMs),
      ],
    );
  }

  Future<bool> _fillGenres(_Snap s) async {
    if (!sl.isRegistered<StatsGenreCache>()) return false;
    final cache = sl<StatsGenreCache>();
    final a = await cache.fill(MediaKind.anime, s.malIds(reading: false));
    final m = await cache.fill(MediaKind.manga, s.malIds(reading: true));
    final t = await cache.fillTmdb(s.tmdbIds());
    return a || m || t;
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
    void add(List<String>? g) {
      if (g == null || g.isEmpty) return;
      titles++;
      for (final name in g) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
    }

    library.values.forEach(add);
    for (final id in malIds.toSet()) {
      add(StatsGenreCache.cached(kind, id));
    }
    for (final id in tmdb.toSet()) {
      add(StatsTmdbGenres.cachedTmdb(id));
    }
    return (counts: counts, titles: titles);
  }

  static StatsState _compute(_Snap s) {
    final today = DateTime.now();
    final wTally = _genreTally(
      s.malIds(reading: false),
      MediaKind.anime,
      tmdb: s.tmdbIds(),
      library: s.libraryGenres(reading: false),
    );
    final rTally = _genreTally(
      s.malIds(reading: true),
      MediaKind.manga,
      library: s.libraryGenres(reading: true),
    );

    bool done(MediaItem m) => s.statuses?.statusOf(m) == WatchStatus.completed;

    // ---- watching
    final watchedKeys = {
      for (final h in s.history) '${h.sourceId}::${h.showId}',
    };
    final watchedItems = [
      for (final m in s.myList)
        if (!_Snap.isReading(m) && watchedKeys.contains(_Snap.keyOf(m))) m,
    ];
    final startedWatching = {
      for (final h in s.history)
        if (s.eps.shows.contains('${h.sourceId}::${h.showId}'))
          '${h.sourceId}::${h.showId}',
    };
    final watching = computeTrackStats(
      StatsInputs(
        reading: false,
        total: s.eps.count,
        watchedMs: s.eps.ms,
        titlesStarted: startedWatching.length,
        titlesFinished: s.myList
            .where((m) => !_Snap.isReading(m) && done(m))
            .length,
        days: s.days,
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
    final startedReading = {
      for (final r in s.reads)
        if (s.chs.shows.contains('${r.sourceId}::${r.showId}'))
          '${r.sourceId}::${r.showId}',
    };
    final reading = computeTrackStats(
      StatsInputs(
        reading: true,
        total: s.chs.count,
        watchedMs: 0,
        titlesStarted: startedReading.length,
        titlesFinished: s.myList
            .where((m) => _Snap.isReading(m) && done(m))
            .length,
        days: s.days,
        today: today,
        genreCounts: rTally.counts,
        genreTitles: rTally.titles,
        balanceA: s.reads.where((r) => r.type == ProviderType.manga).length,
        balanceB: s.reads.where((r) => r.type == ProviderType.novel).length,
      ),
    );
    return StatsState(watching: watching, reading: reading);
  }
}
