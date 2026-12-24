import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../../core/aniyomi/aniyomi_extension_service.dart';
import '../../core/aniyomi/aniyomi_repo.dart';
import '../../core/di/injector.dart';
import '../../core/hive/source_origin_store.dart';
import '../../core/mangayomi/mangayomi_manager.dart';
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mihon/mihon_manager.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/provider_manager.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/provider/provider_repo_registry.dart';
import 'aniyomi_repo_tab.dart' show kAniyomiReposBoxName;
import 'bloc/sources_state.dart';
import 'mihon_repo_tab.dart' show kMihonReposBoxName;

enum SourceProvider { zangetsu, cloudStream, aniyomi, mihon, mangayomi }

/// One installed source with a newer version, as far as the last check knows.
class ProviderUpdate {
  const ProviderUpdate(this.provider, this.id, this.apply);

  final SourceProvider provider;

  /// Unique within its provider.
  final String id;

  /// Installs the newer version. Throws on failure.
  final Future<void> Function() apply;
}

/// Every update waiting, over all providers. Fetches nothing.
List<ProviderUpdate> pendingProviderUpdates() => [
  ..._zangetsu(),
  if (Platform.isAndroid) ...[..._cloudStream(), ..._aniyomi(), ..._mihon()],
  ..._mangayomi(),
];

Iterable<ProviderUpdate> _zangetsu() {
  final registry = sl<ProviderRegistry>();
  final repos = sl<ProviderReposRegistry>();
  final tracked = repos.getAll();
  final outdated = SourcesState(
    installed: registry.getAll(),
    repos: tracked,
  ).updatableKeys;
  return [
    for (final repo in tracked)
      for (final source in repo.sources)
        if (outdated.contains(
          ProviderRegistry.providerKey(repo.url, source.id),
        ))
          ProviderUpdate(
            SourceProvider.zangetsu,
            ProviderRegistry.providerKey(repo.url, source.id),
            () => registry.install(
              sourceId: source.id,
              fileUrl: repos.resolveFileUrl(repo, source),
              logoUrl: ProviderReposRegistry.resolveLogoUrl(repo, source) ?? '',
              repoUrl: repo.url,
              displayName: source.name,
              version: source.version,
              force: true,
              claim: false,
            ),
          ),
  ];
}

Iterable<ProviderUpdate> _cloudStream() {
  final manager = sl<CloudStreamManager>();
  return [
    for (final g in manager.repoGroups)
      if (g.url.isNotEmpty)
        for (final u in manager.updatesFor(g.url))
          ProviderUpdate(
            SourceProvider.cloudStream,
            '${g.url}|${u.internalName}',
            () => manager.updatePlugin(u, repoUrl: g.url),
          ),
  ];
}

Iterable<ProviderUpdate> _aniyomi() {
  final manager = sl<AniyomiManager>();
  return _apks(
    SourceProvider.aniyomi,
    kAniyomiReposBoxName,
    (url) => [for (final u in manager.updatesFor(url)) (u.pkg, u.entry)],
    owns: manager.owns,
    install: (entry) async => (await AniyomiExtensionService().installFromRepo(
      entry,
      manager: manager,
      claim: false,
    )).isNotEmpty,
    updated: manager.clearUpdatesForPkg,
  );
}

Iterable<ProviderUpdate> _mihon() {
  final manager = sl<MihonManager>();
  return _apks(
    SourceProvider.mihon,
    kMihonReposBoxName,
    (url) => [for (final u in manager.updatesFor(url)) (u.pkg, u.entry)],
    owns: manager.owns,
    install: (entry) async => (await MihonExtensionService().installFromRepo(
      entry,
      manager: manager,
      claim: false,
    )).isNotEmpty,
    updated: manager.clearUpdatesForPkg,
  );
}

