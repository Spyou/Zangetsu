import 'dart:convert';
import 'package:watch_app/core/hive/safe_box.dart';

import 'package:dio/dio.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/episode.dart';
import '../models/provider_info.dart';

/// One episode's fetched extras. Any field may be null (source lacked it).
typedef EpisodeMeta = ({
  String? title,
  String? overview,
  String? image,
  double? rating,
  int? runtime,
  String? airDate,
});

/// Per-episode title / synopsis / still / rating / runtime for the episode list.
/// Best-effort: every method returns an empty map on any error/timeout and
/// never throws. Anime uses AniZip (by MAL id) for titles/synopses, then
/// backfills missing stills from TMDB via AniZip's `themoviedb_id` mapping —
/// AniZip only ships images for early episodes on long shows, which is why
/// range chips past 1–50 used to show the show poster. Movie-source TV series
/// use one TMDB season call. Results are cached in memory for the session AND
/// on disk (Hive) so a re-opened title fills in instantly instead of popping
/// in again.
class EpisodeMetadataService {
  EpisodeMetadataService(this._dio);

  final Dio _dio;
  static const String _tmdbBase = 'https://api.themoviedb.org/3';
  static const String _tmdbImg = 'https://image.tmdb.org/t/p/w300';
  static const String boxName = 'episode_meta';

  final Map<int, Map<int, EpisodeMeta>> _animeCache = {};
  final Map<String, Map<int, EpisodeMeta>> _tvCache = {};
  // In-flight requests, so a prefetch (fired at tap time) and the later
  // enrichment call share ONE request instead of hitting the network twice.
  final Map<int, Future<Map<int, EpisodeMeta>>> _animeInflight = {};
  final Map<String, Future<Map<int, EpisodeMeta>>> _tvInflight = {};

  /// Fetch (or prefetch) anime episode metadata by MAL id. Cached in memory +
  /// on disk; concurrent callers share the in-flight request. Fire-and-forget
  /// safe — never throws.
  Future<Map<int, EpisodeMeta>> animeEpisodeMeta(int malId) {
    final memo = _animeCache[malId];
    if (memo != null) return Future.value(memo);
    return _animeInflight.putIfAbsent(malId, () {
      final f = _fetchAnime(malId);
      f.whenComplete(() => _animeInflight.remove(malId));
      return f;
    });
  }

  Future<Map<int, EpisodeMeta>> _fetchAnime(int malId) async {
    final disk = await _readDisk('a:$malId');
    if (disk != null) {
      final parsed = parseAniZip(disk);
      final filled = await _backfillStillsFromTmdb(parsed, parseAniZipTmdbId(disk));
      return _animeCache[malId] = filled;
    }
    try {
      final res = await _dio
          .get<dynamic>(
            'https://api.ani.zip/mappings?mal_id=$malId',
            options: Options(validateStatus: (s) => s != null && s < 500),
          )
          .timeout(const Duration(seconds: 6));
      final out = parseAniZip(res.data);
      if (out.isNotEmpty) await _writeDisk('a:$malId', res.data);
      final filled = await _backfillStillsFromTmdb(out, parseAniZipTmdbId(res.data));
      return _animeCache[malId] = filled;
    } catch (_) {
      return const {};
    }
  }

  /// The real season number for [malId], or null when AniZip has no mapping.
  ///
  /// Shares the episode payload's disk cache, so on a title whose episode list
  /// has already been enriched this costs nothing at all.
  Future<int?> animeSeasonNumber(int malId) async {
    final memo = _seasonCache[malId];
    if (memo != null) return memo == 0 ? null : memo;
    final disk = await _readDisk('a:$malId');
    if (disk != null) {
      final n = parseAniZipSeason(disk);
      _seasonCache[malId] = n ?? 0;
      return n;
    }
    try {
      final res = await _dio
          .get<dynamic>(
            'https://api.ani.zip/mappings?mal_id=$malId',
            options: Options(validateStatus: (s) => s != null && s < 500),
          )
          .timeout(const Duration(seconds: 6));
      final n = parseAniZipSeason(res.data);
      if (parseAniZip(res.data).isNotEmpty) {
        await _writeDisk('a:$malId', res.data);
      }
      // 0 stands for "asked, and there is no answer" — without it an unmapped
      // title is re-requested on every open.
      _seasonCache[malId] = n ?? 0;
      return n;
    } catch (_) {
      return null;
    }
  }

