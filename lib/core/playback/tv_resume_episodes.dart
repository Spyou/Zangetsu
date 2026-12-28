import '../di/injector.dart';
import '../metadata/episode_metadata_service.dart';
import '../models/episode.dart';
import '../models/provider_info.dart';
import '../repository/catalogue_repository.dart';
import '../zmode/zmode_ids.dart';
import 'watch_history.dart';

/// TV: the episode list to resume [entry] with, real episode names included.
///
/// The title page looks names up itself and hands them to the player. Resuming
/// skips that page, so without this the player only knows "Episode 5". The
/// lookup is usually cached from that page and runs beside the list fetch; once
/// the list is in, playback waits at most [nameWait] more for it.
Future<List<Episode>> tvResumeEpisodes(
  HistoryEntry entry, {
  String? category,
  Duration nameWait = const Duration(milliseconds: 800),
}) async {
  final show = ZmodeIds.parseShow(entry.showUrl);
  int? idAfter(String prefix) => show != null && show.id.startsWith(prefix)
      ? int.tryParse(show.id.substring(prefix.length))
      : null;
  final malId = entry.malId ?? idAfter('mal:');
  final tmdbId = show?.kind == ZKind.tv ? idAfter('tmdb:') : null;
  final names = sl.isRegistered<EpisodeMetadataService>()
      ? sl<EpisodeMetadataService>()
      : null;
  if (malId != null) names?.animeEpisodeMeta(malId).ignore();

  final episodes = await sl<CatalogueRepository>().episodes(
    entry.showUrl,
    category: category ?? entry.category,
    sourceId: entry.sourceId,
  );
  if (names == null) return episodes;
  try {
    return await names
        .enrich(
          episodes: episodes,
          type: malId != null ? ProviderType.anime : ProviderType.movie,
          malId: malId,
          tmdbId: tmdbId,
          tmdbIsTv: tmdbId != null,
        )
        .timeout(nameWait);
  } catch (_) {
    return episodes;
  }
}
