import 'package:flutter/material.dart';
import 'package:hive/hive.dart';

import '../../core/aniyomi/aniyomi_repo.dart';
import '../../core/di/injector.dart';
import '../../core/hive/safe_box.dart';
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mihon/mihon_manager.dart';
import '../../core/mihon/mihon_provider.dart';
import '../../core/mihon/mihon_repo.dart';
import '../../core/prefs/source_lang_prefs.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/ui/global_messenger.dart';
import '../../l10n/l10n.dart';
import 'apk_sources_view.dart';
import 'mihon_repo_tab.dart' show kMihonReposBoxName, MihonAddRepoDialog;

/// The Mihon (manga) sources screen. Phone only: the hub shows no Mihon row on
/// TV, so nothing routes here there.
class MihonSourcesScreen extends StatefulWidget {
  const MihonSourcesScreen({super.key, this.fetchIndex});

  /// Replaces the network fetch of a repo's list in tests.
  @visibleForTesting
  final Future<List<AniyomiRepoEntry>> Function(String url)? fetchIndex;

  @override
  State<MihonSourcesScreen> createState() => _MihonSourcesScreenState();
}

class _MihonSourcesScreenState extends State<MihonSourcesScreen> {
  List<String> _mihonRepoUrls = [];
  late final _kind = _MihonKind(widget.fetchIndex ?? MihonRepo.fetchIndex);

  @override
  void initState() {
    super.initState();
    _loadMihonRepos();
  }

  Future<void> _loadMihonRepos() async {
    if (!Hive.isBoxOpen(kMihonReposBoxName)) {
      await openBoxSafely<String>(kMihonReposBoxName);
    }
    final box = Hive.box<String>(kMihonReposBoxName);
    if (mounted) setState(() => _mihonRepoUrls = _visibleRepos(box));
  }

  /// The repos the ACTIVE profile has added (the list in the box is shared).
  List<String> _visibleRepos(Box<String> box) =>
      sl.isRegistered<ProfileSources>()
      ? sl<ProfileSources>().ownedOf(ProfileSources.nsMihonRepo, box.values)
      : box.values.toList();

  Future<void> _addMihonRepo(String url) async {
    if (!Hive.isBoxOpen(kMihonReposBoxName)) {
      await openBoxSafely<String>(kMihonReposBoxName);
    }
    final box = Hive.box<String>(kMihonReposBoxName);
    final owners = sl.isRegistered<ProfileSources>()
        ? sl<ProfileSources>()
        : null;
    if (owners != null && owners.isLocked) {
      showGlobalSnack("This profile uses the main profile's sources.");
      return;
    }
    final existed = box.values.contains(url);
    if (existed &&
        (owners == null || owners.isVisible(ProfileSources.nsMihonRepo, url))) {
      return;
    }
    if (!existed) await box.add(url);
    await owners?.addOwner(
      ProfileSources.nsMihonRepo,
      url,
      alreadyOnDevice: existed,
    );
    if (mounted) setState(() => _mihonRepoUrls = _visibleRepos(box));
  }

  Future<void> _removeMihonRepo(String url) async {
    if (!Hive.isBoxOpen(kMihonReposBoxName)) return;
    final box = Hive.box<String>(kMihonReposBoxName);
    final key = box
        .toMap()
        .entries
        .where((e) => e.value == url)
        .map((e) => e.key)
        .firstOrNull;
    final owners = sl.isRegistered<ProfileSources>()
        ? sl<ProfileSources>()
        : null;
    if (owners != null && owners.isLocked) {
      showGlobalSnack("This profile uses the main profile's sources.");
      return;
    }
    // Only this profile's copy goes; the repo is dropped when nobody has it.
    final last =
        owners == null ||
        await owners.removeOwner(ProfileSources.nsMihonRepo, url);
    if (key != null && last) await box.delete(key);
    if (mounted) setState(() => _mihonRepoUrls = _visibleRepos(box));
  }

  /// Shows the add-repo dialog and, on a chosen URL, persists it directly.
  Future<void> _showAddMihonRepoDialog(BuildContext context) async {
    final Set<String> alreadyAdded = {};
    if (Hive.isBoxOpen(kMihonReposBoxName)) {
      alreadyAdded.addAll(_visibleRepos(Hive.box<String>(kMihonReposBoxName)));
    }
    final url = await showDialog<String>(
      context: context,
      builder: (_) => MihonAddRepoDialog(alreadyAddedUrls: alreadyAdded),
    );
    if (url == null || url.isEmpty) return;
    await _addMihonRepo(url);
  }

  @override
  Widget build(BuildContext context) {
    return ApkSourcesView(
      kind: _kind,
      repoUrls: _mihonRepoUrls,
      onAddRepo: () => _showAddMihonRepoDialog(context),
      onRemoveRepo: _removeMihonRepo,
    );
  }
}

class _MihonKind extends ApkSourcesKind {
  _MihonKind(this._fetch);

  final Future<List<AniyomiRepoEntry>> Function(String url) _fetch;

  MihonManager get _manager => sl<MihonManager>();

  @override
  String title(AppLocalizations l10n) => l10n.mihon;
  @override
  String addRepo(AppLocalizations l10n) => l10n.addMihonRepo;
  @override
  String noneInstalled(AppLocalizations l10n) => l10n.noMihonSourcesInstalled;
  @override
  String noRepos(AppLocalizations l10n) =>
      l10n.noMihonReposAddedYetNTapAddMihonRepoToAddOne;

  @override
  Listenable get changes => _manager;
  @override
  LangPrefs? get langPrefs =>
      sl.isRegistered<MangaLangPrefs>() ? sl<MangaLangPrefs>() : null;
  @override
  String get installedBox => MihonExtensionService.installedBoxName;
  @override
  bool get groupLanguages => true;

  static List<ApkSource> _sourcesOf(List<MihonProvider> providers) => [
    for (final p in providers)
      ApkSource(
        sourceId: p.sourceId,
        id: p.info.id,
        name: p.displayName,
        lang: p.info.lang,
        pkg: p.pkg,
        version: p.version,
        versionCode: p.versionCode,
        nsfw: p.info.nsfw,
      ),
  ];

  @override
  List<ApkSource> get sources => _sourcesOf(_manager.all);
  @override
  List<ApkSource> get onDevice => _sourcesOf(_manager.allInstalled);
  @override
  bool owns(String pkg) => _manager.owns(pkg);

  @override
  Future<List<AniyomiRepoEntry>> fetchIndex(String url) => _fetch(url);

  // installFromRepo returns an empty list instead of throwing.
  @override
  Future<bool> install(AniyomiRepoEntry entry, {required bool claim}) async =>
      (await MihonExtensionService().installFromRepo(
        entry,
        manager: _manager,
        claim: claim,
      )).isNotEmpty;
  @override
  void updated(String pkg) => _manager.clearUpdatesForPkg(pkg);

  @override
  Future<bool> release(String pkg) => _manager.releaseExtension(pkg);

  @override
  Future<String?> delete(String pkg) async {
    final failure = await MihonExtensionService.uninstall(pkg);
    _manager.removeWhere((p) => p.pkg == pkg);
    return failure;
  }

  @override
  Future<bool> hasSettings(int id) =>
      MihonExtensionService().hasSourceSettings(id);
}
