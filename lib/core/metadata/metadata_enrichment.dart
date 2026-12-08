import 'dart:async';
import 'package:dio/dio.dart';

import '../anilist/anilist_api.dart';
import '../environment.dart';
import '../zmode/simkl_catalogue.dart';
import '../models/media_detail.dart';
import '../models/media_extras.dart';
import '../models/person.dart';
import '../models/provider_info.dart';
import '../zmode/metadata_provider_prefs.dart';
import '../di/injector.dart';
import 'episode_metadata_service.dart';
import 'title_badges.dart';
import '../zmode/season_chain.dart';

/// Fetches Cast + Relations for a title from a metadata API — AniList for anime
/// (keyed by MAL id), TMDB for movies/series (keyed by TMDB id, via the same
/// keyless proxy the trailer service uses). Works for ALL sources because it
/// keys off ids the providers already expose. Best-effort: any miss/failure
/// yields empty lists, so the Detail tabs fall back to their empty state.
class MetadataEnrichment {
  /// [anilistToken] supplies the signed-in user's AniList access token. AniList
  /// has disabled UNAUTHENTICATED API access, so anonymous searches (malId
  /// resolution, cast/relations by title) now 403 — pass the token so these
  /// calls authenticate like the tracker's do. Falls back to anonymous.
  /// [providerPrefs] reads the user's metadata choice. Passed in rather than
  /// looked up so this stays a plain object the tests can build; a null reader
  /// (or a null return) simply means "no preference", and the AniList/TMDB
  /// answer stands.
  MetadataEnrichment(
    Dio dio, [
    String? Function()? anilistToken,
    MetadataProviderPrefs? Function()? providerPrefs,
  ]) : _dio = dio,
       _prefs = providerPrefs,
       _anilist = AniListApi(dio, anilistToken ?? () => null);

  final Dio _dio;
  final AniListApi _anilist;
  final MetadataProviderPrefs? Function()? _prefs;

  /// Built lazily and kept: the chain caches per franchise, and throwing that
  /// away between titles would re-walk (and re-request) the same seasons.
  late final SeasonChain _seasons =
      SeasonChain(_anilist, sl<EpisodeMetadataService>());

  /// The franchise's seasons in order, or empty when [d] has no prequel and no
  /// sequel — the ordinary case.
  ///
  /// Anime only: AniList models each season as its own title, which is the
  /// whole reason this exists. A TMDB series already carries real seasons in
  /// one entry and needs nothing here.
  Future<List<SeasonEntry>> seasons(MediaDetail d) async {
    if (d.type != ProviderType.anime) return const [];
    try {
      final malId = d.malId;
      if (malId == null) return const [];
      // MediaDetail carries a MAL id, never an AniList one, and the walk is
      // AniList-native — so resolve once here rather than per hop.
      final media = await _anilist.mediaByMalId(malId);
      if (media == null) return const [];
      return await _seasons.of(
        anilistId: media.id,
        currentTitle: d.title,
        currentMalId: malId,
        currentCover: d.cover,
        currentEpisodes: media.episodes,
      );
    } catch (_) {
      return const [];
    }
  }

  // TMDB v3 — api_key attached by the Dio interceptor (initDependencies).
  static const String _tmdbBase = 'https://api.themoviedb.org/3';
  static const String _img = 'https://image.tmdb.org/t/p';

  /// Resolve a MAL id for an id-less ANIME from its title (AniList search).
  /// Best-effort, null on miss / non-anime.
  Future<int?> resolveMalId(MediaDetail d) async {
    if (d.malId != null) return d.malId;
    if (d.type != ProviderType.anime || d.title.trim().isEmpty) return null;
    try {
      return await _anilist.idMalByTitle(d.title);
    } catch (_) {
      return null;
    }
  }

  /// A movie-typed title from an anime-capable source may actually be anime the
  /// plugin mislabeled. Return its MAL id ONLY on a strict AniList match (exact
  /// normalized title + year within ±1); a known year is required — no year, no
  /// guess. Null otherwise. The caller gates on source anime-capability.
  Future<int?> promoteMovieToAnimeMalId(MediaDetail d) async {
    final year = int.tryParse(d.year ?? '');
    if (year == null || d.title.trim().isEmpty) return null;
    try {
      final candidates = await _anilist.searchMedia(d.title);
      return confidentAnimeMalId(d.title, year, candidates);
    } catch (_) {
      return null;
    }
  }

