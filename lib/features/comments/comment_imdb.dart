import '../../core/di/injector.dart';
import '../../core/metadata/title_badges.dart';
import '../../core/zmode/tmdb_catalogue.dart';
import 'package:dio/dio.dart';

final _cache = <String, ({int id, bool isTv})?>{};

/// A Stremio title often carries only an IMDb id. Comments hang on TMDB ids,
/// so look the TMDB one up once (and remember it, hit or miss).
Future<({int id, bool isTv})?> tmdbForImdb(String imdbId) async {
  if (_cache.containsKey(imdbId)) return _cache[imdbId];
  if (!sl.isRegistered<Dio>()) return null;
  try {
    final get = TmdbCatalogue.dioGet(sl<Dio>());
    final found = tmdbFromFind(
      await get('/find/$imdbId', const {'external_source': 'imdb_id'}),
    );
    return _cache[imdbId] = found;
  } catch (_) {
    return null; // not cached: a flaky network shouldn't stick
  }
}