  /// malId -> season number, 0 meaning "AniZip has no mapping".
  final Map<int, int> _seasonCache = {};
  final Map<String, Object?> _aniZipRawCache = {};
  final Map<String, Future<Object?>> _aniZipInflight = {};

  /// Resolves AniList / MAL / Kitsu IDs + 1-based [flatEpisode] to TMDB
  /// coordinates via AniZip mappings. Returns null when no valid TMDB mapping
  /// exists (never throws or guesses wrong episodes).
  Future<({int tmdbId, String mediaType, int? season, int? episode})?>
  resolveAnimeTmdbMapping({
    int? malId,
    int? anilistId,
    int? kitsuId,
    required int flatEpisode,
  }) async {
    final queries = <(String cacheKey, String queryParam)>[
      if (malId != null && malId > 0) ('a:$malId', 'mal_id=$malId'),
      if (anilistId != null && anilistId > 0)
        ('al:$anilistId', 'anilist_id=$anilistId'),
      if (kitsuId != null && kitsuId > 0) ('k:$kitsuId', 'kitsu_id=$kitsuId'),
    ];
    for (final (cacheKey, queryParam) in queries) {
      final raw = await _fetchAniZipRaw(cacheKey, queryParam);
      final mapped = parseAniZipTmdbMapping(raw, flatEpisode: flatEpisode);
      if (mapped != null) return mapped;
    }
    return null;
  }

  Future<Object?> _fetchAniZipRaw(String cacheKey, String queryParam) {
    if (_aniZipRawCache.containsKey(cacheKey)) {
      return Future.value(_aniZipRawCache[cacheKey]);
    }
    return _aniZipInflight.putIfAbsent(cacheKey, () {
      final f = () async {
        final disk = await _readDisk(cacheKey);
        if (disk != null) {
          _aniZipRawCache[cacheKey] = disk;
          return disk;
        }
        try {
          final res = await _dio
              .get<dynamic>(
                'https://api.ani.zip/mappings?$queryParam',
                options: Options(validateStatus: (s) => s != null && s < 500),
              )
              .timeout(const Duration(seconds: 6));
          final data = res.data;
          if (data is Map) {
            if (parseAniZip(data).isNotEmpty || parseAniZipTmdbId(data) != null) {
              await _writeDisk(cacheKey, data);
            }
            _aniZipRawCache[cacheKey] = data;
            return data;
          }
        } catch (_) {}
        return null;
      }();
      f.whenComplete(() => _aniZipInflight.remove(cacheKey));
      return f;
    });
  }

