import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/models/episode.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/title_prefs.dart';
import '../../core/playback/tv_playback_helpers.dart';
import '../../core/playback/tv_resume_episodes.dart';
import '../../core/playback/watch_history.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/repository/source_repository.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../l10n/l10n.dart';
import 'tv_playback_launch.dart';

bool _resuming = false;

/// TV: resume a history entry in the TV player, at the episode and position
/// the viewer stopped at. Continue Watching and History both open through here.
Future<void> resumeOnTv(BuildContext context, HistoryEntry e) async {
  // A second OK while the first is still loading would open two players.
  if (_resuming) return;
  _resuming = true;
  try {
    await _resumeOnce(context, e);
  } finally {
    _resuming = false;
  }
}

Future<void> _resumeOnce(BuildContext context, HistoryEntry e) async {
  debugPrint(
    '[tv-resume] · sourceId=${e.sourceId} '
    'showUrl=${e.showUrl} episodeId=${e.episodeId}',
  );
  // On TV the QuickJS runtime is empty at boot (loadAll is skipped), so use
  // the source-aware loader: it loads JS providers and leaves native sources
  // to their own managers.
  // Metadata pseudo-sources (zm) don't live in the runtime — they resolve
  // through CatalogueRouter → PlaybackResolver, so skip the check for them.
  if (e.sourceId != ZmodeIds.sourceId &&
      !await sl<SourceRepository>().ensureSourceLoaded(e.sourceId)) {
    debugPrint('[tv-resume] · source load FAILED for ${e.sourceId}');
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not load ${e.sourceId} — skipping resume'),
        ),
      );
    }
    return;
  }
  // The sub/dub the viewer picked for this show, else the Default audio
  // setting. The history entry only says which version was watched last, so
  // using it kept a show on sub after Default audio was changed to Dub.
  final picked = sl.isRegistered<TitlePrefsStore>()
      ? sl<TitlePrefsStore>().category(e.sourceId, e.showUrl)
      : null;
  final category =
      picked ??
      (sl.isRegistered<PlaybackPrefs>()
          ? sl<PlaybackPrefs>().defaultCategory
          : e.category);
  List<Episode> episodes;
  try {
    debugPrint('[tv-resume] · fetching episodes ...');
    episodes = await tvResumeEpisodes(e, category: category);
    debugPrint('[tv-resume] · episodes fetched · count=${episodes.length}');
  } catch (err, st) {
    debugPrint('[tv-resume] · episodes FETCH FAILED · $err\n$st');
    episodes = const [];
  }
  if (!context.mounted || episodes.isEmpty) {
    debugPrint(
      '[tv-resume] · aborting · mounted=${context.mounted} '
      'episodesEmpty=${episodes.isEmpty}',
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.noEpisodesAvailableFromThisSource)),
      );
    }
    return;
  }
  var idx = episodes.indexWhere((ep) => ep.id == e.episodeId);
  // Episode ids differ between sub and dub (and between catalogue refreshes
  // on some sources), so an id miss used to drop the viewer on episode 1 at
  // 0:00. Fall back to the episode number before giving up.
  // Only a number that appears once: sources that restart numbering each
  // season would otherwise send the viewer to season 1's episode N.
  if (idx < 0 && e.episodeNumber != null) {
    final hits = [
      for (var j = 0; j < episodes.length; j++)
        if (episodes[j].number == e.episodeNumber) j,
    ];
    if (hits.length == 1) idx = hits.first;
  }
  debugPrint(
    '[tv-resume] · episodeId=${e.episodeId} '
    'matchedIdx=$idx episodeCount=${episodes.length}',
  );
  final matched = idx >= 0;
  if (idx < 0) idx = 0;
  resolveSources(String u) =>
      sl<CatalogueRepository>().sources(u, sourceId: e.sourceId, fast: true);
  debugPrint(
    '[tv-resume] · launching playback · idx=$idx '
    'showTitle=${e.showTitle}',
  );
  await launchTvPlayback(
    context: context,
    sourceId: e.sourceId,
    episodes: episodes,
    startIndex: idx,
    resume: sl<ResumeStore>(),
    resolveSources: resolveSources,
    pollSources: (url) async => (await sl<CatalogueRepository>().polledSources(
      url,
      sourceId: e.sourceId,
    )).sources,
    showUrl: e.showUrl,
    showTitle: e.showTitle,
    cover: e.cover,
    coverHeaders: e.coverHeaders,
    category: category,
    malId: e.malId,
    scrobbleTitle: e.malId != null ? e.showTitle : null,
    skipOverlay: true, // source already worked — skip the "Finding…" cover
    // The history entry is where the viewer actually stopped; the player
    // only finds it on its own when the episode id still matches.
    startPosition: matched && !e.finished ? e.position : null,
    startDuration: e.duration,
    listItem: mediaItemForPlayback(
      sourceId: e.sourceId,
      showUrl: e.showUrl,
      showTitle: e.showTitle,
      cover: e.cover,
      coverHeaders: e.coverHeaders,
      malId: e.malId,
    ),
  );
}
