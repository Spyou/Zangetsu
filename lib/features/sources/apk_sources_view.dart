import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:hive/hive.dart';

import '../../core/aniyomi/aniyomi_repo.dart';
import '../../core/aniyomi/aniyomi_update.dart';
import '../../core/hive/source_icon_store.dart';
import '../../core/hive/source_origin_store.dart';
import '../../core/i18n/source_languages.dart';
import '../../core/prefs/source_lang_prefs.dart';
import '../../core/repository/source_actions.dart' as source_actions;
import '../../core/state/active_source_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/states.dart';
import '../../l10n/l10n.dart';
import '../settings/settings_route.dart';
import 'locked_sources_banner.dart';
import 'sources_search_field.dart';
import 'sources_ui.dart';

/// The languages an extension offers. A multi-language one lists them on its
/// sources, not on itself.
Set<String> _apkLangsOf(AniyomiRepoEntry e) => e.sources.isEmpty
    ? {sourceLangBase(e.lang)}
    : {for (final s in e.sources) sourceLangBase(s.lang)};

/// Shown when any of its languages is on; '' is a source for every language.
bool _apkLangShown(AniyomiRepoEntry e, Set<String> enabled) =>
    _apkLangsOf(e).any((l) => l.isEmpty || enabled.contains(l));

String _apkLangName(String lang) {
  final base = sourceLangBase(lang);
  return base.isEmpty ? 'Multi-language' : sourceLangLabel(base);
}

/// Owner and name of a repo kept on GitHub, or null.
(String, String)? _apkGitHubRepo(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  var parts = uri.pathSegments;
  if (uri.host == 'cdn.jsdelivr.net' && parts.firstOrNull == 'gh') {
    parts = parts.sublist(1);
  } else if (uri.host != 'raw.githubusercontent.com' &&
      uri.host != 'github.com') {
    return null;
  }
  return parts.length < 2 ? null : (parts[0], parts[1].split('@').first);
}

/// [url] null is the group of extensions no added repo lists.
String _apkRepoName(String? url) {
  if (url == null) return 'Other';
  final repo = _apkGitHubRepo(url);
  if (repo != null) return '${repo.$1}/${repo.$2}';
  final host = Uri.tryParse(url)?.host ?? '';
  return host.isEmpty ? url : host;
}

String? _apkRepoAvatar(String? url) {
  final repo = url == null ? null : _apkGitHubRepo(url);
  return repo == null ? null : 'https://github.com/${repo.$1}.png?size=120';
}

/// What every added repo offers, fetched once while the screen is open.
class _ApkCatalogs extends ChangeNotifier {
  _ApkCatalogs(this._fetch);

  final Future<List<AniyomiRepoEntry>> Function(String url) _fetch;
  final _entries = <String, List<AniyomiRepoEntry>>{};
  final _pkgs = <String, Set<String>>{};
  final _errors = <String, String>{};
  final _loading = <String, Future<void>>{};
  bool _disposed = false;

  List<AniyomiRepoEntry>? of(String url) => _entries[url];
  String? errorOf(String url) => _errors[url];
  bool get loading => _loading.isNotEmpty;

  /// Every one of [urls] answered, so "in none of them" can be trusted.
  bool complete(List<String> urls) => urls.every(_entries.containsKey);

  bool failed(List<String> urls) => urls.any(_errors.containsKey);

  Future<void> load(String url) => _loading[url] ??= _load(url);

  Future<void> _load(String url) async {
    _errors.remove(url);
    try {
      final list = [...await _fetch(url)]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      _entries[url] = list;
      _pkgs[url] = {for (final e in list) e.pkg};
    } catch (e) {
      _errors[url] = '$e';
    }
    _loading.remove(url);
    if (!_disposed) notifyListeners();
  }

  /// The repo [pkg] came from: the one it was installed from, else the first
  /// that lists it. Null when there is none.
  String? repoOf(String pkg, List<String> urls) {
    final saved = SourceOriginStore.repoFor(pkg);
    for (final url in urls) {
      if (saved != null && AniyomiRepo.normalizeBase(url) == saved) return url;
    }
    for (final url in urls) {
      if (_pkgs[url]?.contains(pkg) ?? false) {
        // Installed before the origin was saved.
        if (saved == null && complete(urls)) {
          SourceOriginStore.record(pkg, AniyomiRepo.normalizeBase(url));
        }
        return url;
      }
    }
    return null;
  }

  /// No added repo lists [pkg] any more, so it can't be updated.
  bool isObsolete(String pkg, List<String> urls) =>
      urls.isNotEmpty &&
      complete(urls) &&
      !urls.any((url) => _pkgs[url]!.contains(pkg));

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// An installed source, as this screen shows it.
class ApkSource {
  const ApkSource({
    required this.sourceId,
    required this.id,
    required this.name,
    required this.lang,
    required this.pkg,
    required this.version,
    required this.versionCode,
    required this.nsfw,
  });