  /// AniZip only attaches stills to early episodes on long shows (Shippuden:
  /// 1–32). Later range chips then fall back to the show poster. AniZip's
  /// `mappings.themoviedb_id` points at the same title on TMDB, which has
  /// per-episode stills across every season — fill the gaps from there.
  Future<Map<int, EpisodeMeta>> _backfillStillsFromTmdb(
    Map<int, EpisodeMeta> base,
    int? tmdbId,
  ) async {
    if (tmdbId == null || base.isEmpty) return base;
    if (base.values.every((m) => m.image != null && m.image!.isNotEmpty)) {
      return base;
    }
    try {
      final res = await _dio
          .get<dynamic>(
            '$_tmdbBase/tv/$tmdbId',
            options: Options(validateStatus: (s) => s != null && s < 500),
          )
          .timeout(const Duration(seconds: 6));
      final seasons = (res.data is Map) ? res.data['seasons'] : null;
      if (seasons is! List || seasons.isEmpty) return base;

      final seasonInfos = <({int number, int count})>[
        for (final s in seasons)
          if (s is Map)
            (
              number: (s['season_number'] as num?)?.toInt() ?? 0,
              count: (s['episode_count'] as num?)?.toInt() ?? 0,
            ),
      ].where((s) => s.number >= 1 && s.count > 0).toList();
      if (seasonInfos.isEmpty) return base;

      // Parallel season fetches — each is disk/memory cached by [tvEpisodeMeta].
      final seasonMaps = await Future.wait([
        for (final s in seasonInfos) tvEpisodeMeta(tmdbId, s.number),
      ]);

      final out = Map<int, EpisodeMeta>.from(base);
      var absoluteBase = 0;
      for (var i = 0; i < seasonInfos.length; i++) {
        final info = seasonInfos[i];
        final seasonMeta = seasonMaps[i];
        if (seasonMeta.isNotEmpty) {
          final nums = seasonMeta.keys.toList()..sort();
          for (final entry in seasonMeta.entries) {
            final abs = absoluteEpisodeNumber(
              seasonEpisodeNumber: entry.key,
              seasonEpisodeCount: info.count,
              absoluteBase: absoluteBase,
              minNumInSeason: nums.first,
              maxNumInSeason: nums.last,
            );
            final still = entry.value.image;
            if (still == null || still.isEmpty) continue;
            final existing = out[abs];
            if (existing == null) {
              out[abs] = (
                title: entry.value.title,
                overview: entry.value.overview,
                image: still,
                rating: entry.value.rating,
                runtime: entry.value.runtime,
                airDate: entry.value.airDate,
              );
            } else if (existing.image == null || existing.image!.isEmpty) {
              out[abs] = (
                title: existing.title,
                overview: existing.overview,
                image: still,
                rating: existing.rating,
                runtime: existing.runtime,
                airDate: existing.airDate,
              );
            }
          }
        }
        absoluteBase += info.count;
      }
      return out;
    } catch (_) {
      return base;
    }
  }

  Future<Map<int, EpisodeMeta>> tvEpisodeMeta(int tmdbId, int season) {
    final key = '$tmdbId:$season';
    final memo = _tvCache[key];
    if (memo != null) return Future.value(memo);
    return _tvInflight.putIfAbsent(key, () {
      final f = _fetchTv(tmdbId, season, key);
      f.whenComplete(() => _tvInflight.remove(key));
      return f;
    });
  }

  Future<Map<int, EpisodeMeta>> _fetchTv(
    int tmdbId,
    int season,
    String key,
  ) async {
    final disk = await _readDisk('t:$key');
    if (disk != null) return _tvCache[key] = parseTmdbSeason(disk);
    try {
      final res = await _dio
          .get<dynamic>(
            '$_tmdbBase/tv/$tmdbId/season/$season',
            options: Options(validateStatus: (s) => s != null && s < 500),
          )
          .timeout(const Duration(seconds: 6));
      final out = parseTmdbSeason(res.data);
      if (out.isNotEmpty) await _writeDisk('t:$key', res.data);
      return _tvCache[key] = out;
    } catch (_) {
      return const {};
    }
  }

  /// Return [episodes] with title / synopsis / still / rating / runtime filled
  /// in, best-effort. Anime (mal id) matches by absolute episode number in one
  /// AniZip call; a movie-source TV series (tmdb id + isTv) fetches each season
  /// and matches by number within it. Any miss returns the episodes unchanged.
  Future<List<Episode>> enrich({
    required List<Episode> episodes,
    required ProviderType type,
    int? malId,
    int? tmdbId,
    bool tmdbIsTv = false,
  }) async {
    if (episodes.isEmpty) return episodes;
    if (type == ProviderType.anime && malId != null) {
      final meta = await animeEpisodeMeta(malId);
      return mergeMeta(episodes, (e) => meta[_intNumber(e)]);
    }
    if (tmdbId != null && tmdbIsTv) {
      final seasons = <int>{for (final e in episodes) e.season ?? 1};
      final bySeason = <int, Map<int, EpisodeMeta>>{};
      for (final s in seasons) {
        bySeason[s] = await tvEpisodeMeta(tmdbId, s);
      }
      if (bySeason.values.every((m) => m.isEmpty)) return episodes;
      return mergeMeta(
        episodes,
        (e) => bySeason[e.season ?? 1]?[_intNumber(e)],
      );
    }
    return episodes;
  }

  // ── Disk cache (best-effort; a Hive miss/failure just falls through) ──────
  // Stores the raw API response JSON and re-parses it on read, so there's no
  // separate serialization to keep in sync with EpisodeMeta.