/// One update per extension. When two repos have one, the repo it was installed
/// from wins: another's copy can be signed differently.
Iterable<ProviderUpdate> _apks(
  SourceProvider provider,
  String reposBox,
  List<(String, AniyomiRepoEntry)> Function(String url) updatesFor, {
  required bool Function(String pkg) owns,
  required Future<bool> Function(AniyomiRepoEntry entry) install,
  required void Function(String pkg) updated,
}) {
  if (!Hive.isBoxOpen(reposBox)) return const [];
  final entries = <String, AniyomiRepoEntry>{};
  for (final url in Hive.box<String>(reposBox).values) {
    for (final (pkg, entry) in updatesFor(url)) {
      if (!owns(pkg)) continue;
      if (!entries.containsKey(pkg) ||
          SourceOriginStore.repoFor(pkg) == AniyomiRepo.normalizeBase(url)) {
        entries[pkg] = entry;
      }
    }
  }
  return [
    for (final MapEntry(key: pkg, value: entry) in entries.entries)
      ProviderUpdate(provider, pkg, () async {
        // It returns an empty list instead of throwing.
        if (!await install(entry)) {
          throw Exception('the new version could not be installed');
        }
        updated(pkg);
      }),
  ];
}

Iterable<ProviderUpdate> _mangayomi() {
  if (!sl.isRegistered<MangayomiManager>()) return const [];
  final manager = sl<MangayomiManager>();
  return [
    for (final source in manager.updates)
      ProviderUpdate(
        SourceProvider.mangayomi,
        source.key,
        () => manager.install(source),
      ),
  ];
}

/// Looks for new versions and installs nothing. The managers skip it when they
/// checked in the last half hour; Mangayomi's repos are read once per run.
/// Never throws.
Future<void> checkProviderUpdates() async {
  List<String> repos(String box) =>
      Hive.isBoxOpen(box) ? Hive.box<String>(box).values.toList() : const [];
  final mangayomi = sl.isRegistered<MangayomiManager>()
      ? sl<MangayomiManager>()
      : null;
  Future<void> quietly(Future<void> Function() check) async {
    try {
      await check();
    } catch (e) {
      debugPrint('[providers] update check failed: $e');
    }
  }

  await Future.wait([
    if (Platform.isAndroid) ...[
      quietly(sl<CloudStreamManager>().checkAllUpdates),
      quietly(
        () => sl<AniyomiManager>().checkAllUpdates(repos(kAniyomiReposBoxName)),
      ),
      quietly(
        () => sl<MihonManager>().checkAllUpdates(repos(kMihonReposBoxName)),
      ),
    ],
    if (mangayomi != null && mangayomi.installed.isNotEmpty)
      for (final url in mangayomi.repositories)
        if (mangayomi.catalogueFor(url).isEmpty)
          quietly(() => mangayomi.refreshRepository(url)),
  ]);
}

/// How far [updateProviders] is. [provider] is being updated and has [left] to
/// go; [waiting] come after it.
typedef ProviderUpdateProgress = ({
  int at,
  int of,
  SourceProvider provider,
  int left,
  Set<SourceProvider> waiting,
});

/// Null when nothing is being updated. Lives here, not in the page, so leaving
/// the page neither stops it nor lets it start twice.
final ValueNotifier<ProviderUpdateProgress?> providerUpdateProgress =
    ValueNotifier(null);

/// Installs every update waiting, or [only] one provider's, one at a time,
/// going on past failures. Null when it is already running.
Future<({int updated, int failed})?> updateProviders([
  SourceProvider? only,
]) async {
  if (providerUpdateProgress.value != null) return null;
  final all = [
    for (final u in pendingProviderUpdates())
      if (only == null || u.provider == only) u,
  ];
  var updated = 0, failed = 0;
  try {
    for (final (i, item) in all.indexed) {
      final rest = all.skip(i);
      providerUpdateProgress.value = (
        at: i + 1,
        of: all.length,
        provider: item.provider,
        left: rest.where((u) => u.provider == item.provider).length,
        waiting: {
          for (final u in rest)
            if (u.provider != item.provider) u.provider,
        },
      );
      // Updated or uninstalled from its own screen meanwhile.
      final now = pendingProviderUpdates()
          .where((u) => u.provider == item.provider && u.id == item.id)
          .firstOrNull;
      if (now == null) continue;
      try {
        await now.apply();
        updated++;
      } catch (e) {
        debugPrint('[providers] update of ${item.id} failed: $e');
        failed++;
      }
    }
  } finally {
    providerUpdateProgress.value = null;
  }
  return (updated: updated, failed: failed);
}