  /// Pure guard: the MAL id of the first AniList candidate whose normalized
  /// title (romaji OR english) EXACTLY equals [title] and whose seasonYear is
  /// within ±1 of [year]. Null if none. Kept pure + public so the promotion
  /// rule can be unit-tested without the network.
  static int? confidentAnimeMalId(
    String title,
    int year,
    List<Map<String, dynamic>> candidates,
  ) {
    final q = _normTitle(title);
    if (q.isEmpty) return null;
    for (final m in candidates) {
      final sy = (m['seasonYear'] as num?)?.toInt();
      if (sy == null || (sy - year).abs() > 1) continue;
      final t = m['title'];
      final romaji = t is Map ? _normTitle('${t['romaji'] ?? ''}') : '';
      final english = t is Map ? _normTitle('${t['english'] ?? ''}') : '';
      if (_titleMatches(q, romaji) || _titleMatches(q, english)) {
        final idMal = (m['idMal'] as num?)?.toInt();
        if (idMal != null) return idMal;
      }
    }
    return null;
  }

  /// True when the normalized query [q] identifies the AniList title [cand]:
  /// an exact match, OR [q] is the base title of a season/sequel entry (AniList
  /// appends a season marker — "Season 4", "2nd Season", "III", "Part 2", …).
  /// The season-marker requirement is what keeps a real film ("Monster") from
  /// grabbing an unrelated show ("Monster Musume") on a bare prefix.
  static bool _titleMatches(String q, String cand) {
    if (cand.isEmpty) return false;
    if (q == cand) return true;
    if (cand.startsWith(q)) {
      return _seasonSuffix.hasMatch(cand.substring(q.length));
    }
    return false;
  }

  /// A normalized title tail that marks a season/sequel (not a different show).
  static final RegExp _seasonSuffix = RegExp(
    r'^(season\d*|\d+(nd|rd|th|st)?season|\d+|ii|iii|iv|v|vi|part\d*|cour\d*|final(season)?)$',
  );

  /// Lowercase, keep only a–z 0–9 — so "Re:ZERO" and "Re Zero" compare equal.
  static String _normTitle(String s) =>
      s.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

  /// Cast + Relations for [d].
  ///
  /// Cast always comes from AniList or TMDB: MyAnimeList's v2 API serves no
  /// characters at all (the field is accepted and ignored) and Simkl has no
  /// people data, so there is nothing to switch to. Relations DO follow the
  /// user's provider where that provider has them — see [_providerRelations].
  Future<({List<CastMember> cast, List<MediaRelation> relations})> fetch(
    MediaDetail d,
  ) {
    // A title opened again — or opened twice at once — reuses the answer.
    // Only a non-empty answer is kept, so a failed or empty fetch is retried.
    final key =
        '${d.type.name}|${d.malId}|${d.tmdbId}|${d.tmdbIsTv}|${d.title.toLowerCase()}';
    final hit = _extrasCache.remove(key);
    if (hit != null) {
      _extrasCache[key] = hit; // most recently used goes last
      return hit;
    }
    final run = _fetchUncached(d);
    _extrasCache[key] = run;
    if (_extrasCache.length > _extrasCacheMax) {
      _extrasCache.remove(_extrasCache.keys.first);
    }
    unawaited(
      run.then((r) {
        if (r.cast.isEmpty && r.relations.isEmpty) _extrasCache.remove(key);
      }, onError: (_) => _extrasCache.remove(key)),
    );
    return run;
  }

  /// Insertion-ordered, so the first key is the least recently used.
  final Map<String,
          Future<({List<CastMember> cast, List<MediaRelation> relations})>>
      _extrasCache = {};
  static const _extrasCacheMax = 40;

  Future<({List<CastMember> cast, List<MediaRelation> relations})>
      _fetchUncached(MediaDetail d) async {
    // Both in flight at once: the overlay is a second network round trip and
    // there is no reason to pay for it in series.
    final baseCall = _base(d);
    final ownCall = _providerRelations(d);
    final base = await baseCall;
    final own = await ownCall;
    if (own == null || own.isEmpty) return base;
    return (cast: base.cast, relations: own);
  }

