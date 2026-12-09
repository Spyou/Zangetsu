import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/nuvio/nuvio_anime_mapping.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_stremio_query.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';

void main() {
  const raw = {
    'mappings': {'themoviedb_id': 42},
    'episodes': {
      '1': {'seasonNumber': 0, 'episodeNumber': 1},
      '4': {'seasonNumber': 2, 'episodeNumber': 1},
    },
  };
  const mapped = NuvioQuery(
    tmdbId: '42',
    mediaType: 'tv',
    season: 2,
    episode: 1,
  );
  StremioRef ref(String id, {String? video, String type = 'series'}) =>
      StremioRef(
        installationId: 'fixture',
        type: type,
        itemId: id,
        videoId: video,
      );

  test('anime mappings accept MAL, Kitsu, and both AniList ID forms', () async {
    for (final (id, key) in [
      ('mal:1', 'mal_id'),
      ('kitsu:1', 'kitsu_id'),
      ('anilist:1', 'anilist_id'),
      ('al:1', 'anilist_id'),
    ]) {
      expect(
        await resolveNuvioQueryForStremio(
          ref(id, video: '$id:4'),
          animeLookup: (name, value) async {
            expect(name, key);
            expect(value, 1);
            return raw;
          },
        ),
        mapped,
      );
    }
  });

  test(
    'rejects specials and missing episodes, while movies need no episode',
    () async {
      for (final episode in [1, 3]) {
        expect(
          await resolveAnimeTmdbMapping(
            'mal:1',
            flatEpisode: episode,
            lookup: (_, _) async => raw,
          ),
          isNull,
        );
      }
      expect(
        await resolveAnimeTmdbMapping(
          'mal:1',
          flatEpisode: null,
          lookup: (_, _) async => {
            'mappings': {'themoviedb_id': 9, 'type': 'MOVIE'},
          },
        ),
        const NuvioQuery(tmdbId: '9', mediaType: 'movie'),
      );
    },
  );

  test(
    'trusted coordinates override a local ID without guessing from a title',
    () async {
      final local = ref('local-series', video: 'private-episode');
      expect(await resolveNuvioQueryForStremio(local), isNull);
      expect(
        await resolveNuvioQueryForStremio(
          local,
          hints: const StremioNuvioHints(
            tmdbId: 42,
            isTv: true,
            season: 2,
            episode: 1,
          ),
        ),
        mapped,
      );
      expect(
        await resolveNuvioQueryForStremio(
          local,
          hints: const StremioNuvioHints(
            tmdbId: 42,
            isTv: true,
            season: 0,
            episode: 1,
          ),
        ),
        isNull,
      );
    },
  );
}
