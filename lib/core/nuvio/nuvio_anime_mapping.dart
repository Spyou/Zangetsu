// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import 'package:dio/dio.dart';

import '../metadata/episode_metadata_service.dart';
import 'nuvio_models.dart';

typedef NuvioAnimeLookup = Future<Object?> Function(String parameter, int id);

final _animeId = RegExp(r'^(mal|kitsu|anilist|al):([1-9][0-9]*)$');

bool isNuvioAnimeId(String id) => _animeId.hasMatch(id);

Future<Object?> loadNuvioAnimeMapping(
  String id,
  NuvioAnimeLookup lookup,
) async {
  final match = _animeId.firstMatch(id);
  if (match == null) return null;
  final number = int.tryParse(match[2]!);
  if (number == null) return null;
  final parameter = switch (match[1]) {
    'mal' => 'mal_id',
    'kitsu' => 'kitsu_id',
    _ => 'anilist_id',
  };
  try {
    return await lookup(parameter, number);
  } catch (_) {
    return null;
  }
}

NuvioAnimeLookup nuvioAnimeLookup(Dio dio) =>
    (parameter, id) async =>
        (await dio
                .get<dynamic>(
                  'https://api.ani.zip/mappings',
                  queryParameters: {parameter: id},
                )
                .timeout(const Duration(seconds: 6)))
            .data;

Future<NuvioQuery?> resolveAnimeTmdbMapping(
  String id, {
  required int? flatEpisode,
  required NuvioAnimeLookup lookup,
}) async => parseNuvioAnimeMapping(
  await loadNuvioAnimeMapping(id, lookup),
  flatEpisode: flatEpisode,
);

NuvioQuery? parseNuvioAnimeMapping(Object? data, {required int? flatEpisode}) {
  if (data is! Map) return null;
  final id = EpisodeMetadataService.parseAniZipTmdbId(data);
  if (id == null || id <= 0) return null;
  final mappings = data['mappings'] as Map;
  final type = mappings['type'] ?? data['type'];
  if (type is String && type.toUpperCase() == 'MOVIE') {
    return NuvioQuery(tmdbId: '$id', mediaType: 'movie');
  }
  if (flatEpisode == null || flatEpisode < 1) return null;
  final episodes = data['episodes'];
  if (episodes is! Map) return null;
  final row = episodes['$flatEpisode'] ?? episodes[flatEpisode];
  if (row is! Map) return null;
  final season = int.tryParse('${row['seasonNumber']}');
  final episode = int.tryParse('${row['episodeNumber']}');
  if (season == null || season < 1 || episode == null || episode < 1) {
    return null;
  }
  return NuvioQuery(
    tmdbId: '$id',
    mediaType: 'tv',
    season: season,
    episode: episode,
  );
}
