// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import '../di/injector.dart';
import '../zmode/zmode_ids.dart';
import 'nuvio_anime_mapping.dart';
import 'nuvio_manager.dart';
import 'nuvio_models.dart';

List<({String id, String label, String? repo, String? icon})> nuvioPickerRows(
  ZCanonical? title,
) {
  if (title == null ||
      (title.kind != ZKind.movie &&
          title.kind != ZKind.tv &&
          !(title.kind == ZKind.anime && isNuvioAnimeId(title.id))) ||
      !sl.isRegistered<NuvioManager>()) {
    return [];
  }
  final manager = sl<NuvioManager>();
  if (!manager.hasEnabledScrapers) return [];
  return [
    for (final repo in manager.repos)
      if (manager.hasTarget(nuvioRepoSourceId(repo.manifestUrl))) ...[
        for (final scraper in manager.scrapers)
          if (scraper.repoUrl == repo.manifestUrl &&
              manager.hasTarget(nuvioScraperSourceId(scraper.uid)))
            (
              id: nuvioScraperSourceId(scraper.uid),
              label: scraper.name,
              repo: repo.name,
              icon: scraper.logo,
            ),
      ],
  ];
}