  /// The app's id for it (`ani:1`), and the extension's own.
  final String sourceId;
  final int id;
  final String name;
  final String lang;
  final String pkg;
  final String version;
  final int versionCode;
  final bool nsfw;
}

/// What differs between the providers whose extensions are APKs from a repo.
abstract class ApkSourcesKind {
  String title(AppLocalizations l10n);
  String addRepo(AppLocalizations l10n);
  String noneInstalled(AppLocalizations l10n);
  String noRepos(AppLocalizations l10n);

  /// Its manager: tells when anything installed changes.
  Listenable get changes;
  LangPrefs? get langPrefs;

  /// Hive box with the installed packages.
  String get installedBox;

  /// One source per language is common here (one extension can hold sixty), so
  /// they share a row that opens, with the languages the viewer picked.
  bool get groupLanguages => false;

  /// What the active profile has.
  List<ApkSource> get sources;

  /// Everything installed, whoever has it.
  List<ApkSource> get onDevice;
  bool owns(String pkg);

  Future<List<AniyomiRepoEntry>> fetchIndex(String url);

  /// False when it could not be installed. Without [claim] the active profile
  /// doesn't get it.
  Future<bool> install(AniyomiRepoEntry entry, {required bool claim});
  void updated(String pkg);

  /// Takes [pkg] off the active profile. False when it has to stay on the
  /// device.
  Future<bool> release(String pkg);

  /// Deletes [pkg] from the device. The reason when that failed.
  Future<String?> delete(String pkg);
  Future<bool> hasSettings(int id);

  Set<String> get _enabledLangs => langPrefs?.enabled ?? defaultSourceLangs();

  /// Installed for the active profile. The box is asked too: an extension that
  /// failed to load still has to be removable.
  Set<String> get _installed => {
    if (Hive.isBoxOpen(installedBox))
      for (final pkg in Hive.box<dynamic>(installedBox).keys)
        if (owns('$pkg')) '$pkg',
    for (final s in sources) s.pkg,
  };

  /// Installed sources by the repo they came from, in the order of [urls].
  /// Sources in no repo are last, under null.
  Map<String?, List<ApkSource>> _groups(
    _ApkCatalogs catalogs,
    List<String> urls,
  ) {
    final shown = groupLanguages
        ? visibleInstalledSources(
            sources,
            _enabledLangs,
            pkgOf: (s) => s.pkg,
            langOf: (s) => s.lang,
          )
        : sources;
    final byRepo = <String?, List<ApkSource>>{};
    for (final s in shown) {
      (byRepo[catalogs.repoOf(s.pkg, urls)] ??= []).add(s);
    }
    return {
      for (final url in [...urls, null])
        if (byRepo[url] != null) url: byRepo[url]!,
    };
  }

  /// [sources] as rows: one each, or one for all languages of a site. An
  /// extension can also hold several sites; those stay apart by name.
  List<List<ApkSource>> _rows(Iterable<ApkSource> sources) {
    if (!groupLanguages) {
      return [
        for (final s in sources) [s],
      ];
    }
    final bySite = <(String, String), List<ApkSource>>{};
    for (final s in sources) {
      (bySite[(s.pkg, s.name)] ??= []).add(s);
    }
    return bySite.values.toList();
  }

  /// Updates waiting, by package, with the repo they come from. Only for what
  /// this profile still has: updating a removed one would install it again.
  /// When two repos have one, the repo it was installed from wins. Read off the
  /// loaded repo lists, so it needs no check of its own.
  Map<String, (String, AniyomiUpdate)> _updates(
    _ApkCatalogs catalogs,
    List<String> urls,
  ) {
    final codes = {for (final s in sources) s.pkg: s.versionCode};
    final out = <String, (String, AniyomiUpdate)>{};
    for (final url in urls) {
      for (final e in catalogs.of(url) ?? const <AniyomiRepoEntry>[]) {
        final code = codes[e.pkg];
        if (code == null || code >= e.code) continue;
        if (!out.containsKey(e.pkg) || catalogs.repoOf(e.pkg, urls) == url) {
          out[e.pkg] = (
            url,
            AniyomiUpdate(
              pkg: e.pkg,
              name: e.name,
              installedCode: code,
              availableCode: e.code,
              availableVersion: e.version,
              entry: e,
            ),
          );
        }
      }
    }
    return out;
  }

  Future<void> _applyUpdate(AniyomiUpdate update) async {
    if (!await install(update.entry, claim: false)) {
      throw Exception('the new version could not be installed');
    }
    updated(update.pkg);
  }