  Future<({List<CastMember> cast, List<MediaRelation> relations})> _base(
    MediaDetail d,
  ) async {
    try {
      // Reading kinds are decided FIRST, before any id branch. A manga's MAL
      // id is a MANGA id, and the id branch below reads the ANIME catalogue —
      // the numbers are unrelated, so sending one down there returns someone
      // else's show or nothing at all. Goes to AniList's MANGA side, never the
      // video databases: see readingExtras for why that distinction is the
      // whole point.
      if (d.type == ProviderType.manga || d.type == ProviderType.novel) {
        if (d.malId != null) {
          final byId = await _anilist.readingExtras(d.malId!);
          if (byId.cast.isNotEmpty || byId.relations.isNotEmpty) return byId;
          // An id AniList has never heard of still deserves the title search
          // rather than an empty tab.
        }
        if (d.title.trim().isNotEmpty) {
          return await _anilist.readingExtrasBySearch(d.title);
        }
        return (cast: <CastMember>[], relations: <MediaRelation>[]);
      }
      if (d.malId != null) return await _anilist.mediaExtras(d.malId!);
      if (d.tmdbId != null) return await _tmdb(d.tmdbId!, d.tmdbIsTv);
      // Id-less anime (Aniyomi, most CloudStream): AniList exposes no id, so
      // resolve cast + relations by title search. Best-effort; a wrong title
      // match just yields slightly-off extras (never a crash).
      if (d.type == ProviderType.anime && d.title.trim().isNotEmpty) {
        return await _anilist.mediaExtrasBySearch(d.title);
      }
    } catch (_) {}
    return (cast: <CastMember>[], relations: <MediaRelation>[]);
  }

  /// Relations from the provider the user actually picked, or null to leave
  /// the AniList/TMDB answer alone.
  ///
  /// Verified against the live APIs rather than assumed, because both of these
  /// accept fields they do not serve:
  ///  * MAL has `related_anime` / `related_manga` (with a relation label) and
  ///    `recommendations` — but no characters, so cast never moves.
  ///  * Simkl has real `relations` on ANIME only. Its movie and TV records
  ///    carry `users_recommendations` and nothing else, so that is what a
  ///    Simkl user gets there. Anime never reaches Simkl anyway: it answers
  ///    for movies and TV, and anime follows the AniList/MAL choice.
  Future<List<MediaRelation>?> _providerRelations(MediaDetail d) async {
    final prefs = _prefs?.call();
    if (prefs == null) return null;
    try {
      final reading =
          d.type == ProviderType.manga || d.type == ProviderType.novel;
      if (reading || d.type == ProviderType.anime) {
        if (prefs.anime != AnimeProvider.mal || d.malId == null) return null;
        return await _malRelations(d.malId!, reading: reading);
      }
      if (prefs.video != VideoProvider.simkl || d.tmdbId == null) return null;
      return await _simklRelations(d.tmdbId!, isTv: d.tmdbIsTv);
    } catch (_) {
      // Any miss falls through to what AniList/TMDB already returned, which is
      // strictly better than an empty Relations tab.
      return null;
    }
  }

  /// MAL keys manga relations by MANGA id and anime relations by ANIME id, and
  /// [MediaDetail.malId] already follows the title's own kind — so the kind
  /// picks the endpoint and no id can cross over.
  Future<List<MediaRelation>> _malRelations(
    int id, {
    required bool reading,
  }) async {
    final kind = reading ? 'manga' : 'anime';
    final relKey = reading ? 'related_manga' : 'related_anime';
    final data = await _get(
      'https://api.myanimelist.net/v2/$kind/$id',
      {'fields': '$relKey,recommendations'},
      const {'X-MAL-CLIENT-ID': Environment.malClientId},
    );
    if (data == null) return const [];

    final out = <MediaRelation>[];
    void take(String key, String? fallbackLabel) {
      final list = data[key];
      if (list is! List) return;
      for (final e in list.take(20)) {
        if (e is! Map) continue;
        final node = e['node'];
        if (node is! Map) continue;
        final title = (node['title'] as String?)?.trim();
        if (title == null || title.isEmpty) continue;
        final pic = node['main_picture'];
        out.add(
          MediaRelation(
            title: title,
            cover: pic is Map
                ? (pic['large'] ?? pic['medium']) as String?
                : null,
            relation:
                (e['relation_type_formatted'] as String?) ?? fallbackLabel,
            // Only for anime: a manga id here would be compared against the
            // anime ids sources report and match the wrong show.
            malId: reading ? null : (node['id'] as num?)?.toInt(),
          ),
        );
      }
    }

    take(relKey, null);
    take('recommendations', 'Recommended');
    return out;
  }

