// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import '../stremio/stremio_ref.dart';
import 'nuvio_models.dart';
import 'nuvio_anime_mapping.dart';

final _tmdbId = RegExp(r'^tmdb:([1-9][0-9]*)$');
final _imdbId = RegExp(r'^tt[0-9]+$');
final _coordinates = RegExp(r'^([0-9]+):([1-9][0-9]*)$');

class StremioNuvioHints {
  const StremioNuvioHints({
    this.tmdbId,
    this.imdbId,
    this.malId,
    this.isTv,
    this.season,
    this.episode,
    this.title,
  });

  final int? tmdbId;
  final String? imdbId;
  final int? malId;
  final bool? isTv;
  final int? season;
  final int? episode;
  final String? title;
}

Future<NuvioQuery?> resolveNuvioQueryForStremio(
  StremioRef ref, {
  Future<int?> Function(String imdbId)? imdbToTmdb,
  NuvioAnimeLookup? animeLookup,
  StremioNuvioHints? hints,
}) async {
  if (isStremioChannelType(ref.type)) return null;
  final movie = hints?.isTv == null
      ? isStremioMovieType(ref.type)
      : !hints!.isTv!;
  final type = ref.type.toLowerCase();
  final video = ref.videoId;
  final prefix = '${ref.itemId}:';
  final tail = video != null && video.startsWith(prefix)
      ? video.substring(prefix.length)
      : '';
  final coordinates = _coordinates.firstMatch(tail);
  final season = hints?.season ?? int.tryParse(coordinates?[1] ?? '');
  final episode = hints?.episode ?? int.tryParse(coordinates?[2] ?? '');
  final hintedTmdb = hints?.tmdbId;
  final hasTmdbHint = hintedTmdb != null && hintedTmdb > 0;
  final animeId = isNuvioAnimeId(ref.itemId)
      ? ref.itemId
      : (hints?.malId ?? 0) > 0
      ? 'mal:${hints!.malId}'
      : null;

  if (!hasTmdbHint && animeId != null && animeLookup != null) {
    return resolveAnimeTmdbMapping(
      animeId,
      flatEpisode: hints?.episode ?? episode ?? int.tryParse(tail),
      lookup: animeLookup,
    );
  }
  if (!movie && type != 'series' && hints?.isTv != true) return null;
  if (!movie &&
      (season == null || season < 0 || episode == null || episode < 1)) {
    return null;
  }
  if (!movie && season == 0 && (hasTmdbHint || animeId != null)) return null;

  var id = hasTmdbHint ? '$hintedTmdb' : _tmdbId.firstMatch(ref.itemId)?[1];
  final imdb = hints?.imdbId ?? ref.itemId;
  if (id == null && _imdbId.hasMatch(imdb)) {
    final found = await imdbToTmdb?.call(imdb);
    if (found != null && found > 0) id = '$found';
  }
  if (id == null) return null;
  return NuvioQuery(
    tmdbId: id,
    mediaType: movie ? 'movie' : 'tv',
    season: movie ? null : season,
    episode: movie ? null : episode,
  );
}
