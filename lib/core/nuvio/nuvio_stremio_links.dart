import 'package:dio/dio.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

import '../di/injector.dart';
import '../metadata/title_badges.dart';
import '../models/video_source.dart';
import '../stremio/stremio_manager.dart';
import '../stremio/stremio_ref.dart';
import '../zmode/tmdb_catalogue.dart';
import 'nuvio_manager.dart';
import 'nuvio_anime_mapping.dart';
import 'nuvio_models.dart';
import 'nuvio_provider.dart';
import 'nuvio_stremio_query.dart';

bool get nuvioLinksAvailable =>
    sl.isRegistered<NuvioManager>() &&
    sl<NuvioManager>().hasEnabledScrapers &&
    sl<NuvioManager>().enableInStremioMode &&
    sl.isRegistered<NuvioProvider>();

Future<NuvioQuery?> nuvioLinkQuery(StremioRef ref, StremioNuvioHints? hints) =>
    resolveNuvioQueryForStremio(
      ref,
      hints: hints,
      animeLookup: sl.isRegistered<Dio>() ? nuvioAnimeLookup(sl<Dio>()) : null,
      imdbToTmdb: (imdbId) async {
        if (!sl.isRegistered<Dio>()) return null;
        final get = TmdbCatalogue.dioGet(sl<Dio>());
        try {
          return tmdbFromFind(
            await get('/find/$imdbId', const {'external_source': 'imdb_id'}),
          )?.id;
        } on TypeError {
          return null;
        }
      },
    );

/// One group per repo when "Group Plugins by Repository" is on, otherwise one
/// group per enabled plugin.
List<StremioInstallation> nuvioLinkInstallations() {
  final manager = sl<NuvioManager>();
  final grouped = manager.groupByRepo;
  final found = grouped
      ? [
          for (final repo in manager.repos)
            if (manager.hasTarget(nuvioRepoSourceId(repo.manifestUrl)))
              nuvioLinkInstallation(
                id: nuvioRepoSourceId(repo.manifestUrl),
                name: repo.name,
              ),
        ]
      : [
          for (final scraper in manager.scrapers)
            if (manager.hasTarget(nuvioScraperSourceId(scraper.uid)))
              nuvioLinkInstallation(
                id: nuvioScraperSourceId(scraper.uid),
                name: scraper.name,
              ),
        ];
  return found.isEmpty ? [nuvioLinkInstallation()] : found;
}

StremioInstallation nuvioLinkInstallation({String? id, String? name}) =>
    StremioInstallation(
      id: id ?? nuvioSourceId,
      name: name ?? sl<NuvioProvider>().displayName,
      version: '',
      manifestId: id ?? nuvioSourceId,
      types: const [],
      idPrefixes: const [],
      resources: const [],
      catalogs: const [],
      enabled: true,
      revision: 0,
      createdAt: 0,
      urlDigest: '',
    );

Future<List<StremioStream>> nuvioLinkStreams(
  NuvioQuery query,
  CancelToken cancel, {
  String? target,
}) async {
  final sources = await sl<NuvioProvider>().getLinkSheetSources(
    query,
    cancel,
    target: target,
  );
  return sources.map(_asStream).toList();
}

StremioStream _asStream(VideoSource source) => StremioStream(
  kind: StremioStreamKind.direct,
  url: source.url,
  headers: source.headers ?? const {},
  name: source.label ?? source.quality,
  subtitles: [
    for (final track in source.subtitles)
      StremioSubtitle(url: track.url, lang: track.lang, format: track.format),
  ],
);