  /// Simkl is keyed by its own id, so a TMDB id costs one lookup hop first.
  /// Its entries carry no MAL or TMDB id of their own — only a Simkl id and a
  /// slug — so relations opened from here match on title alone, which is the
  /// same path an id-less source already takes.
  Future<List<MediaRelation>> _simklRelations(
    int tmdbId, {
    required bool isTv,
  }) async {
    const key = {'simkl-api-key': Environment.simklClientId};
    // The detail fetch that opened this screen already resolved this title's
    // Simkl id (trending rows and search results carry it outright), and the
    // resolver caches either way — so this is usually free. It used to be a
    // second /search/id for an answer we were already holding, which made one
    // detail open cost four requests where two would do.
    final simklId = await SimklCatalogue.simklIdFor(_dio, tmdbId, isTv: isTv);
    if (simklId == null) return const [];

    final full = await _get(
      'https://api.simkl.com/${isTv ? 'tv' : 'movies'}/$simklId',
      {'extended': 'full'},
      key,
    );
    if (full == null) return const [];

    final out = <MediaRelation>[];
    // `relations` is the anime-only field; movies and TV only ever have the
    // recommendations. Reading both keeps one parser for either shape.
    for (final key in const ['relations', 'users_recommendations']) {
      final entries = full[key];
      if (entries is! List) continue;
      for (final e in entries.take(20)) {
        if (e is! Map) continue;
        final title = ((e['en_title'] ?? e['title']) as String?)?.trim();
        if (title == null || title.isEmpty) continue;
        final poster = e['poster'] as String?;
        out.add(
          MediaRelation(
            title: title,
            cover: (poster != null && poster.isNotEmpty)
                ? 'https://simkl.in/posters/${poster}_m.jpg'
                : null,
            relation: (e['relation_type'] as String?) ?? 'Recommended',
          ),
        );
      }
    }
    return out;
  }

  Future<({List<CastMember> cast, List<MediaRelation> relations})> _tmdb(
    int id,
    bool isTv,
  ) async {
    final kind = isTv ? 'tv' : 'movie';
    final cast = <CastMember>[];
    final relations = <MediaRelation>[];

    // Both in flight at once. Nothing in the credits answer feeds the
    // recommendations request, so asking for one only after the other landed
    // cost a whole round trip for nothing.
    //
    // Safe as a pair ONLY because _get answers null on any failure instead of
    // throwing: one dead request leaves the other's result untouched. Keep
    // that contract — the day _get throws, a single failure here takes both
    // tabs down instead of one.
    final answers = await Future.wait([
      _get('$_tmdbBase/$kind/$id/credits'),
      _get('$_tmdbBase/$kind/$id/recommendations'),
    ]);
    final credits = answers[0];
    final recs = answers[1];
    final castList = credits?['cast'];
    if (castList is List) {
      for (final c in castList.take(24)) {
        if (c is! Map) continue;
        final name = c['name'] as String?;
        if (name == null || name.isEmpty) continue;
        final pp = c['profile_path'] as String?;
        final personId = (c['id'] as num?)?.toInt();
        final photo = (pp != null && pp.isNotEmpty) ? '$_img/w185$pp' : null;
        cast.add(
          CastMember(
            name: name,
            role: c['character'] as String?,
            photo: photo,
            person: personId == null
                ? null
                : PersonRef(
                    id: personId,
                    source: PersonSource.tmdb,
                    name: name,
                    photo: photo,
                  ),
          ),
        );
      }
    }

    final results = recs?['results'];
    if (results is List) {
      for (final r in results.take(20)) {
        if (r is! Map) continue;
        final title = (r['title'] ?? r['name']) as String?;
        if (title == null || title.isEmpty) continue;
        final poster = r['poster_path'] as String?;
        relations.add(
          MediaRelation(
            title: title,
            cover: (poster != null && poster.isNotEmpty)
                ? '$_img/w342$poster'
                : null,
            relation: 'Recommended',
            tmdbId: (r['id'] as num?)?.toInt(),
            tmdbIsTv: isTv,
          ),
        );
      }
    }
    return (cast: cast, relations: relations);
  }

