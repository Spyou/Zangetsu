import 'package:equatable/equatable.dart';

import '../../../core/provider/provider_registry.dart';
import '../../../core/provider/provider_repo_registry.dart';

enum SourcesStatus { initial, ready }

/// Immutable snapshot for the Sources screen.
///
/// Holds the full installed registry ([installed]) and the tracked repos
/// ([repos]). Both are re-read straight from Hive whenever either box
/// changes, so the Installed and Repos tabs stay in sync no matter who
/// mutated the registry.
class SourcesState extends Equatable {
  const SourcesState({
    this.status = SourcesStatus.initial,
    this.installed = const [],
    this.repos = const [],
    this.notice,
    this.noticeSeq = 0,
  });

  final SourcesStatus status;
  final List<ProviderRegistryEntry> installed;
  final List<ProviderRepo> repos;

  /// Transient user-facing notice (e.g. "Installed X"). Paired with
  /// [noticeSeq] so the UI's BlocListener can detect repeats — two
  /// identical messages still need to fire two snackbars, which would
  /// otherwise be deduped by Equatable.
  final String? notice;
  final int noticeSeq;

  // The maps below are worked out once per state and kept here: every row
  // of the Sources lists asks for them, and rebuilding them for each row
  // made a list of a hundred-plus providers crawl on a TV. A state never
  // changes, so the first answer stays right.
  static final _installedV = Expando<Map<String, String>>('installedVersions');
  static final _manifestV = Expando<Map<String, String>>('manifestVersions');
  static final _manifestLogos = Expando<Map<String, String>>('manifestLogos');

  /// Composite keys (`providerKey(repoUrl, sourceId)`) of every installed
  /// entry — drives the Repos tab's Install / Installed pill state.
  Set<String> get installedKeys => installed
      .map((e) => ProviderRegistry.providerKey(e.originRepoUrl, e.name))
      .toSet();

  /// Installed version per composite key.
  Map<String, String> get installedVersions => _installedV[this] ??= {
    for (final e in installed)
      ProviderRegistry.providerKey(e.originRepoUrl, e.name): e.version,
  };

  /// The latest manifest version advertised per composite key, across all
  /// tracked repos.
  Map<String, String> get manifestVersions => _manifestV[this] ??= {
    for (final repo in repos)
      for (final s in repo.sources)
        ProviderRegistry.providerKey(repo.url, s.id): s.version,
  };

  /// The logo each tracked manifest advertises, per composite key. Absent when
  /// a manifest declares none — the row keeps its letter tile.
  ///
  /// Read from the manifest, not from [ProviderRegistryEntry.logoUrl], because
  /// that snapshot is only written at install time: a source installed before
  /// the field existed would otherwise never get an icon. Built the same way
  /// as [manifestVersions], off the repos already parsed into this state.
  Map<String, String> get manifestLogos {
    final cached = _manifestLogos[this];
    if (cached != null) return cached;
    final out = <String, String>{};
    for (final repo in repos) {
      for (final s in repo.sources) {
        final url = ProviderReposRegistry.resolveLogoUrl(repo, s);
        if (url != null && url.isNotEmpty) {
          out[ProviderRegistry.providerKey(repo.url, s.id)] = url;
        }
      }
    }
    return _manifestLogos[this] = out;
  }

  /// Whether the installed source at [key] has a newer version available in
  /// its repo's current manifest.
  bool hasUpdate(String key) {
    final installedV = installedVersions[key];
    final manifestV = manifestVersions[key];
    if (installedV == null || manifestV == null) return false;
    return isProviderVersionNewer(manifestV, installedV);
  }

  /// Composite keys (in any repo) that have an update available.
  Set<String> get updatableKeys => installedKeys.where(hasUpdate).toSet();

  SourcesState copyWith({
    SourcesStatus? status,
    List<ProviderRegistryEntry>? installed,
    List<ProviderRepo>? repos,
    String? notice,
    int? noticeSeq,
  }) => SourcesState(
    status: status ?? this.status,
    installed: installed ?? this.installed,
    repos: repos ?? this.repos,
    notice: notice ?? this.notice,
    noticeSeq: noticeSeq ?? this.noticeSeq,
  );

  @override
  List<Object?> get props => [
    status,
    // ProviderRegistryEntry / ProviderRepo aren't Equatable, so compare
    // on their serialisable shape to get value equality for rebuilds.
    installed.map((e) => e.toJson()).toList(),
    repos.map((r) => r.toJson()).toList(),
    notice,
    noticeSeq,
  ];
}
