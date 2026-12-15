import 'package:flutter_test/flutter_test.dart';

import 'package:watch_app/core/poster_source/custom_poster_prefs.dart';
import 'package:watch_app/core/poster_source/custom_poster_source.dart';
import 'package:watch_app/core/poster_source/custom_poster_url_resolver.dart';
import 'package:watch_app/core/models/media_extras.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/playback/watch_history.dart';

void main() {
  group('CustomPosterUrlResolver', () {
    group('extractIds', () {
      test('parses IMDb id', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        expect(ids.id, 'tt0137523');
        expect(ids.imdbId, 'tt0137523');
        expect(ids.tmdbId, isNull);
      });

      test('parses TMDB id', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        expect(ids.id, 'tmdb:1396');
        expect(ids.tmdbId, '1396');
        expect(ids.imdbId, isNull);
      });

      test('parses Kitsu id', () {
        final ids = CustomPosterUrlResolver.extractIds('kitsu:7442');
        expect(ids.id, 'kitsu:7442');
        expect(ids.kitsuId, '7442');
        expect(ids.imdbId, isNull);
        expect(ids.tmdbId, isNull);
      });

      test('parses AniList id', () {
        final ids = CustomPosterUrlResolver.extractIds('anilist:21');
        expect(ids.anilistId, '21');
      });

      test('parses MAL id', () {
        final ids = CustomPosterUrlResolver.extractIds('mal:1535');
        expect(ids.malId, '1535');
      });

      test('uses explicit imdbId over parsed', () {
        final ids = CustomPosterUrlResolver.extractIds(
          'tmdb:1396',
          explicitImdbId: 'tt0903747',
        );
        expect(ids.id, 'tmdb:1396');
        expect(ids.tmdbId, '1396');
        expect(ids.imdbId, 'tt0903747');
      });

      test('explicit imdbId fills when stremio id is not imdb', () {
        final ids = CustomPosterUrlResolver.extractIds(
          'kitsu:7442',
          explicitImdbId: 'tt0137523',
        );
        expect(ids.kitsuId, '7442');
        expect(ids.imdbId, 'tt0137523');
      });
    });

    group('tracker ids', () {
      test('AniList My List item resolves to anilist id', () {
        final ids = CustomPosterUrlResolver.extractIds(
          'tracker:anilist:16498',
          explicitAnilistId: '16498',
          explicitMalId: '16498',
        );
        expect(ids.id, 'anilist:16498');
        expect(ids.anilistId, '16498');
        expect(ids.malId, '16498');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?tmdb_id={tmdb_id?}&imdb_id={imdb_id?}&stremio_id={id}&type={type}&shape={shape}',
          ids,
          'series',
        );
        expect(
          url,
          'https://example.com/poster?tmdb_id=&imdb_id=&stremio_id=anilist:16498&type=series&shape=poster',
        );
        final typeUrl = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?id={id}&id_type={id_type}',
          ids,
          'series',
        );
        expect(
          typeUrl,
          'https://example.com/poster?id=anilist:16498&id_type=anilist',
        );
      });

      test('AniList tracker id is parsed without explicit ids', () {
        final ids = CustomPosterUrlResolver.extractIds('tracker:anilist:16498');
        expect(ids.id, 'anilist:16498');
        expect(ids.anilistId, '16498');
      });

      test('MAL tracker id is parsed without explicit ids', () {
        final ids = CustomPosterUrlResolver.extractIds('tracker:mal:1535');
        expect(ids.id, 'mal:1535');
        expect(ids.malId, '1535');
      });

      test('Simkl My List anime item resolves via MAL id', () {
        final ids = CustomPosterUrlResolver.extractIds(
          'tracker:simkl:99999',
          explicitMalId: '1535',
        );
        expect(ids.id, 'mal:1535');
        expect(ids.malId, '1535');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?id={id}&id_type={id_type}',
          ids,
          'series',
        );
        expect(url, 'https://example.com/poster?id=mal:1535&id_type=mal');
      });

      test('Simkl My List movie item resolves via TMDB id', () {
        final ids = CustomPosterUrlResolver.extractIds(
          'tracker:simkl:88888',
          explicitTmdbId: '1396',
        );
        expect(ids.id, 'tmdb:1396');
        expect(ids.tmdbId, '1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?tmdb_id={tmdb_id}&id={id}&id_type={id_type}',
          ids,
          'movie',
        );
        expect(
          url,
          'https://example.com/poster?tmdb_id=1396&id=tmdb:1396&id_type=tmdb',
        );
      });

      test('tracker item with no canonical ids has no id', () {
        final ids = CustomPosterUrlResolver.extractIds('tracker:simkl:12345');
        expect(ids.id, '');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?stremio_id={id}&type={type}',
          ids,
          'series',
        );
        expect(url, isNull);
      });

      test('manga tracker ids are not read as anime ids', () {
        for (final raw in [
          'tracker:anilist:manga:123',
          'tracker:mal:manga:456',
        ]) {
          final ids = CustomPosterUrlResolver.extractIds(raw);
          expect(ids.id, '');
          expect(ids.anilistId, isNull);
          expect(ids.malId, isNull);
        }
      });

      test('non-tracker ids remain unchanged', () {
        for (final raw in [
          'tt0137523',
          'tmdb:1396',
          'anilist:16498',
          'mal:1535',
          'movie:tt0137523',
        ]) {
          expect(CustomPosterUrlResolver.extractIds(raw).id, raw);
        }
      });
    });

    group('native placeholders', () {
      test('resolve nuvio native pattern with IMDb id', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?id={id}&id_type={id_type}&type={type}',
          ids,
          'movie',
        );
        expect(
          url,
          'https://example.com/poster?id=tt0137523&id_type=imdb&type=movie',
        );
      });

      test('resolve nuvio native pattern with TMDB id', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?id={id}&id_type={id_type}&type={type}',
          ids,
          'series',
        );
        expect(
          url,
          'https://example.com/poster?id=tmdb:1396&id_type=tmdb&type=series',
        );
      });

      test('resolve nuvio native pattern with Kitsu id', () {
        final ids = CustomPosterUrlResolver.extractIds('kitsu:7442');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?id={id}&id_type={id_type}&type={type}',
          ids,
          'series',
        );
        expect(
          url,
          'https://example.com/poster?id=kitsu:7442&id_type=kitsu&type=series',
        );
      });
    });

    group('RPDB standard pattern', () {
      test('resolve RPDB pattern with IMDb id', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        final url = CustomPosterUrlResolver.resolve(
          'https://api.ratingposterdb.com/t1-key/imdb/poster-default/{imdb_id}.jpg?fallback=true',
          ids,
          'movie',
        );
        expect(
          url,
          'https://api.ratingposterdb.com/t1-key/imdb/poster-default/tt0137523.jpg?fallback=true',
        );
      });

      test('RPDB pattern falls back to TMDB when IMDb id missing', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://api.ratingposterdb.com/t1-key/imdb/poster-default/{imdb_id}.jpg?fallback=true',
          ids,
          'series',
        );
        expect(
          url,
          'https://api.ratingposterdb.com/t1-key/tmdb/poster-default/series-1396.jpg?fallback=true',
        );
      });

      test('RPDB pattern falls back to TVDB when IMDb and TMDB missing', () {
        final ids = CustomPosterIds(id: 'tvdb:81189', tvdbId: '81189');
        final url = CustomPosterUrlResolver.resolve(
          'https://api.ratingposterdb.com/t1-key/imdb/poster-default/{imdb_id}.jpg?fallback=true',
          ids,
          'series',
        );
        expect(
          url,
          'https://api.ratingposterdb.com/t1-key/tvdb/poster-default/series-81189.jpg?fallback=true',
        );
      });

      test('RPDB with both IMDb and TMDB prefers IMDb', () {
        final ids = CustomPosterIds(
          id: 'tt0903747',
          imdbId: 'tt0903747',
          tmdbId: '1396',
        );
        final url = CustomPosterUrlResolver.resolve(
          'https://api.ratingposterdb.com/t1-key/imdb/poster-default/{imdb_id}.jpg?fallback=true',
          ids,
          'series',
        );
        expect(
          url,
          'https://api.ratingposterdb.com/t1-key/imdb/poster-default/tt0903747.jpg?fallback=true',
        );
      });
    });

    group('aioratings', () {
      test('aioratings pattern falls back to TMDB', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:550');
        final url = CustomPosterUrlResolver.resolve(
          'https://api.aioratings.com/mykey/imdb/poster-default/{imdb_id}.jpg?fallback=true',
          ids,
          'movie',
        );
        expect(
          url,
          'https://api.aioratings.com/mykey/tmdb/poster-default/movie-550.jpg?fallback=true',
        );
      });
    });

    group('BetterPosters', () {
      test('BetterPosters pattern with IMDb id', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        final url = CustomPosterUrlResolver.resolve(
          'https://btttr.cc/poster/imdb/poster-default/{imdb_id}.jpg',
          ids,
          'movie',
        );
        expect(
          url,
          'https://btttr.cc/poster/imdb/poster-default/tt0137523.jpg',
        );
      });

      test('BetterPosters falls back to TMDB when IMDb id missing', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://btttr.cc/poster/imdb/poster-default/{imdb_id}.jpg',
          ids,
          'series',
        );
        expect(
          url,
          'https://btttr.cc/poster/tmdb/poster-default/series-1396.jpg',
        );
      });
    });

    group('PostersPlus', () {
      test('PostersPlus pattern with TMDB id', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://postersplus.example.com/poster?tmdb_id={tmdb_id}&type={type}',
          ids,
          'series',
        );
        expect(
          url,
          'https://postersplus.example.com/poster?tmdb_id=1396&type=series',
        );
      });

      test('PostersPlus with optional imdb id', () {
        final ids = CustomPosterUrlResolver.extractIds(
          'tmdb:1396',
          explicitImdbId: 'tt0903747',
        );
        final url = CustomPosterUrlResolver.resolve(
          'https://postersplus.example.com/poster?tmdb_id={tmdb_id}&imdb_id={imdb_id?}&type={type}',
          ids,
          'series',
        );
        expect(
          url,
          'https://postersplus.example.com/poster?tmdb_id=1396&imdb_id=tt0903747&type=series',
        );
      });

      test('PostersPlus optional imdb id resolves to empty when missing', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://postersplus.example.com/poster?tmdb_id={tmdb_id}&imdb_id={imdb_id?}&type={type}',
          ids,
          'series',
        );
        expect(
          url,
          'https://postersplus.example.com/poster?tmdb_id=1396&imdb_id=&type=series',
        );
      });

      test('PostersPlus returns null when tmdb_id missing', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        final url = CustomPosterUrlResolver.resolve(
          'https://postersplus.example.com/poster?tmdb_id={tmdb_id}&type={type}',
          ids,
          'movie',
        );
        expect(url, isNull);
      });

      test('PostersPlus with stremio id for anime', () {
        final ids = CustomPosterUrlResolver.extractIds('kitsu:7442');
        final url = CustomPosterUrlResolver.resolve(
          'https://postersplus.example.com/poster?tmdb_id={tmdb_id?}&stremio_id={id}&type={type}',
          ids,
          'series',
        );
        expect(
          url,
          'https://postersplus.example.com/poster?tmdb_id=&stremio_id=kitsu:7442&type=series',
        );
      });
    });

    group('Pipe syntax', () {
      test('pipe picks first available ID', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?content_id={imdb_id|tmdb_id|kitsu_id}&type={type}',
          ids,
          'movie',
        );
        expect(
          url,
          'https://example.com/poster?content_id=tt0137523&type=movie',
        );
      });

      test('pipe skips unavailable and picks second', () {
        final ids = CustomPosterUrlResolver.extractIds('kitsu:7442');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?content_id={imdb_id|kitsu_id|tvdb_id}&type={type}',
          ids,
          'series',
        );
        expect(url, 'https://example.com/poster?content_id=7442&type=series');
      });

      test('pipe returns null when no declared ID available', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?content_id={imdb_id|kitsu_id}&type={type}',
          ids,
          'series',
        );
        expect(url, isNull);
      });

      test('pipe with shape', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:550');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/art?id={imdb_id|tmdb_id}&type={type}&shape={shape}',
          ids,
          'movie',
          shape: 'landscape',
        );
        expect(
          url,
          'https://example.com/art?id=550&type=movie&shape=landscape',
        );
      });
    });

    group('typed_id', () {
      test('typed_id for IMDb stays as-is', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        final url = CustomPosterUrlResolver.resolve(
          'https://api.aioratings.com/KEY/{id_type}/poster-default/{typed_id}.jpg',
          ids,
          'movie',
        );
        expect(
          url,
          'https://api.aioratings.com/KEY/imdb/poster-default/tt0137523.jpg',
        );
      });

      test('typed_id for TMDB adds movie prefix', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:550');
        final url = CustomPosterUrlResolver.resolve(
          'https://api.aioratings.com/KEY/{id_type}/poster-default/{typed_id}.jpg',
          ids,
          'movie',
        );
        expect(
          url,
          'https://api.aioratings.com/KEY/tmdb/poster-default/movie-550.jpg',
        );
      });

      test('typed_id for TMDB series adds series prefix', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://api.aioratings.com/KEY/{id_type}/poster-default/{typed_id}.jpg',
          ids,
          'series',
        );
        expect(
          url,
          'https://api.aioratings.com/KEY/tmdb/poster-default/series-1396.jpg',
        );
      });
    });

    group('Shape placeholder', () {
      test('resolve with shape placeholder for landscape', () {
        final ids = CustomPosterUrlResolver.extractIds('tmdb:1396');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?id={id}&id_type={id_type}&type={type}&shape={shape}',
          ids,
          'series',
          shape: 'landscape',
        );
        expect(
          url,
          'https://example.com/poster?id=tmdb:1396&id_type=tmdb&type=series&shape=landscape',
        );
      });

      test('shape defaults to poster', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/poster?id={id}&shape={shape}',
          ids,
          'movie',
        );
        expect(url, 'https://example.com/poster?id=tt0137523&shape=poster');
      });
    });

    group('Edge cases', () {
      test('returns null for blank pattern', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        expect(CustomPosterUrlResolver.resolve('', ids, 'movie'), isNull);
        expect(CustomPosterUrlResolver.resolve('   ', ids, 'movie'), isNull);
      });

      test('pattern without placeholders returns as-is', () {
        final ids = CustomPosterUrlResolver.extractIds('tt0137523');
        final url = CustomPosterUrlResolver.resolve(
          'https://example.com/static-poster.jpg',
          ids,
          'movie',
        );
        expect(url, 'https://example.com/static-poster.jpg');
      });

      test('OpenPosterDB backdrop pattern with tmdb type prefix', () {
        final ids = CustomPosterIds(
          id: 'tt0137523',
          imdbId: 'tt0137523',
          tmdbId: '550',
        );
        final url = CustomPosterUrlResolver.resolve(
          'https://opdb.example.com/key123/tmdb/backdrop-default/{type}-{tmdb_id}.jpg',
          ids,
          'movie',
        );
        expect(
          url,
          'https://opdb.example.com/key123/tmdb/backdrop-default/movie-550.jpg',
        );
      });
    });
  });

  group('CustomPosterUrlResolver.validatePattern', () {
    test('empty pattern is valid', () {
      expect(CustomPosterUrlResolver.validatePattern(''), isNull);
      expect(CustomPosterUrlResolver.validatePattern('   '), isNull);
    });

    test('invalid URL scheme rejected', () {
      expect(
        CustomPosterUrlResolver.validatePattern('ftp://example.com'),
        isNotNull,
      );
      expect(CustomPosterUrlResolver.validatePattern('not-a-url'), isNotNull);
    });

    test('spaces in URL rejected', () {
      expect(
        CustomPosterUrlResolver.validatePattern('https://example.com/ a'),
        isNotNull,
      );
    });

    test('unmatched braces rejected', () {
      expect(
        CustomPosterUrlResolver.validatePattern('https://example.com/{imdb_id'),
        isNotNull,
      );
      expect(
        CustomPosterUrlResolver.validatePattern('https://example.com/}'),
        isNotNull,
      );
    });

    test('unknown placeholder rejected', () {
      expect(
        CustomPosterUrlResolver.validatePattern(
          'https://example.com/{unknown}',
        ),
        isNotNull,
      );
    });

    test('valid pattern accepted', () {
      expect(
        CustomPosterUrlResolver.validatePattern(
          'https://example.com/{imdb_id}',
        ),
        isNull,
      );
      expect(
        CustomPosterUrlResolver.validatePattern(
          'https://example.com/{imdb_id?}',
        ),
        isNull,
      );
      expect(
        CustomPosterUrlResolver.validatePattern(
          'https://example.com/{imdb_id|tmdb_id}',
        ),
        isNull,
      );
    });
  });

  group('CustomPosterPrefs', () {
    setUp(() {
      CustomPosterPrefs.resetMemoryForTest();
    });

    test('defaults', () {
      expect(CustomPosterPrefs.pattern, '');
      expect(CustomPosterPrefs.enabled, isTrue);
      expect(
        CustomPosterPrefs.enabledSurfaces,
        CustomPosterSurface.values.toSet(),
      );
    });

    test('patternForSurface returns empty when disabled', () {
      CustomPosterPrefs.setEnabled(false);
      expect(CustomPosterPrefs.patternForSurface(CustomPosterSurface.home), '');
    });

    test('patternForSurface returns empty when surface disabled', () {
      CustomPosterPrefs.setSurfaceEnabled(CustomPosterSurface.home, false);
      expect(CustomPosterPrefs.patternForSurface(CustomPosterSurface.home), '');
    });

    test('patternForSurface returns pattern when enabled', () async {
      await CustomPosterPrefs.setPattern('https://example.com/{imdb_id}');
      expect(
        CustomPosterPrefs.patternForSurface(CustomPosterSurface.home),
        'https://example.com/{imdb_id}',
      );
    });

    test('hideLabelsOnCustomPosters defaults to true', () {
      expect(CustomPosterPrefs.hideLabelsOnCustom, isTrue);
    });

    test('hideLabelsOnCustomPosters round-trips', () async {
      await CustomPosterPrefs.setHideLabelsOnCustom(false);
      expect(CustomPosterPrefs.hideLabelsOnCustom, isFalse);
      await CustomPosterPrefs.setHideLabelsOnCustom(true);
      expect(CustomPosterPrefs.hideLabelsOnCustom, isTrue);
    });

    test('reset restores hideLabelsOnCustomPosters', () async {
      await CustomPosterPrefs.setHideLabelsOnCustom(false);
      await CustomPosterPrefs.reset();
      expect(CustomPosterPrefs.hideLabelsOnCustom, isTrue);
    });
  });

  group('CustomPosterSource', () {
    setUp(() {
      CustomPosterPrefs.resetMemoryForTest();
    });

    test('returns null for manga items', () {
      final item = MediaItem(
        id: 'tmdb:123',
        title: 'Test Manga',
        cover: 'https://example.com/cover.jpg',
        url: 'test',
        type: ProviderType.manga,
        sourceId: 'test',
        genres: [],
      );
      final url = CustomPosterSource.urlForItem(
        item,
        surface: CustomPosterSurface.home,
        shape: 'poster',
      );
      expect(url, isNull);
    });

    test('returns null for novel items', () {
      final item = MediaItem(
        id: 'tmdb:123',
        title: 'Test Novel',
        cover: 'https://example.com/cover.jpg',
        url: 'test',
        type: ProviderType.novel,
        sourceId: 'test',
        genres: [],
      );
      final url = CustomPosterSource.urlForItem(
        item,
        surface: CustomPosterSurface.home,
        shape: 'poster',
      );
      expect(url, isNull);
    });

    test('returns null when pattern is empty', () {
      final item = MediaItem(
        id: 'tmdb:1396',
        title: 'Breaking Bad',
        cover: 'https://example.com/cover.jpg',
        url: 'test',
        type: ProviderType.movie,
        sourceId: 'test',
        genres: [],
        tmdbId: 1396,
      );
      final url = CustomPosterSource.urlForItem(
        item,
        surface: CustomPosterSurface.home,
        shape: 'poster',
      );
      expect(url, isNull);
    });

    test('returns resolved URL for movie with TMDB id', () async {
      await CustomPosterPrefs.setPattern('https://example.com/{tmdb_id}.jpg');
      final item = MediaItem(
        id: 'tmdb:1396',
        title: 'Breaking Bad',
        cover: 'https://example.com/cover.jpg',
        url: 'test',
        type: ProviderType.movie,
        sourceId: 'test',
        genres: [],
        tmdbId: 1396,
      );
      final url = CustomPosterSource.urlForItem(
        item,
        surface: CustomPosterSurface.home,
        shape: 'poster',
      );
      expect(url, 'https://example.com/1396.jpg');
    });

    test(
      'returns null for landscape when pattern does not support shape',
      () async {
        await CustomPosterPrefs.setPattern('https://example.com/{tmdb_id}.jpg');
        final item = MediaItem(
          id: 'tmdb:1396',
          title: 'Breaking Bad',
          cover: 'https://example.com/cover.jpg',
          banner: 'https://example.com/banner.jpg',
          url: 'test',
          type: ProviderType.movie,
          sourceId: 'test',
          genres: [],
          tmdbId: 1396,
        );
        final url = CustomPosterSource.urlForItem(
          item,
          surface: CustomPosterSurface.home,
          shape: 'landscape',
        );
        expect(url, isNull);
      },
    );

    test('urlForHistory resolves correctly', () async {
      await CustomPosterPrefs.setPattern('https://example.com/{imdb_id}.jpg');
      final entry = HistoryEntry(
        sourceId: 'test',
        showId: 'tt0137523',
        showTitle: 'Test Show',
        cover: 'https://example.com/cover.jpg',
        showUrl: 'zm://tv/tt0137523',
        category: 'sub',
        episodeId: 'ep1',
        episodeNumber: 1.0,
        episodeUrl: 'ep1',
        position: Duration.zero,
        duration: Duration.zero,
        updatedAt: 0,
      );
      final url = CustomPosterSource.urlForHistory(
        entry,
        surface: CustomPosterSurface.continueWatching,
        shape: 'landscape',
      );
      expect(url, 'https://example.com/tt0137523.jpg');
    });

    test('urlForRelation resolves correctly for TMDB relation', () async {
      await CustomPosterPrefs.setPattern('https://example.com/{tmdb_id}.jpg');
      final relation = MediaRelation(
        title: 'Related Movie',
        cover: 'https://example.com/cover.jpg',
        tmdbId: 550,
        tmdbIsTv: false,
        isReading: false,
      );
      final url = CustomPosterSource.urlForRelation(
        relation,
        surface: CustomPosterSurface.details,
        shape: 'poster',
      );
      expect(url, 'https://example.com/550.jpg');
    });

    test('urlForRelation returns null for reading relations', () async {
      await CustomPosterPrefs.setPattern('https://example.com/{mal_id}.jpg');
      final relation = MediaRelation(
        title: 'Related Manga',
        cover: 'https://example.com/cover.jpg',
        malId: 123,
        isReading: true,
      );
      final url = CustomPosterSource.urlForRelation(
        relation,
        surface: CustomPosterSurface.details,
        shape: 'poster',
      );
      expect(url, isNull);
    });
  });

  group('CustomPosterIds', () {
    test('ContentIds equality', () {
      final ids1 = CustomPosterIds(
        id: 'tt0137523',
        imdbId: 'tt0137523',
        tmdbId: '1396',
      );
      final ids2 = CustomPosterIds(
        id: 'tt0137523',
        imdbId: 'tt0137523',
        tmdbId: '1396',
      );
      expect(ids1, equals(ids2));
    });
  });

  group('content type for {type}', () {
    MediaItem anime(String id) => MediaItem(
      id: id,
      title: 't',
      url: 'u',
      type: ProviderType.anime,
      sourceId: 's',
      genres: const [],
    );

    test('an anime with a movie id is a movie, a plain anime a series', () {
      expect(
        CustomPosterSource.contentTypeForItem(anime('movie:tt1')),
        'movie',
      );
      expect(
        CustomPosterSource.contentTypeForItem(anime('tmdb:movie:5')),
        'movie',
      );
      expect(CustomPosterSource.contentTypeForItem(anime('mal:20')), 'series');
    });
  });

  group('prefs cache', () {
    test('a change shows up on the next read, without a restart', () async {
      CustomPosterPrefs.resetMemoryForTest();
      expect(CustomPosterPrefs.patternForSurface(CustomPosterSurface.home), '');
      await CustomPosterPrefs.setPattern('https://x.test/{imdb_id}');
      expect(
        CustomPosterPrefs.patternForSurface(CustomPosterSurface.home),
        'https://x.test/{imdb_id}',
      );
      await CustomPosterPrefs.setSurfaceEnabled(
        CustomPosterSurface.home,
        false,
      );
      expect(CustomPosterPrefs.patternForSurface(CustomPosterSurface.home), '');
      expect(
        CustomPosterPrefs.patternForSurface(CustomPosterSurface.search),
        'https://x.test/{imdb_id}',
      );
      await CustomPosterPrefs.reset();
    });
  });
}