  /// Resolves a TMDB id for a title that exposes none, by searching TMDB by
  /// [title] (+ [year] when known). Used as a fallback so id-less movie/TV
  /// titles (e.g. some CloudStream sources) can still track on Simkl and pull
  /// rich Cast/Relations. Conservative: prefers a year-constrained, exact-title
  /// match; returns null when nothing reasonable is found. Best-effort.
  Future<int?> resolveTmdbId(String title, String? year, bool isTv) async {
    final q = _norm(title);
    if (q.isEmpty) return null;
    final kind = isTv ? 'tv' : 'movie';
    final yr = int.tryParse((year ?? '').trim());

    // Pass 1 (year-constrained, high confidence) then pass 2 (unconstrained).
    for (final useYear in [if (yr != null) true, false]) {
      final params = <String, dynamic>{'query': title.trim()};
      if (useYear && yr != null) {
        params[isTv ? 'first_air_date_year' : 'year'] = yr;
      }
      final res = await _get('$_tmdbBase/search/$kind', params);
      final results = res?['results'];
      if (results is! List || results.isEmpty) continue;

      // Prefer an exact normalized-title match; else the top (most relevant).
      Map<String, dynamic>? best;
      for (final r in results) {
        if (r is! Map) continue;
        final name = ((r['title'] ?? r['name']) as String?) ?? '';
        if (_norm(name) == q) {
          best = Map<String, dynamic>.from(r);
          break;
        }
      }
      best ??= (results.first is Map)
          ? Map<String, dynamic>.from(results.first as Map)
          : null;
      final id = (best?['id'] as num?)?.toInt();
      if (id != null) return id;
    }
    return null;
  }

  /// Lowercase, strip non-alphanumerics — for tolerant title comparison.
  String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  /// The age tag and the IMDb score for [d], when they can be found.
  ///
  /// The age tag comes from TMDB (needs a TMDB id: movies and series). The IMDb
  /// score comes from the public Cinemeta service, keyed by the title's IMDb id
  /// — taken from [d] when it has one, otherwise from TMDB in the same request
  /// as the age tag. Anime with no such ids simply get neither. Best-effort:
  /// any failure just leaves that part out. Answers are kept for the session.
  Future<TitleBadges> badges(MediaDetail d) {
    final key = '${d.tmdbId}|${d.imdbId}|${d.tmdbIsTv}|${d.malId}|${d.type.name}';
    final hit = _badgesCache.remove(key);
    if (hit != null) {
      _badgesCache[key] = hit;
      return hit;
    }
    final run = _badgesUncached(d);
    _badgesCache[key] = run;
    if (_badgesCache.length > 60) _badgesCache.remove(_badgesCache.keys.first);
    unawaited(
      run.then((b) {
        if (b.isEmpty) _badgesCache.remove(key);
      }, onError: (_) => _badgesCache.remove(key)),
    );
    return run;
  }

  final Map<String, Future<TitleBadges>> _badgesCache = {};

