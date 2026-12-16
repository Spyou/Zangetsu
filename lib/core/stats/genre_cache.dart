import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';

import 'package:dio/dio.dart';

import '../anilist/anilist_api.dart';
import '../metadata/tmdb.dart';
import '../tracker/tracker.dart' show MediaKind;

/// Genres per title, looked up once from AniList by MAL id and kept on the
/// phone. Titles with no MAL id are simply left out of the genre chart.
class StatsGenreCache {
  StatsGenreCache(this._api, this._dio);
  final AniListApi _api;
  final Dio _dio;

  static const String boxName = 'stats_genres';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
  }

  static String _key(MediaKind kind, int malId) =>
      '${kind == MediaKind.manga ? 'm' : 'a'}:$malId';

  static const _day = 24 * 60 * 60 * 1000;

  /// What's stored under [key]: genres kept 30 days, "not found" 3 days, then
  /// null so the title is looked up again. Rows from before expiry existed
  /// (a bare list) count as fresh.
  static List<String>? read(String key) {
    if (!Hive.isBoxOpen(boxName)) return null;
    final v = Hive.box(boxName).get(key);
    if (v is List) return [for (final g in v) '$g'];
    if (v is! Map || v['g'] is! List) return null;
    final genres = [for (final g in v['g'] as List) '$g'];
    final age =
        DateTime.now().millisecondsSinceEpoch -
        ((v['at'] as num?)?.toInt() ?? 0);
    return age > (genres.isEmpty ? 3 : 30) * _day ? null : genres;
  }

  static Future<void> write(String key, List<String> genres) => Hive.box(
    boxName,
  ).put(key, {'g': genres, 'at': DateTime.now().millisecondsSinceEpoch});

  /// Cached genres, or null if this title hasn't been looked up yet.
  static List<String>? cached(MediaKind kind, int malId) =>
      read(_key(kind, malId));

  /// Looks up whatever isn't cached yet (at most 50 per call). True if
  /// anything new was stored.
  Future<bool> fill(MediaKind kind, Iterable<int> malIds) async {
    if (!Hive.isBoxOpen(boxName)) return false;
    final todo = [
      for (final id in malIds.toSet())
        if (cached(kind, id) == null) id,
    ].take(50).toList();
    if (todo.isEmpty) return false;
    final found = await _api.genresByMalIds(todo, kind: kind);
    if (found.isEmpty) return false;
    for (final e in found.entries) {
      await write(_key(kind, e.key), e.value);
    }
    // AniList answered but doesn't know these: remember that, so they aren't
    // asked about again on every visit.
    for (final id in todo) {
      if (!found.containsKey(id)) await write(_key(kind, id), <String>[]);
    }
    return true;
  }
}

extension StatsTmdbGenres on StatsGenreCache {
  static String _tkey(int id) => 't:$id';

  /// Cached TMDB genres for a movie/show, or null if not looked up yet.
  static List<String>? cachedTmdb(int tmdbId) =>
      StatsGenreCache.read(_tkey(tmdbId));

  /// Looks up movies/shows not cached yet (at most 25 per call). Tries the
  /// movie endpoint, then TV. True if anything new was stored.
  Future<bool> fillTmdb(Iterable<int> tmdbIds) async {
    if (!Hive.isBoxOpen(StatsGenreCache.boxName)) return false;
    final todo = [
      for (final id in tmdbIds.toSet())
        if (cachedTmdb(id) == null) id,
    ].take(25).toList();
    var any = false;
    for (final id in todo) {
      for (final kind in const ['movie', 'tv']) {
        try {
          final res = await _dio.get<dynamic>(
            '${Tmdb.base}/$kind/$id',
            options: Options(validateStatus: (s) => s != null && s < 500),
          );
          final d = res.data;
          if (res.statusCode == 200 && d is Map && d['genres'] is List) {
            await StatsGenreCache.write(_tkey(id), [
              for (final g in d['genres'] as List)
                if (g is Map && g['name'] != null) '${g['name']}',
            ]);
            any = true;
            break;
          }
        } catch (_) {
          break; // offline: try again next time
        }
      }
    }
    return any;
  }
}