  Future<Box?> _box() async {
    try {
      return Hive.isBoxOpen(boxName)
          ? Hive.box(boxName)
          : await openBoxSafely(boxName);
    } catch (_) {
      return null;
    }
  }

  Future<Object?> _readDisk(String key) async {
    try {
      final s = (await _box())?.get(key) as String?;
      return s == null ? null : jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeDisk(String key, Object? data) async {
    try {
      await (await _box())?.put(key, jsonEncode(data));
    } catch (_) {/* cache is optional */}
  }

  /// AniZip: `{ episodes: { "1": { title{en}, overview|summary, image, rating,
  /// runtime|length, airDate }, ... } }`. Long shows often omit `overview`
  /// after the early episodes and only ship `summary` (Shippuden: 1–32 have
  /// overview; 33–500 are summary-only) — read both so later range chips
  /// still get descriptions. Stills are similarly sparse; [parseAniZipTmdbId]
  /// + TMDB season fetches fill those in [_backfillStillsFromTmdb].
  static Map<int, EpisodeMeta> parseAniZip(Object? data) {
    final out = <int, EpisodeMeta>{};
    if (data is Map && data['episodes'] is Map) {
      (data['episodes'] as Map).forEach((k, v) {
        final n = int.tryParse('$k');
        if (n == null || v is! Map) return;
        final meta = _meta(
          title: _aniZipTitle(v['title']),
          overview: v['overview'] ?? v['summary'],
          image: v['image'],
          rating: v['rating'],
          runtime: v['runtime'] ?? v['length'],
          airDate: v['airDate'] ?? v['airdate'],
        );
        if (meta != null) out[n] = meta;
      });
    }
    return out;
  }

  /// `mappings.themoviedb_id` from an AniZip mappings payload, or null.
  static int? parseAniZipTmdbId(Object? data) {
    if (data is! Map) return null;
    final mappings = data['mappings'];
    if (mappings is! Map) return null;
    final id = mappings['themoviedb_id'];
    if (id is num) return id.toInt();
    return int.tryParse('$id');
  }

  /// Extracts `(tmdbId, mediaType, season, episode)` from an AniZip mappings
  /// payload for 1-based [flatEpisode]. Returns null if no valid TMDB mapping
  /// is present.
  static ({int tmdbId, String mediaType, int? season, int? episode})?
  parseAniZipTmdbMapping(Object? data, {required int flatEpisode}) {
    final tmdbId = parseAniZipTmdbId(data);
    if (tmdbId == null || tmdbId <= 0 || data is! Map) return null;
    final mappings = data['mappings'];
    final rawType = mappings is Map
        ? mappings['type']?.toString().trim().toUpperCase()
        : null;
    if (rawType == 'MOVIE') {
      return (
        tmdbId: tmdbId,
        mediaType: 'movie',
        season: null,
        episode: null,
      );
    }

    final epNumFallback = flatEpisode > 0 ? flatEpisode : 1;
    final episodes = data['episodes'];
    if (episodes is Map) {
      final rawEp = episodes['$epNumFallback'] ?? episodes[epNumFallback];
      if (rawEp is Map) {
        final s = (rawEp['seasonNumber'] as num?)?.toInt();
        final e = (rawEp['episodeNumber'] as num?)?.toInt();
        // Never map regular anime episodes to TMDB Season 0 (Specials).
        final fallbackSeason = parseAniZipSeason(data);
        final resolvedSeason = (s != null && s > 0)
            ? s
            : ((fallbackSeason != null && fallbackSeason > 0)
                  ? fallbackSeason
                  : 1);
        final resolvedEpisode = (s != null && s > 0 && e != null && e > 0)
            ? e
            : epNumFallback;
        return (
          tmdbId: tmdbId,
          mediaType: 'tv',
          season: resolvedSeason,
          episode: resolvedEpisode,
        );
      }
    }

    final season = parseAniZipSeason(data);
    return (
      tmdbId: tmdbId,
      mediaType: 'tv',
      season: (season != null && season > 0) ? season : 1,
      episode: epNumFallback,
    );
  }

  /// Counts regular (non-special) episodes reported by AniZip (`episodes` map
  /// with positive numeric keys whose `seasonNumber` is not `0`). Returns
  /// `null` when AniZip has no regular episode entries.
  static int? parseAniZipRegularEpisodeCount(Object? data) {
    if (data is! Map) return null;
    final episodes = data['episodes'];
    if (episodes is! Map || episodes.isEmpty) return null;
    var maxEp = 0;
    for (final entry in episodes.entries) {
      final numKey = int.tryParse(entry.key.toString().trim());
      if (numKey == null || numKey <= 0) continue;
      final val = entry.value;
      if (val is Map) {
        final s = (val['seasonNumber'] as num?)?.toInt();
        if (s != null && s <= 0) continue;
      }
      if (numKey > maxEp) maxEp = numKey;
    }
    return maxEp > 0 ? maxEp : null;
  }

  /// Resolves regular anime episode count for metadata catalogues without an
  /// episode list (e.g. Nuvio in Anime Mode, where there is no source episode
  /// API and MAL/AniList may return `0` episodes for ongoing shows).
  Future<int?> resolveAnimeRegularEpisodeCount({
    int? malId,
    int? anilistId,
    int? tmdbId,
    bool? tmdbIsTv,
  }) async {
    final queries = <(String, String)>[
      if (malId != null && malId > 0) ('mal:$malId', 'mal_id=$malId'),
      if (anilistId != null && anilistId > 0)
        ('al:$anilistId', 'anilist_id=$anilistId'),
    ];
    Object? data;
    for (final (cacheKey, queryParam) in queries) {
      final raw = await _fetchAniZipRaw(cacheKey, queryParam);
      final aniCount = parseAniZipRegularEpisodeCount(raw);
      if (aniCount != null && aniCount > 0) return aniCount;
      data ??= raw;
    }

    final resolvedTmdbId = tmdbId ?? parseAniZipTmdbId(data);
    final mappings = data is Map ? data['mappings'] : null;
    final rawType = mappings is Map
        ? mappings['type']?.toString().trim().toUpperCase()
        : null;
    if (rawType == 'MOVIE' || tmdbIsTv == false) {
      return 1;
    }
    if (resolvedTmdbId != null && resolvedTmdbId > 0) {
      try {
        final res = await _dio
            .get<dynamic>(
              '$_tmdbBase/tv/$resolvedTmdbId',
              options: Options(validateStatus: (s) => s != null && s < 500),
            )
            .timeout(const Duration(seconds: 6));
        final seasons = (res.data is Map) ? res.data['seasons'] : null;
        if (seasons is List) {
          var total = 0;
          for (final s in seasons) {
            if (s is! Map) continue;
            final number = (s['season_number'] as num?)?.toInt() ?? 0;
            final count = (s['episode_count'] as num?)?.toInt() ?? 0;
            if (number > 0 && count > 0) {
              total += count;
            }
          }
          if (total > 0) return total;
        }
      } catch (_) {}
    }
    return null;
  }

  /// Extracts an explicit season number from an anime title (e.g.,
  /// `Season 3`, `3rd Season`, `2nd Season`, `S3`), returning `null` if none.
  static int? parseTitleSeasonNumber(String? title) {
    if (title == null || title.trim().isEmpty) return null;
    final m1 = RegExp(
      r'\bSeason\s+(\d+)\b',
      caseSensitive: false,
    ).firstMatch(title);
    if (m1 != null) {
      final n = int.tryParse(m1.group(1)!);
      if (n != null && n > 0) return n;
    }
    final m2 = RegExp(
      r'\b(\d+)(?:st|nd|rd|th)\s+Season\b',
      caseSensitive: false,
    ).firstMatch(title);
    if (m2 != null) {
      final n = int.tryParse(m2.group(1)!);
      if (n != null && n > 0) return n;
    }
    return null;
  }

  /// Resolves `(season, episodeOffset)` for an anime on a multi-season TMDB TV
  /// show using explicit title season cues and TMDB season/episode air dates
  /// (including Part 2 / Cour 2 episode offsets within a single TMDB season).
  Future<({int season, int episodeOffset})> resolveSeasonAndOffsetForAnime({
    required int tmdbId,
    String? title,
    String? altTitle,
    DateTime? startDate,
  }) async {
    final titleSeason =
        parseTitleSeasonNumber(title) ?? parseTitleSeasonNumber(altTitle);
    try {
      final res = await _dio
          .get<dynamic>(
            '$_tmdbBase/tv/$tmdbId',
            options: Options(validateStatus: (s) => s != null && s < 500),
          )
          .timeout(const Duration(seconds: 6));
      final rawSeasons = (res.data is Map) ? res.data['seasons'] : null;
      if (rawSeasons is List) {
        final seasons = <({int number, DateTime? airDate, int count})>[
          for (final s in rawSeasons)
            if (s is Map && ((s['season_number'] as num?)?.toInt() ?? 0) > 0)
              (
                number: (s['season_number'] as num).toInt(),
                airDate: DateTime.tryParse(
                  s['air_date']?.toString() ?? '',
                ),
                count: (s['episode_count'] as num?)?.toInt() ?? 0,
              ),
        ]..sort((a, b) => a.number.compareTo(b.number));

        if (seasons.isNotEmpty) {
          final titled = seasons.where((s) => s.number == titleSeason)
              .firstOrNull;
          if (startDate == null && titled != null) {
            return (season: titled.number, episodeOffset: 0);
          }
          if (startDate != null) {
            final cutoff = startDate.add(const Duration(days: 7));
            var best = titled;
            if (best == null) {
              for (final season in seasons) {
                final airDate = season.airDate;
                if (airDate != null &&
                    !airDate.isAfter(cutoff) &&
                    (best?.airDate == null || airDate.isAfter(best!.airDate!))) {
                  best = season;
                }
              }
            }
            if (best != null) {
              var offset = 0;
              if (best.airDate != null &&
                  startDate.difference(best.airDate!).inDays > 30) {
                // Likely Part 2 / Cour 2 within the same TMDB season.
                try {
                  final sRes = await _dio
                      .get<dynamic>(
                        '$_tmdbBase/tv/$tmdbId/season/${best.number}',
                        options: Options(
                          validateStatus: (s) => s != null && s < 500,
                        ),
                      )
                      .timeout(const Duration(seconds: 6));
                  final eps = (sRes.data is Map) ? sRes.data['episodes'] : null;
                  if (eps is List) {
                    final cutoff = startDate.subtract(const Duration(days: 7));
                    for (final ep in eps) {
                      if (ep is! Map) continue;
                      final epAir = DateTime.tryParse(
                        ep['air_date']?.toString() ?? '',
                      );
                      final number = (ep['episode_number'] as num?)?.toInt();
                      if (epAir != null &&
                          epAir.isBefore(cutoff) &&
                          number != null &&
                          number > offset) {
                        offset = number;
                      }
                    }
                  }
                } catch (_) {
                  // Keep the season selected from the show-level dates.
                }
              }
              return (season: best.number, episodeOffset: offset);
            }
          }
        }
      }
    } catch (_) {}

    return (season: titleSeason ?? 1, episodeOffset: 0);
  }

  /// The TVDB/TMDB season this title belongs to, from an AniZip payload.
  ///
  /// AniList has no season number — it files every cour as its own title, so
  /// chain position says "5 seasons" for a show that has three. AniZip stamps
  /// each episode with the season it really belongs to, and both halves of a
  /// split cour carry the SAME number, which is what collapses them.
  ///
  /// Season 0 is specials; it is never the answer. Returns the lowest real
  /// season present, since an entry whose episodes span 0 and 2 is season 2.
  static int? parseAniZipSeason(Object? data) {
    if (data is! Map || data['episodes'] is! Map) return null;
    int? lowest;
    (data['episodes'] as Map).forEach((_, v) {
      if (v is! Map) return;
      final n = (v['seasonNumber'] as num?)?.toInt();
      if (n == null || n <= 0) return;
      if (lowest == null || n < lowest!) lowest = n;
    });
    return lowest;
  }

  /// Map a TMDB season's episode_number onto the absolute episode index AniZip
  /// / our list use.
  ///
  /// Some titles (Shippuden) number continuously across seasons (S2 starts at
  /// 33); others (Attack on Titan) restart at 1 each season. Detect continuous
  /// numbering when the season's min is > 1 or its max exceeds that season's
  /// episode count; otherwise offset by [absoluteBase].
  static int absoluteEpisodeNumber({
    required int seasonEpisodeNumber,
    required int seasonEpisodeCount,
    required int absoluteBase,
    required int minNumInSeason,
    required int maxNumInSeason,
  }) {
    final usesAbsolute =
        minNumInSeason > 1 || maxNumInSeason > seasonEpisodeCount;
    return usesAbsolute
        ? seasonEpisodeNumber
        : absoluteBase + seasonEpisodeNumber;
  }

  /// TMDB season: `{ episodes: [ { episode_number, name, overview, still_path,
  /// vote_average, runtime, air_date } ] }`.
  static Map<int, EpisodeMeta> parseTmdbSeason(Object? data) {
    final out = <int, EpisodeMeta>{};
    if (data is Map && data['episodes'] is List) {
      for (final e in data['episodes'] as List) {
        if (e is! Map) continue;
        final n = (e['episode_number'] as num?)?.toInt();
        if (n == null) continue;
        final still = e['still_path'] as String?;
        final meta = _meta(
          title: e['name'],
          overview: e['overview'],
          image: (still != null && still.isNotEmpty) ? '$_tmdbImg$still' : null,
          rating: e['vote_average'],
          runtime: e['runtime'],
          airDate: e['air_date'],
        );
        if (meta != null) out[n] = meta;
      }
    }
    return out;
  }

  /// AniZip stores title as a language map (`{en, x-jat, ...}`) or plain string.
  static String? _aniZipTitle(Object? title) {
    if (title is Map) {
      return (title['en'] ?? title['x-jat'] ?? title['ja']) as String?;
    }
    return title as String?;
  }

  static String? _str(Object? v) =>
      (v is String && v.trim().isNotEmpty) ? v.trim() : null;

  /// Build a record; return null when every field is empty (nothing to merge).
  static EpisodeMeta? _meta({
    Object? title,
    Object? overview,
    Object? image,
    Object? rating,
    Object? runtime,
    Object? airDate,
  }) {
    final t = _str(title);
    final o = _str(overview);
    final img = _str(image);
    // AniZip rating is a string ("8.02"); TMDB vote_average is a num.
    final r = rating is num
        ? rating.toDouble()
        : double.tryParse('${rating ?? ''}');
    final rt = runtime is num
        ? runtime.toInt()
        : int.tryParse('${runtime ?? ''}');
    final d = _str(airDate);
    final rating0 = (r != null && r > 0) ? r : null;
    final runtime0 = (rt != null && rt > 0) ? rt : null;
    if (t == null &&
        o == null &&
        img == null &&
        rating0 == null &&
        runtime0 == null &&
        d == null) {
      return null;
    }
    return (
      title: t,
      overview: o,
      image: img,
      rating: rating0,
      runtime: runtime0,
      airDate: d,
    );
  }

  /// The episode's integer number when it has one (skips half-episode 12.5s).
  static int? _intNumber(Episode e) =>
      (e.number != null && e.number! == e.number!.roundToDouble())
      ? e.number!.toInt()
      : null;
}

/// Return a copy of [eps] where each episode carries the extras from [lookup]
/// (null → unchanged). The still and air date are filled ONLY when the source
/// left them empty, so a source's own per-episode data always wins. Titles land
/// in [Episode.metaTitle]; the UI decides whether to prefer it.
List<Episode> mergeMeta(
  List<Episode> eps,
  EpisodeMeta? Function(Episode) lookup,
) {
  var changed = false;
  final out = [
    for (final e in eps)
      () {
        final m = lookup(e);
        if (m == null) return e;
        changed = true;
        final noThumb = e.thumbnail == null || e.thumbnail!.isEmpty;
        final noDate = e.date == null || e.date!.isEmpty;
        return e.copyWith(
          description: m.overview,
          metaTitle: m.title,
          thumbnail: noThumb ? m.image : null,
          date: noDate ? m.airDate : null,
          rating: m.rating,
          runtimeMinutes: m.runtime,
        );
      }(),
  ];
  return changed ? out : eps;
}