  /// Asks, then takes the extension off this profile, and off the device when
  /// no other profile has it.
  Future<void> _uninstall(
    BuildContext context, {
    required String pkg,
    required String name,
  }) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final ok = await AppDialog.confirm(
      context,
      title: l10n.uninstallNameQuestion(name),
      message: l10n.thisRemovesTheExtensionFromYourInstalledSources,
      confirmLabel: l10n.uninstall,
      destructive: true,
    );
    if (ok != true || !await release(pkg)) return;
    final failure = await delete(pkg);
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            failure == null
                ? l10n.uninstalledName(name)
                : l10n.uninstallFailed(failure),
          ),
        ),
      );
  }
}

// ---------------------------------------------------------------------------
// Main screen: repos, and search across all of them
// ---------------------------------------------------------------------------

/// The phone screen of a provider whose extensions are APKs from a repo
/// (Aniyomi, Mihon). Same shape as the CloudStream screen: repos first, then
/// one repo's sources.
class ApkSourcesView extends StatefulWidget {
  const ApkSourcesView({
    super.key,
    required this.kind,
    required this.repoUrls,
    required this.onAddRepo,
    required this.onRemoveRepo,
  });

  final ApkSourcesKind kind;
  final List<String> repoUrls;
  final VoidCallback onAddRepo;
  final void Function(String url) onRemoveRepo;

  @override
  State<ApkSourcesView> createState() => _ApkSourcesViewState();
}