  Future<TitleBadges> _badgesUncached(MediaDetail d) async {
    var isTv = d.tmdbIsTv;
    int? tmdbId = d.tmdbId;
    String? age;
    var directors = <String>[];
    var writers = <String>[];
    var creators = <String>[];
    String? imdbId = (d.imdbId ?? '').startsWith('tt') ? d.imdbId : null;

    // An anime's staff, asked beside everything else — it needs none of it.
    final staffRun = (d.type == ProviderType.anime && d.malId != null)
        ? _anilist.animeStaff(d.malId!).then(anilistStaffCredits)
        : null;

    // Only an IMDb id (what many sources give): TMDB can find the title from it.
    if (tmdbId == null && imdbId != null) {
      final found = tmdbFromFind(
        await _get('$_tmdbBase/find/$imdbId', {'external_source': 'imdb_id'}),
      );
      if (found != null) {
        tmdbId = found.id;
        isTv = found.isTv;
      }
    }
    var tmdbDirectors = <String>[];
    var tmdbWriters = <String>[];
    if (tmdbId != null) {
      final kind = isTv ? 'tv' : 'movie';
      final tmdb = await _get('$_tmdbBase/$kind/$tmdbId', {
        'append_to_response': isTv
            ? 'content_ratings,external_ids'
            : 'release_dates,external_ids,credits',
      });
      if (tmdb != null) {
        age = certificationFrom(tmdb, isTv: isTv);
        imdbId ??= imdbIdFrom(tmdb);
        if (isTv) {
          creators = tmdbCreators(tmdb);
        } else {
          final crew = tmdbCrewCredits(tmdb);
          tmdbDirectors = crew.directors;
          tmdbWriters = crew.writers;
        }
      }
    }
    String? imdb;
    if (imdbId != null) {
      final meta = await _get(
        'https://v3-cinemeta.strem.io/meta/${isTv ? 'series' : 'movie'}/$imdbId.json',
      );
      imdb = imdbRatingFrom(meta);
      final c = cinemetaCredits(meta);
      directors = c.directors;
      writers = c.writers;
    }
    // Cinemeta first, then TMDB's crew, then (anime) AniList's staff.
    if (directors.isEmpty) directors = tmdbDirectors;
    if (writers.isEmpty) writers = tmdbWriters;
    if (staffRun != null && (directors.isEmpty || writers.isEmpty)) {
      try {
        final staff = await staffRun;
        if (directors.isEmpty) directors = staff.directors;
        if (writers.isEmpty) writers = staff.writers;
      } catch (_) {}
    }
    return TitleBadges(
      ageRating: age,
      imdbRating: imdb,
      directors: directors,
      writers: writers,
      creators: creators,
    );
  }

  /// Resolves an IMDb ID (`tt...`) to `(id, isTv)` via TMDB `/find/`.
  /// Positive matches are memoized for the session; misses/failures are not
  /// negatively cached.
  Future<({int id, bool isTv})?> resolveTmdbFromImdb(
    String imdbId, {
    bool? isTvHint,
  }) {
    var clean = imdbId.trim();
    if (clean.startsWith('imdb:')) clean = clean.substring(5).trim();
    if (!RegExp(r'^tt\d+$').hasMatch(clean)) return Future.value(null);
    final key = '$clean|${isTvHint ?? ''}';
    final cached = _imdbTmdbCache[key];
    if (cached != null) return cached;
    final run = () async {
      final res = await _get('$_tmdbBase/find/$clean', {
        'external_source': 'imdb_id',
      });
      if (res == null) return null;
      if (isTvHint != null) {
        int? firstId(Object? list) {
          if (list is! List || list.isEmpty) return null;
          final first = list.first;
          return first is Map ? (first['id'] as num?)?.toInt() : null;
        }
        if (isTvHint) {
          final tv = firstId(res['tv_results']);
          if (tv != null) return (id: tv, isTv: true);
        } else {
          final movie = firstId(res['movie_results']);
          if (movie != null) return (id: movie, isTv: false);
        }
      }
      return tmdbFromFind(res);
    }();
    _imdbTmdbCache[key] = run;
    unawaited(
      run.then(
        (v) {
          if (v == null) _imdbTmdbCache.remove(key);
        },
        onError: (_) => _imdbTmdbCache.remove(key),
      ),
    );
    return run;
  }

  final Map<String, Future<({int id, bool isTv})?>> _imdbTmdbCache = {};

  Future<Map<String, dynamic>?> _get(
    String url, [
    Map<String, dynamic>? query,
    Map<String, String>? headers,
  ]) async {
    try {
      final res = await _dio.get<dynamic>(
        url,
        queryParameters: query,
        options: Options(
          headers: headers,
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      final data = res.data;
      if (data is Map) return Map<String, dynamic>.from(data);
    } catch (_) {}
    return null;
  }
}
