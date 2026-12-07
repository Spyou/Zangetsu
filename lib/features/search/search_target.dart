import '../../core/di/injector.dart';
import '../../core/mode/content_mode.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../../core/nuvio/nuvio_provider.dart';
import '../../core/repository/source_repository.dart';
import '../../core/stremio/stremio_manager.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/zmode/metadata_provider_prefs.dart';
import '../../core/zmode/metadata_repository.dart';

/// What one TV search runs on: a metadata provider, every source, or one
/// source (Stremio included, as source id `stremio`).
///
/// Picked from the TV search page's target chip or the phone remote, for that
/// search page only: the saved metadata provider and Home's catalogue stay as
/// they are.
class SearchTarget {
  /// Metadata search on [provider] (AniList, MyAnimeList, TMDB or Simkl).
  const SearchTarget.metadata(PreferredProvider this.provider)
    : sourceId = null;

  /// Search across every source for the mode.
  const SearchTarget.allSources() : provider = null, sourceId = null;

  /// Search on the single source [sourceId] (`stremio` for Stremio).
  const SearchTarget.source(String this.sourceId) : provider = null;

  /// Set for a metadata target.
  final PreferredProvider? provider;

  /// Set for a single-source target.
  final String? sourceId;

  /// True for a metadata provider target.
  bool get isMetadata => provider != null;

  /// Stable id used on the wire to the phone remote: `meta:<provider>`,
  /// `all`, or the source id.
  String get id =>
      provider != null ? 'meta:${provider!.name}' : sourceId ?? 'all';

  /// The target for [id] as produced by [id], or null when it is unknown.
  static SearchTarget? fromId(String id) {
    if (id == 'all') return const SearchTarget.allSources();
    if (id.startsWith('meta:')) {
      final name = id.substring(5);
      for (final p in PreferredProvider.values) {
        if (p.name == name) return SearchTarget.metadata(p);
      }
      return null;
    }
    return id.isEmpty ? null : SearchTarget.source(id);
  }

  @override
  bool operator ==(Object other) =>
      other is SearchTarget &&
      other.provider == provider &&
      other.sourceId == sourceId;

  @override
  int get hashCode => Object.hash(provider, sourceId);
}

/// Display name of metadata provider [p].
String searchProviderName(PreferredProvider p) => switch (p) {
  PreferredProvider.anilist => 'AniList',
  PreferredProvider.mal => 'MyAnimeList',
  PreferredProvider.tmdb => 'TMDB',
  PreferredProvider.simkl => 'Simkl',
};

/// Display name of [target] on this device.
String searchTargetName(SearchTarget target, {required String allSources}) {
  final provider = target.provider;
  if (provider != null) return searchProviderName(provider);
  final id = target.sourceId;
  if (id == null) return allSources;
  if (id == stremioSourceId) return 'Stremio';
  return sl.isRegistered<SourceRepository>()
      ? sl<SourceRepository>().displayName(id)
      : id;
}

/// Every target the TV search can switch to, in display order: the metadata
/// providers for the current browse kind (saved one first), Stremio when an
/// addon is enabled, all sources, then each installed source for the mode.
///
/// [everyKind] lists the anime and the movie catalogues whatever Home shows
/// (the TV Sources page), Home's own first. [includeAllSources] adds the
/// all-sources entry (the TV search always asks
/// for it: the Sources page turns several sources on through it). [mode]
/// overrides the Home content mode, like the search's own forced mode.
List<SearchTarget> tvSearchTargets({
  bool includeAllSources = false,
  bool everyKind = false,
  ContentMode? mode,
}) {
  final providers = <PreferredProvider>[];
  if (sl.isRegistered<MetadataRepository>()) {
    try {
      final repo = sl<MetadataRepository>();
      providers.addAll(
        everyKind ? repo.allSearchProviders() : repo.searchProviders(),
      );
    } catch (_) {
      // A catalogue that cannot say (test fakes) offers no providers.
    }
  }
  final stremio =
      sl.isRegistered<StremioManager>() &&
      sl<StremioManager>().enabled.isNotEmpty;
  final contentMode =
      mode ??
      (sl.isRegistered<ContentModeCubit>()
          ? sl<ContentModeCubit>().state
          : null);
  final sources = sl.isRegistered<SourceRepository>()
      ? sl<SourceRepository>().loadedSources
      : const <({String id, String name})>[];
  return [
    for (final p in providers) SearchTarget.metadata(p),
    if (stremio) const SearchTarget.source(stremioSourceId),
    if (includeAllSources) const SearchTarget.allSources(),
    for (final s in sources)
      if (s.id != stremioSourceId &&
          s.id != nuvioSourceId &&
          !s.id.startsWith(nuvioScraperPrefix) &&
          !s.id.startsWith(nuvioRepoPrefix) &&
          (contentMode == null ||
              sourceIdMatchesContentMode(s.id, contentMode)))
        SearchTarget.source(s.id),
  ];
}

/// Id of a catalogue provider's result group in a TV all-sources search;
/// the same as its [SearchTarget.metadata] id, so the Sources page and the
/// result rows agree.
String catalogueGroupId(PreferredProvider p) => 'meta:${p.name}';

/// The catalogue provider a result group id from [catalogueGroupId] names,
/// or null for a source's group.
PreferredProvider? catalogueOfGroupId(String id) =>
    SearchTarget.fromId(id)?.provider;