class _ApkSourcesViewState extends State<ApkSourcesView>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, vsync: this);
  ApkSourcesKind get _kind => widget.kind;
  late final _catalogs = _ApkCatalogs(_kind.fetchIndex);
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    widget.repoUrls.forEach(_catalogs.load);
  }

  @override
  void didUpdateWidget(ApkSourcesView old) {
    super.didUpdateWidget(old);
    for (final url in widget.repoUrls) {
      if (!old.repoUrls.contains(url)) _catalogs.load(url);
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _catalogs.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _open(String? url, {required bool catalog}) {
    final active = context.read<ActiveSourceCubit>();
    Navigator.of(context).push(
      SettingsContainerExpandRoute<void>(
        builder: (_) => BlocProvider.value(
          value: active,
          child: _ApkRepoPage(
            kind: _kind,
            url: url,
            catalog: catalog,
            repoUrls: widget.repoUrls,
            catalogs: _catalogs,
            onRemove: widget.onRemoveRepo,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _kind.changes,
        _catalogs,
        ?_kind.langPrefs,
      ]),
      builder: (context, _) {
        final updates = _kind._updates(_catalogs, widget.repoUrls);
        final query = _query.trim();
        return Scaffold(
          backgroundColor: AppColors.bg,
          appBar: floatingGlassPageAppBar(
            AppBar(
              title: sourcesTabTitle(
                _kind.title(context.l10n),
                action: SourcesTabReveal(
                  controller: _tabs,
                  tabs: const {1},
                  child: _ApkLanguageAction(
                    kind: _kind,
                    catalogs: _catalogs,
                    repoUrls: widget.repoUrls,
                  ),
                ),
              ),
              bottom: sourcesTabBar(
                [context.l10n.installed, context.l10n.repositories, 'Updates'],
                controller: _tabs,
                updates: updates.length,
              ),
            ),
          ),
          // Not while searching: it would sit on the results' Install buttons.
          floatingActionButton: query.isEmpty
              ? SourcesTabReveal(
                  controller: _tabs,
                  tabs: const {1},
                  child: sourcesFab(
                    onPressed: widget.onAddRepo,
                    label: _kind.addRepo(context.l10n),
                  ),
                )
              : null,
          body: Column(
            children: [
              SourcesTabReveal(
                controller: _tabs,
                tabs: const {0, 1},
                slide: true,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: SourcesSearchField(
                    controller: _searchCtrl,
                    onChanged: (q) => setState(() => _query = q),
                  ),
                ),
              ),
              const LockedSourcesBanner(),
              Expanded(
                child: TabBarView(
                  controller: _tabs,
                  children: [
                    _installed(updates, query),
                    _repos(updates, query),
                    _updatesTab(updates),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static const _padding = EdgeInsets.only(top: 8, bottom: 96);

  /// The repos you have sources from. With just one, its sources straight away.
  Widget _installed(
    Map<String, (String, AniyomiUpdate)> updates,
    String query,
  ) {
    final groups = _kind._groups(_catalogs, widget.repoUrls);
    if (groups.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        message: _kind.noneInstalled(context.l10n),
      );
    }
    // Repos still loading may yet claim what is in none so far.
    final sorting = groups.containsKey(null) && _catalogs.loading;
    if (query.isNotEmpty || (groups.length == 1 && !sorting)) {
      final rows = [
        for (final g in groups.entries)
          for (final row in _kind._rows(
            g.value.where((s) => sourceSearchMatches(query, s.name, s.lang)),
          ))
            (g.key, row),
      ];
      if (rows.isEmpty) {
        return EmptyState(
          icon: Icons.extension_outlined,
          message: 'No installed sources match "$query".',
        );
      }
      return ListView.builder(
        padding: _padding,
        itemCount: rows.length,
        itemBuilder: (_, i) => _apkInstalledRow(
          _kind,
          rows[i].$2,
          updates: updates,
          obsolete: _catalogs.isObsolete(rows[i].$2.first.pkg, widget.repoUrls),
          repoName: groups.length > 1 ? _apkRepoName(rows[i].$1) : null,
        ),
      );
    }
    final shown = [
      for (final g in groups.entries)
        if (g.key != null || !sorting) g,
    ];
    if (shown.isEmpty) {
      return Center(child: CircularProgressIndicator(color: AppColors.accent));
    }
    return BlocBuilder<ActiveSourceCubit, String>(
      builder: (context, activeId) => ListView(
        padding: _padding,
        children: [
          for (final g in shown)
            _ApkRepoRow(
              url: g.key,
              detail: [
                switch (_kind._rows(g.value).length) {
                  1 => '1 source',
                  final n => context.l10n.sourcesCount(n),
                },
                for (final s in g.value)
                  if (s.sourceId == activeId) s.name,
              ].join(' • '),
              updates: updates.values.where((u) => u.$1 == g.key).length,
              onTap: () => _open(g.key, catalog: false),
            ),
        ],
      ),
    );
  }

  /// Every added repo. Tapping one shows what it offers.
  Widget _repos(Map<String, (String, AniyomiUpdate)> updates, String query) {
    final urls = widget.repoUrls;
    if (urls.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        message: _kind.noRepos(context.l10n),
      );
    }
    if (query.isEmpty) {
      final installed = _kind._installed;
      return ListView.builder(
        padding: _padding,
        itemCount: urls.length,
        itemBuilder: (context, i) {
          final url = urls[i];
          final list = _catalogs.of(url);
          return _ApkRepoRow(
            url: url,
            detail: list != null
                ? '${list.where((e) => installed.contains(e.pkg)).length} of '
                      '${list.length} installed'
                : _catalogs.errorOf(url) != null
                ? context.l10n.failedToLoad
                : context.l10n.loading,
            updates: updates.values.where((u) => u.$1 == url).length,
            onTap: () => _open(url, catalog: true),
          );
        },
      );
    }
    final enabled = _kind._enabledLangs;
    final installed = _kind._installed;
    final rows = [
      for (final url in urls)
        for (final e in _catalogs.of(url) ?? const <AniyomiRepoEntry>[])
          if (_apkLangShown(e, enabled) &&
              sourceSearchMatches(query, e.name, e.lang))
            (url, e),
    ];
    if (rows.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        message: context.l10n.noExtensionsMatchQuery(query),
      );
    }
    return ListView.builder(
      padding: _padding,
      itemCount: rows.length,
      itemBuilder: (_, i) => _ApkEntryRow(
        kind: _kind,
        installed: installed.contains(rows[i].$2.pkg),
        key: ValueKey('${rows[i].$1}|${rows[i].$2.pkg}'),
        entry: rows[i].$2,
        update: updates[rows[i].$2.pkg]?.$2,
        repoName: _apkRepoName(rows[i].$1),
      ),
    );
  }

  Widget _updatesTab(Map<String, (String, AniyomiUpdate)> updates) {
    // Not "up to date" before every repo has answered.
    if (updates.isEmpty && _catalogs.loading) {
      return Center(child: CircularProgressIndicator(color: AppColors.accent));
    }
    if (updates.isEmpty && _catalogs.failed(widget.repoUrls)) {
      return EmptyState(
        icon: Icons.cloud_off_rounded,
        message: context.l10n.failedToLoad,
        actionLabel: context.l10n.retry,
        onAction: () => widget.repoUrls
            .where((url) => _catalogs.errorOf(url) != null)
            .forEach(_catalogs.load),
      );
    }
    final versions = {for (final p in _kind.sources) p.pkg: p.version};
    return SourceUpdatesTab(
      flat: true,
      items: [
        for (final (url, u) in updates.values)
          SourceUpdateItem(
            id: u.pkg,
            name: u.name,
            detail: 'v${versions[u.pkg] ?? ''} → v${u.availableVersion}',
            group: _apkRepoName(url),
            icon: u.entry.iconUrl,
            apply: () => _kind._applyUpdate(u),
          ),
      ],
    );
  }
}

class _ApkRepoRow extends StatelessWidget {
  const _ApkRepoRow({
    required this.url,
    required this.detail,
    required this.updates,
    required this.onTap,
  });

  final String? url;
  final String detail;
  final int updates;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SourceRow(
    name: _apkRepoName(url),
    detail: detail,
    icon: _apkRepoAvatar(url),
    logoSize: 46,
    onTap: onTap,
    trailing: [
      if (updates > 0) SourceCountBadge(updates),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: Icon(
          Icons.chevron_right_rounded,
          color: AppColors.textTertiary,
          size: 22,
        ),
      ),
    ],
  );
}

// ---------------------------------------------------------------------------
// Languages
// ---------------------------------------------------------------------------

/// The globe in the top bar: which languages the repo lists show.
class _ApkLanguageAction extends StatelessWidget {
  const _ApkLanguageAction({
    required this.kind,
    required this.catalogs,
    required this.repoUrls,
  });

  final ApkSourcesKind kind;
  final _ApkCatalogs catalogs;
  final List<String> repoUrls;

  @override
  Widget build(BuildContext context) {
    final prefs = kind.langPrefs;
    if (prefs == null) return const SizedBox.shrink();
    return FloatingGlassClusterAction(
      icon: Icons.language_rounded,
      tooltip: context.l10n.languages,
      onPressed: () => _show(context, prefs),
    );
  }

  void _show(BuildContext context, LangPrefs prefs) {
    final counts = <String, int>{};
    void count(Iterable<String> langs) {
      for (final l in langs) {
        if (l.isNotEmpty) counts[l] = (counts[l] ?? 0) + 1;
      }
    }

    for (final url in repoUrls) {
      for (final e in catalogs.of(url) ?? const <AniyomiRepoEntry>[]) {
        count(_apkLangsOf(e));
      }
    }
    // The choice also applies to the source picker, so a language only your
    // installed sources have needs a row too.
    final installed = presentLangCodes(kind.sources, (s) => s.lang);
    count(installed.where((l) => !counts.containsKey(l)).toList());
    showSourceLanguages(
      context,
      listenable: prefs,
      counts: counts,
      label: _apkLangName,
      isOn: (code) => kind._enabledLangs.contains(code),
      onChanged: (code, on) {
        final langs = {...kind._enabledLangs};
        prefs.setEnabled(on ? (langs..add(code)) : (langs..remove(code)));
      },
      onShowAll: () =>
          prefs.setEnabled({...kind._enabledLangs, ...counts.keys}),
    );
  }
}

// ---------------------------------------------------------------------------
// One repo
// ---------------------------------------------------------------------------

/// A single repo's page: what you installed from it, or with [catalog] all it
/// offers. [url] null is the group of sources no added repo lists.
class _ApkRepoPage extends StatefulWidget {
  const _ApkRepoPage({
    required this.kind,
    required this.url,
    required this.catalog,
    required this.repoUrls,
    required this.catalogs,
    required this.onRemove,
  });

  final ApkSourcesKind kind;
  final String? url;
  final bool catalog;
  final List<String> repoUrls;
  final _ApkCatalogs catalogs;
  final void Function(String url) onRemove;

  @override
  State<_ApkRepoPage> createState() => _ApkRepoPageState();
}

class _ApkRepoPageState extends State<_ApkRepoPage> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _check(String url) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(l10n.checkingForUpdates)));
    await widget.catalogs.load(url);
    final failed = widget.catalogs.errorOf(url) != null;
    final n = widget.kind
        ._updates(widget.catalogs, widget.repoUrls)
        .values
        .where((u) => u.$1 == url)
        .length;
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            failed
                ? l10n.failedToLoad
                : n == 0
                ? l10n.alreadyUpToDate
                : n == 1
                ? l10n.oneUpdate
                : l10n.nUpdates(n),
          ),
        ),
      );
  }

  Future<void> _updateAll(List<AniyomiUpdate> updates) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(l10n.updating)));
    var done = 0;
    for (final u in updates) {
      try {
        await widget.kind._applyUpdate(u);
        done++;
      } catch (_) {
        // Still listed under Updates, so it can be tried again.
      }
    }
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(l10n.updatedSourcesCount(done, done == 1 ? '' : 's')),
        ),
      );
  }

  Future<void> _remove(String url) async {
    final ok = await AppDialog.confirm(
      context,
      title: context.l10n.removeRepo,
      message:
          context.l10n.alreadyInstalledExtensionsStay +
          context.l10n.youCanAddRepoBackLater,
      confirmLabel: context.l10n.removeDownloadTooltip,
      destructive: true,
    );
    if (ok != true || !mounted) return;
    Navigator.of(context).pop();
    widget.onRemove(url);
  }

  void _showMenu(String url, List<AniyomiUpdate> updates) => showSourceMenu(
    context,
    name: _apkRepoName(url),
    detail: Uri.tryParse(url)?.host ?? url,
    icon: _apkRepoAvatar(url),
    items: [
      SourceMenuItem(
        icon: Icons.refresh_rounded,
        label: context.l10n.checkForUpdates,
        onTap: () => _check(url),
      ),
      if (updates.isNotEmpty)
        SourceMenuItem(
          icon: Icons.system_update_alt_rounded,
          label: context.l10n.updateAllCount(updates.length),
          onTap: () => _updateAll(updates),
        ),
      SourceMenuItem(
        icon: Icons.delete_outline_rounded,
        label: context.l10n.removeRepo2,
        destructive: true,
        onTap: () => _remove(url),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final url = widget.url;
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.kind.changes,
        widget.catalogs,
        ?widget.kind.langPrefs,
      ]),
      builder: (context, _) {
        final updates = widget.kind._updates(widget.catalogs, widget.repoUrls);
        final here = [
          for (final (from, u) in updates.values)
            if (from == url) u,
        ];
        return Scaffold(
          backgroundColor: AppColors.bg,
          appBar: floatingGlassPageAppBar(
            AppBar(
              title: Text(_apkRepoName(url), style: AppText.barTitle),
              actions: [
                if (widget.catalog)
                  _ApkLanguageAction(
                    kind: widget.kind,
                    catalogs: widget.catalogs,
                    repoUrls: widget.repoUrls,
                  ),
                if (url != null)
                  FloatingGlassClusterAction(
                    icon: Icons.more_vert_rounded,
                    tooltip: context.l10n.more,
                    onPressed: () => _showMenu(url, here),
                  ),
              ],
            ),
          ),
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: SourcesSearchField(
                    controller: _searchCtrl,
                    onChanged: (q) => setState(() => _query = q.trim()),
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: LockedSourcesBanner()),
              if (widget.catalog && url != null)
                _catalog(url, updates)
              else
                _installed(updates),
              const SliverPadding(padding: EdgeInsets.only(bottom: 48)),
            ],
          ),
        );
      },
    );
  }

  Widget _empty(String message, {String? action, VoidCallback? onAction}) =>
      SliverFillRemaining(
        hasScrollBody: false,
        child: EmptyState(
          icon: Icons.extension_outlined,
          message: message,
          actionLabel: action,
          onAction: onAction,
        ),
      );

  Widget _installed(Map<String, (String, AniyomiUpdate)> updates) {
    final rows = widget.kind._rows(
      (widget.kind._groups(widget.catalogs, widget.repoUrls)[widget.url] ??
              const [])
          .where((s) => sourceSearchMatches(_query, s.name, s.lang)),
    );
    if (rows.isEmpty) {
      return _empty(
        _query.isEmpty
            ? widget.kind.noneInstalled(context.l10n)
            : 'No installed sources match "$_query".',
      );
    }
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, i) => _apkInstalledRow(
        widget.kind,
        rows[i],
        updates: updates,
        obsolete: widget.catalogs.isObsolete(
          rows[i].first.pkg,
          widget.repoUrls,
        ),
      ),
    );
  }

  Widget _catalog(String url, Map<String, (String, AniyomiUpdate)> updates) {
    final all = widget.catalogs.of(url);
    if (all == null) {
      return widget.catalogs.errorOf(url) != null
          ? _empty(
              context.l10n.failedToLoad,
              action: context.l10n.retry,
              onAction: () => widget.catalogs.load(url),
            )
          : SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: CircularProgressIndicator(color: AppColors.accent),
              ),
            );
    }
    if (all.isEmpty) return _empty(context.l10n.noExtensionsFoundInThisRepo);
    final enabled = widget.kind._enabledLangs;
    final installed = widget.kind._installed;
    final rows = [
      for (final e in all)
        if (_apkLangShown(e, enabled) &&
            sourceSearchMatches(_query, e.name, e.lang))
          e,
    ];
    if (rows.isEmpty) return _empty(context.l10n.noResults);
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, i) => _ApkEntryRow(
        kind: widget.kind,
        installed: installed.contains(rows[i].pkg),
        key: ValueKey(rows[i].pkg),
        entry: rows[i],
        update: updates[rows[i].pkg]?.$2,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Rows
// ---------------------------------------------------------------------------

/// Shared by both rows: runs one install or update with a spinner and says how
/// it went.
mixin _ApkBusy<T extends StatefulWidget> on State<T> {
  ApkSourcesKind get kind;
  bool busy = false;

  Future<void> run(
    Future<void> Function() action, {
    required String done,
    required String Function(String error) failed,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => busy = true);
    String message;
    try {
      await action();
      message = done;
    } catch (e) {
      message = failed('$e');
    }
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
    if (mounted) setState(() => busy = false);
  }

  Future<void> runUpdate(AniyomiUpdate update) {
    final l10n = context.l10n;
    return run(
      () => kind._applyUpdate(update),
      done: l10n.updatedName(update.name),
      failed: l10n.updateFailed,
    );
  }
}

/// One row of the installed list. [sources] has more than one when the
/// languages of an extension share it.
Widget _apkInstalledRow(
  ApkSourcesKind kind,
  List<ApkSource> sources, {
  required Map<String, (String, AniyomiUpdate)> updates,
  required bool obsolete,
  String? repoName,
}) {
  final update = updates[sources.first.pkg]?.$2;
  return sources.length == 1
      ? _ApkSourceRow(
          key: ValueKey(sources.first.sourceId),
          kind: kind,
          source: sources.first,
          update: update,
          obsolete: obsolete,
          repoName: repoName,
        )
      : _ApkLanguagesRow(
          key: ValueKey((sources.first.pkg, sources.first.name)),
          kind: kind,
          sources: sources,
          update: update,
          obsolete: obsolete,
          repoName: repoName,
        );
}

/// An extension with a source per language. Opens to show them.
class _ApkLanguagesRow extends StatefulWidget {
  const _ApkLanguagesRow({
    super.key,
    required this.kind,
    required this.sources,
    required this.update,
    required this.obsolete,
    this.repoName,
  });

  final ApkSourcesKind kind;
  final List<ApkSource> sources;
  final AniyomiUpdate? update;
  final bool obsolete;
  final String? repoName;

  @override
  State<_ApkLanguagesRow> createState() => _ApkLanguagesRowState();
}

class _ApkLanguagesRowState extends State<_ApkLanguagesRow> with _ApkBusy {
  bool _open = false;

  @override
  ApkSourcesKind get kind => widget.kind;

  @override
  Widget build(BuildContext context) {
    final first = widget.sources.first;
    final update = widget.update;
    final sources = [...widget.sources]
      ..sort((a, b) => _apkLangName(a.lang).compareTo(_apkLangName(b.lang)));
    return Column(
      children: [
        BlocBuilder<ActiveSourceCubit, String>(
          builder: (context, activeId) => SourceRow(
            name: first.name,
            detail: [
              context.l10n.languageCount(sources.length),
              if (first.version.isNotEmpty) 'v${first.version}',
              ?widget.repoName,
            ].join(' • '),
            icon: SourceIconStore.urlFor(first.pkg),
            labels: [if (widget.obsolete) 'Obsolete', if (first.nsfw) '18+'],
            active: sources.any((s) => s.sourceId == activeId),
            onTap: () => setState(() => _open = !_open),
            trailing: [
              if (busy || update != null)
                SourcePillButton(
                  label: context.l10n.update,
                  busy: busy,
                  onPressed: update == null ? null : () => runUpdate(update),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: const Icon(
                    Icons.expand_more_rounded,
                    color: AppColors.textTertiary,
                    size: 24,
                  ),
                ),
              ),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: !_open
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsetsDirectional.only(start: 24),
                  child: Column(
                    children: [
                      for (final s in sources)
                        _ApkSourceRow(
                          key: ValueKey(s.sourceId),
                          kind: kind,
                          source: s,
                          update: null,
                          obsolete: false,
                          language: true,
                        ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

/// An installed source. Tapping it makes it the active one. There is no switch:
/// these sources are always on.
class _ApkSourceRow extends StatefulWidget {
  const _ApkSourceRow({
    super.key,
    required this.kind,
    required this.source,
    required this.update,
    required this.obsolete,
    this.repoName,
    this.language = false,
  });

  final ApkSourcesKind kind;
  final ApkSource source;

  /// Under its extension's row, where only the language tells it apart.
  final bool language;
  final AniyomiUpdate? update;
  final bool obsolete;
  final String? repoName;

  @override
  State<_ApkSourceRow> createState() => _ApkSourceRowState();
}

class _ApkSourceRowState extends State<_ApkSourceRow> with _ApkBusy {
  bool _hasSettings = false;

  @override
  ApkSourcesKind get kind => widget.kind;

  @override
  void initState() {
    super.initState();
    _checkSettings();
  }

  Future<void> _checkSettings() async {
    final has = await kind.hasSettings(widget.source.id);
    if (mounted) setState(() => _hasSettings = has);
  }

  String get _detail {
    final source = widget.source;
    // The code tells variants of a language apart.
    if (widget.language) return source.lang;
    return [
      _apkLangName(source.lang),
      if (source.version.isNotEmpty) 'v${source.version}',
      ?widget.repoName,
    ].join(' • ');
  }

  void _showMenu() {
    final source = widget.source;
    // One extension can hold several sources, and they are removed together.
    final together = kind.sources.where((s) => s.pkg == source.pkg).length;
    showSourceMenu(
      context,
      name: source.name,
      detail: _detail,
      icon: SourceIconStore.urlFor(source.pkg),
      items: [
        if (_hasSettings)
          SourceMenuItem(
            icon: Icons.tune_rounded,
            label: context.l10n.sourceSettings,
            onTap: () => source_actions.openSourceSettings(
              context,
              source.sourceId,
              source.name,
            ),
          ),
        if (source_actions.webViewUrlFor(source.sourceId) != null)
          SourceMenuItem(
            icon: Icons.login_rounded,
            label: context.l10n.signInToSource,
            onTap: () => source_actions.openSourceWebView(source.sourceId),
          ),
        SourceMenuItem(
          icon: Icons.delete_outline_rounded,
          label: together > 1
              ? '${context.l10n.uninstall} (removes $together sources)'
              : context.l10n.uninstall,
          destructive: true,
          onTap: () =>
              kind._uninstall(context, pkg: source.pkg, name: source.name),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final update = widget.update;
    return BlocBuilder<ActiveSourceCubit, String>(
      builder: (context, activeId) => SourceRow(
        name: widget.language ? _apkLangName(source.lang) : source.name,
        detail: _detail,
        icon: SourceIconStore.urlFor(source.pkg),
        logoSize: widget.language ? 32 : 42,
        labels: [
          if (widget.obsolete) 'Obsolete',
          if (source.nsfw && !widget.language) '18+',
        ],
        active: source.sourceId == activeId,
        onTap: () {
          context.read<ActiveSourceCubit>().setSource(source.sourceId);
          ScaffoldMessenger.of(context)
            ..clearSnackBars()
            ..showSnackBar(
              SnackBar(
                content: Text(context.l10n.activeSourceColon(source.name)),
              ),
            );
        },
        trailing: [
          if (busy || update != null)
            SourcePillButton(
              label: context.l10n.update,
              busy: busy,
              onPressed: update == null ? null : () => runUpdate(update),
            ),
          IconButton(
            tooltip: context.l10n.more,
            icon: const Icon(Icons.more_vert_rounded, size: 20),
            color: AppColors.textSecondary,
            onPressed: busy ? null : _showMenu,
          ),
        ],
      ),
    );
  }
}

/// An extension a repo offers, with Install, Update or Installed (tap to
/// remove).
class _ApkEntryRow extends StatefulWidget {
  const _ApkEntryRow({
    super.key,
    required this.kind,
    required this.installed,
    required this.entry,
    required this.update,
    this.repoName,
  });

  final ApkSourcesKind kind;
  final bool installed;
  final AniyomiRepoEntry entry;
  final AniyomiUpdate? update;

  /// Shown in search results, where rows from every repo mix.
  final String? repoName;

  @override
  State<_ApkEntryRow> createState() => _ApkEntryRowState();
}

class _ApkEntryRowState extends State<_ApkEntryRow> with _ApkBusy {
  @override
  ApkSourcesKind get kind => widget.kind;

  Future<void> _install() {
    final l10n = context.l10n;
    final entry = widget.entry;
    return run(
      () async {
        if (!await kind.install(entry, claim: true)) {
          throw Exception(l10n.noSourceLoaded);
        }
      },
      done: l10n.installedName(entry.name),
      failed: l10n.installFailed,
    );
  }

  Future<void> _uninstall() async {
    await kind._uninstall(
      context,
      pkg: widget.entry.pkg,
      name: widget.entry.name,
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final update = widget.update;
    final installed = widget.installed;
    final onDevice = !installed && kind.onDevice.any((s) => s.pkg == entry.pkg);
    return SourceRow(
      name: entry.name,
      icon: entry.iconUrl,
      labels: [if (entry.nsfw) '18+'],
      detail: [
        _apkLangName(entry.lang),
        if (entry.version.isNotEmpty) 'v${entry.version}',
        ?widget.repoName,
        if (onDevice) kOnDeviceTag,
      ].join(' • '),
      trailing: [
        if (busy || !installed)
          SourcePillButton(
            label: context.l10n.install,
            busy: busy,
            onPressed: _install,
          )
        else if (update != null)
          SourcePillButton(
            label: context.l10n.update,
            onPressed: () => runUpdate(update),
          )
        else
          TextButton.icon(
            onPressed: _uninstall,
            style: TextButton.styleFrom(
              foregroundColor: AppColors.textSecondary,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            icon: const Icon(Icons.check_rounded, size: 18),
            label: Text(context.l10n.installed),
          ),
      ],
    );
  }
}
