import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_stremio_query.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';

StremioRef ref(String id, {String type = 'movie', String? video}) => StremioRef(
  installationId: 'fixture',
  type: type,
  itemId: id,
  videoId: video,
);

void main() {
  test('uses TMDB IDs for movies and keeps series coordinates', () async {
    expect(
      await resolveNuvioQueryForStremio(ref('tmdb:1')),
      const NuvioQuery(tmdbId: '1', mediaType: 'movie'),
    );
    expect(
      await resolveNuvioQueryForStremio(
        ref('tmdb:1', type: 'series', video: 'tmdb:1:2:3'),
      ),
      const NuvioQuery(tmdbId: '1', mediaType: 'tv', season: 2, episode: 3),
    );
  });

  test('converts IMDb IDs through the supplied lookup', () async {
    Future<int?> lookup(String id) async {
      expect(id, 'tt1234');
      return 42;
    }

    expect(
      await resolveNuvioQueryForStremio(ref('tt1234'), imdbToTmdb: lookup),
      const NuvioQuery(tmdbId: '42', mediaType: 'movie'),
    );
    expect(
      await resolveNuvioQueryForStremio(
        ref('tt1234', type: 'series', video: 'tt1234:2:3'),
        imdbToTmdb: lookup,
      ),
      const NuvioQuery(tmdbId: '42', mediaType: 'tv', season: 2, episode: 3),
    );
    expect(
      await resolveNuvioQueryForStremio(
        ref('tt1234'),
        imdbToTmdb: (_) async => null,
      ),
      isNull,
    );
  });

  test('unsupported IDs and malformed series refs skip lookup', () async {
    for (final input in [
      ref('mal:1'),
      ref('kitsu:1'),
      ref('anilist:1'),
      ref('custom'),
      ref('tmdb:1', type: 'channel'),
      ref('tmdb:1', type: 'tv'),
      ref('tmdb:1', type: 'anime', video: 'tmdb:1:2:3'),
      ref('tt1234', type: 'series'),
      ref('tt1234', type: 'series', video: 'tt1234:2:0'),
      ref('tt1234', type: 'series', video: 'tt1234:-1:3'),
      ref('tt1234', type: 'series', video: 'tt1234:one:3'),
      ref('tt1234', type: 'series', video: 'tt5678:2:3'),
    ]) {
      expect(
        await resolveNuvioQueryForStremio(
          input,
          imdbToTmdb: (_) async {
            fail('Unexpected lookup');
          },
        ),
        isNull,
        reason: input.requestId,
      );
    }
  });
}
