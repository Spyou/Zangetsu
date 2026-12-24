import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:hive/hive.dart';

import '../../core/aniyomi/aniyomi_repo.dart';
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
import '../../core/ui/global_messenger.dart';

/// Owner and name of a repo kept on GitHub, or null.
(String, String)? _gitHubRepo(String url) {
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
String _repoName(String? url) {
  if (url == null) return globalL10n.srcOther;
  final repo = _gitHubRepo(url);
  if (repo != null) return '${repo.$1}/${repo.$2}';
  final host = Uri.tryParse(url)?.host ?? '';
  return host.isEmpty ? url : host;
}

/// The repo owner's GitHub picture.
String? repoAvatar(String? url) {
  final repo = url == null ? null : _gitHubRepo(url);
  return repo == null ? null : 'https://github.com/${repo.$1}.png?size=120';
}

/// Which languages the lists show, wherever a provider keeps that.
typedef LanguageChoice = ({
  Listenable changes,
  Set<String>? enabled,
  Future<void> Function(Set<String> langs) setEnabled,
});

/// What every added repo offers, fetched once while the screen is open.
class _Catalogs extends ChangeNotifier {
  _Catalogs(this._kind);

  final RepoSourcesKind _kind;
  final _entries = <String, List<RepoEntry>>{};
  final _pkgs = <String, Set<String>>{};
  final _langs = <String, Set<String>>{};
  final _errors = <String, String>{};
  final _loading = <String, Future<void>>{};
  bool _disposed = false;

  List<RepoEntry>? of(String url) => _entries[url];
  String? errorOf(String url) => _errors[url];
  bool get loading => _loading.isNotEmpty;

  /// Every language the loaded repos have.
  Set<String> get langs => {for (final l in _langs.values) ...l};

  /// Every one of [urls] answered, so "in none of them" can be trusted.
  bool complete(List<String> urls) => urls.every(_entries.containsKey);

  bool failed(List<String> urls) => urls.any(_errors.containsKey);

  Future<void> load(String url) => _loading[url] ??= _load(url);

  Future<void> _load(String url) async {
    _errors.remove(url);
    if (_entries[url] == null) {
      if (_kind.savedIndex(url) case final saved?) _set(url, saved);
    }
    try {
      _set(url, await _kind.fetchIndex(url));
    } catch (e) {
      _errors[url] = '$e';
    }
    _loading.remove(url);
    if (!_disposed) notifyListeners();
  }

  void _set(String url, List<RepoEntry> entries) {
    final list = [...entries]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _entries[url] = list;
    _pkgs[url] = {for (final e in list) e.pkg};
    _langs[url] = {for (final e in list) ...e.langs}..remove('');
  }

  /// The repo [pkg] came from: the one it was installed from, else the first
  /// that lists it. Null when there is none.
  String? repoOf(String pkg, List<String> urls) {
    if (_kind.originOf(pkg) case final own?) {
      return urls.contains(own)
          ? own
          : urls.where((url) => _pkgs[url]?.contains(pkg) ?? false).firstOrNull;
    }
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

/// Something a repo offers, as this screen shows it.
class RepoEntry {
  const RepoEntry({
    required this.pkg,
    required this.name,
    required this.lang,
    required this.langs,
    required this.version,
    required this.icon,
    required this.raw,
    this.code = 0,
    this.nsfw = false,
    this.type,
  });

  /// Unique across providers: it is also the key its repo is remembered by.
  final String pkg;
  final String name;

  /// As the repo writes it.
  final String lang;

  /// The [RepoSourcesKind.langKey]s of all its sources.
  final Set<String> langs;
  final String version;

  /// Where a provider numbers its versions.
  final int code;
  final bool nsfw;
  final String icon;

  /// One of [RepoSourcesKind.types], where a provider has those.
  final String? type;

  /// What the provider's own installer takes.
  final Object raw;
}

/// An installed source, as this screen shows it.
class InstalledSource {
  const InstalledSource({
    required this.sourceId,
    required this.name,
    required this.lang,
    required this.pkg,
    required this.version,
    required this.icon,
    this.versionCode = 0,
    this.nsfw = false,
    this.enabled,
    this.type,
  });

  /// The app's id for it (`ani:1`).
  final String sourceId;
  final String name;
  final String lang;
  final String pkg;
  final String version;
  final int versionCode;
  final bool nsfw;
  final String? icon;

  /// Null for a provider whose sources can't be switched off.
  final bool? enabled;

  /// One of [RepoSourcesKind.types], where a provider has those.
  final String? type;
}

/// What differs between the providers whose sources come from added repos.
abstract class RepoSourcesKind {
  String title(AppLocalizations l10n);
  String addRepo(AppLocalizations l10n);
  String noneInstalled(AppLocalizations l10n);
  String noRepos(AppLocalizations l10n);
  String searchHint(AppLocalizations l10n) => l10n.srcSearchExtensions;

  /// Its manager: tells when anything installed changes.
  Listenable get changes;

  /// The viewer's languages. Null hides the picker.
  LanguageChoice? get languages;

  /// What a source's language is filtered by. '' always shows.
  String langKey(String lang) => sourceLangBase(lang);
  String langName(String lang) {
    final key = langKey(lang);
    return key.isEmpty ? globalL10n.srcMultiLanguage : sourceLangLabel(key);
  }

  /// Before the viewer has chosen any. [offered] is what the repos have.
  Set<String> defaultLangs(Set<String> offered) => defaultSourceLangs();

  /// Hive box with the installed packages, where one can be in there without
  /// having loaded.
  String? get installedBox => null;

  /// One source per language is common here (one extension can hold sixty), so
  /// they share a row that opens, with the languages the viewer picked.
  bool get groupLanguages => false;

  /// What the active profile has.
  List<InstalledSource> get sources;

  /// Everything installed, whoever has it.
  List<InstalledSource> get onDevice;
  bool owns(String pkg);

  Future<List<RepoEntry>> fetchIndex(String url);

  bool isNewer(RepoEntry entry, InstalledSource than) =>
      entry.code > than.versionCode;

  /// False when it could not be installed. Without [claim] the active profile
  /// doesn't get it.
  Future<bool> install(RepoEntry entry, {required bool claim});
  void updated(String pkg) {}

  /// Takes [pkg] off the active profile. False when it has to stay on the
  /// device.
  Future<bool> release(String pkg);

  /// Deletes [pkg] from the device. The reason when that failed.
  Future<String?> delete(String pkg);
  Future<bool> hasSettings(InstalledSource source) async => false;

  /// A repo's own name, where it has one. Else it goes by its address.
  String? repoName(String url) => null;
  String _nameOf(String? url) =>
      (url == null ? null : repoName(url)) ?? _repoName(url);

  /// What was saved of [url]'s list last time, to show while it loads.
  List<RepoEntry>? savedIndex(String url) => null;

  /// The repo address [pkg] was installed from, where the provider saves that
  /// itself. Null leaves it to [SourceOriginStore].
  String? originOf(String pkg) => null;

  /// What kinds of sources there are, for a provider that has several. They get
  /// a row of tabs; [type] is the one picked, null for all. These are ids; show
  /// them with [typeLabel].
  List<String> get types => const [];
  final ValueNotifier<String?> type = ValueNotifier(null);

  String typeLabel(AppLocalizations l10n, String type) => type;

  bool _typed(String? t) => type.value == null || t == type.value;

  /// Names the types of some sources, unless a tab already says it.
  String? _typesOf(Iterable<String?> of) {
    final found = of.toSet();
    final names = types
        .where(found.contains)
        .map((t) => typeLabel(globalL10n, t))
        .join(', ');
    return type.value != null || names.isEmpty ? null : names;
  }

  /// Whether repos show their 18+ sources.
  bool get showsNsfw => true;

  /// Shown when any of its languages is on; '' is a source for every language.
  bool _shown(RepoEntry e, Set<String> enabled) =>
      (showsNsfw || !e.nsfw) &&
      _typed(e.type) &&
      e.langs.any((l) => l.isEmpty || enabled.contains(l));

  Future<void> setEnabled(InstalledSource source, bool enabled) async {}
  Future<void> openSettings(BuildContext context, InstalledSource source) =>
      source_actions.openSourceSettings(context, source.sourceId, source.name);

  Set<String> _enabledLangs(_Catalogs catalogs) =>
      languages?.enabled ?? defaultLangs(catalogs.langs);

  /// Installed for the active profile. The box is asked too: an extension that
  /// failed to load still has to be removable.
  Set<String> get _installed => {
    if (installedBox case final box? when Hive.isBoxOpen(box))
      for (final pkg in Hive.box<dynamic>(box).keys)
        if (owns('$pkg')) '$pkg',
    for (final s in sources) s.pkg,
  };

  /// Installed sources by the repo they came from, in the order of [urls].
  /// Sources in no repo are last, under null.
  Map<String?, List<InstalledSource>> _groups(
    _Catalogs catalogs,
    List<String> urls,
  ) {
    final shown = groupLanguages
        ? visibleInstalledSources(
            sources,
            _enabledLangs(catalogs),
            pkgOf: (s) => s.pkg,
            langOf: (s) => s.lang,
          )
        : sources;
    final byRepo = <String?, List<InstalledSource>>{};
    for (final s in shown.where((s) => _typed(s.type))) {
      (byRepo[catalogs.repoOf(s.pkg, urls)] ??= []).add(s);
    }
    return {
      for (final url in [...urls, null])
        if (byRepo[url] != null) url: byRepo[url]!,
    };
  }

  /// [sources] as rows: one each, or one for all languages of a site. An
  /// extension can also hold several sites; those stay apart by name.
  List<List<InstalledSource>> _rows(Iterable<InstalledSource> sources) {
    if (!groupLanguages) {
      return [
        for (final s in sources) [s],
      ];
    }
    final bySite = <(String, String), List<InstalledSource>>{};
    for (final s in sources) {
      (bySite[(s.pkg, s.name)] ??= []).add(s);
    }
    return bySite.values.toList();
  }

  /// Updates waiting, by package, with the repo they come from. Only for what
  /// this profile still has: updating a removed one would install it again.
  /// When two repos have one, the repo it was installed from wins. Read off the
  /// loaded repo lists, so it needs no check of its own.
  Map<String, (String, RepoEntry)> _updates(
    _Catalogs catalogs,
    List<String> urls,
  ) {
    final installed = {for (final s in sources) s.pkg: s};
    final out = <String, (String, RepoEntry)>{};
    for (final url in urls) {
      for (final e in catalogs.of(url) ?? const <RepoEntry>[]) {
        final source = installed[e.pkg];
        if (source == null || !isNewer(e, source)) continue;
        if (!out.containsKey(e.pkg) || catalogs.repoOf(e.pkg, urls) == url) {
          out[e.pkg] = (url, e);
        }
      }
    }
    return out;
  }

  Future<void> _applyUpdate(RepoEntry update) async {
    if (!await install(update, claim: false)) {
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

/// An entry of an Aniyomi or Mihon repo; both use the same list.
RepoEntry apkRepoEntry(AniyomiRepoEntry e) => RepoEntry(
  pkg: e.pkg,
  name: e.name,
  lang: e.lang,
  // An extension can say "all" while each of its sources has one language.
  langs: e.sources.isEmpty
      ? {sourceLangBase(e.lang)}
      : {for (final s in e.sources) sourceLangBase(s.lang)},
  version: e.version,
  code: e.code,
  nsfw: e.nsfw,
  icon: e.iconUrl,
  raw: e,
);

LanguageChoice? apkLanguages(LangPrefs? prefs) => prefs == null
    ? null
    : (changes: prefs, enabled: prefs.enabled, setEnabled: prefs.setEnabled);

// ---------------------------------------------------------------------------
// Main screen: repos, and search across all of them
// ---------------------------------------------------------------------------

/// The phone screen of a provider whose sources come from added repos (Aniyomi,
/// Mihon, novels). Same shape as the CloudStream screen: repos first, then
/// one repo's sources.
class RepoSourcesView extends StatefulWidget {
  const RepoSourcesView({
    super.key,
    required this.kind,
    required this.repoUrls,
    required this.onAddRepo,
    required this.onRemoveRepo,
    this.openToRepos = false,
  });

  final RepoSourcesKind kind;
  final List<String> repoUrls;
  final VoidCallback onAddRepo;
  final void Function(String url) onRemoveRepo;
  final bool openToRepos;

  @override
  State<RepoSourcesView> createState() => _RepoSourcesViewState();
}

class _RepoSourcesViewState extends State<RepoSourcesView>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(
    length: 3,
    vsync: this,
    initialIndex: widget.openToRepos ? 1 : 0,
  );
  RepoSourcesKind get _kind => widget.kind;
  late final _catalogs = _Catalogs(_kind);
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    widget.repoUrls.forEach(_catalogs.load);
  }

  @override
  void didUpdateWidget(RepoSourcesView old) {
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
          child: _RepoPage(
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
        _kind.type,
        _catalogs,
        ?_kind.languages?.changes,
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
                  child: _LanguageAction(
                    kind: _kind,
                    catalogs: _catalogs,
                    repoUrls: widget.repoUrls,
                  ),
                ),
              ),
              bottom: sourcesTabBar(
                [
                  context.l10n.installed,
                  context.l10n.repositories,
                  context.l10n.srcUpdates,
                ],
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
              if (_kind.types.isNotEmpty)
                _TypeTabs(
                  types: _kind.types,
                  label: (t) => _kind.typeLabel(context.l10n, t),
                  selected: _kind.type,
                ),
              SourcesTabReveal(
                controller: _tabs,
                tabs: const {0, 1},
                slide: true,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: SourcesSearchField(
                    controller: _searchCtrl,
                    onChanged: (q) => setState(() => _query = q),
                    hint: _kind.searchHint(context.l10n),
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
  Widget _installed(Map<String, (String, RepoEntry)> updates, String query) {
    final groups = _kind._groups(_catalogs, widget.repoUrls);
    if (groups.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        message: switch (_kind.type.value) {
          final type? when _kind.sources.isNotEmpty =>
            context.l10n.srcNoTypeInstalled(_typeInText(type)),
          _ => _kind.noneInstalled(context.l10n),
        },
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
          message: context.l10n.srcNoInstalledMatch(query),
        );
      }
      return ListView.builder(
        padding: _padding,
        itemCount: rows.length,
        itemBuilder: (_, i) => _installedRow(
          _kind,
          rows[i].$2,
          updates: updates,
          obsolete: _catalogs.isObsolete(rows[i].$2.first.pkg, widget.repoUrls),
          repoName: groups.length > 1 ? _kind._nameOf(rows[i].$1) : null,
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
            _RepoRow(
              name: _kind._nameOf(g.key),
              url: g.key,
              detail: [
                ?_kind._typesOf(g.value.map((s) => s.type)),
                switch (_kind._rows(g.value).length) {
                  1 => context.l10n.srcOneSource,
                  final n => context.l10n.sourcesCount(n),
                },
                for (final s in g.value)
                  if (s.sourceId == activeId) s.name,
              ].join(' • '),
              updates: updates.values
                  .where((u) => u.$1 == g.key && _kind._typed(u.$2.type))
                  .length,
              onTap: () => _open(g.key, catalog: false),
            ),
        ],
      ),
    );
  }

  /// English writes a type in lower case inside a sentence.
  String _typeInText(String type) {
    final l10n = context.l10n;
    final label = _kind.typeLabel(l10n, type);
    return l10n.localeName == 'en' ? label.toLowerCase() : label;
  }

  /// Every added repo. Tapping one shows what it offers.
  Widget _repos(Map<String, (String, RepoEntry)> updates, String query) {
    final urls = widget.repoUrls;
    if (urls.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        message: _kind.noRepos(context.l10n),
      );
    }
    if (query.isEmpty) {
      final installed = _kind._installed;
      final urls = [
        for (final url in widget.repoUrls)
          if (_kind.type.value == null ||
              _catalogs.errorOf(url) != null ||
              (_catalogs.of(url)?.any((e) => _kind._typed(e.type)) ?? false))
            url,
      ];
      if (urls.isEmpty) {
        return _catalogs.loading
            ? Center(child: CircularProgressIndicator(color: AppColors.accent))
            : EmptyState(
                icon: Icons.extension_outlined,
                message: context.l10n.srcNoTypeRepos(
                  _typeInText(_kind.type.value ?? ''),
                ),
              );
      }
      return ListView.builder(
        padding: _padding,
        itemCount: urls.length,
        itemBuilder: (context, i) {
          final url = urls[i];
          final list = _catalogs
              .of(url)
              ?.where((e) => _kind._typed(e.type))
              .toList();
          return _RepoRow(
            name: _kind._nameOf(url),
            url: url,
            detail: list != null
                ? [
                    ?_kind._typesOf(list.map((e) => e.type)),
                    context.l10n.srcInstalledOf(
                      list.where((e) => installed.contains(e.pkg)).length,
                      list.length,
                    ),
                  ].join(' • ')
                : _catalogs.errorOf(url) != null
                ? context.l10n.failedToLoad
                : context.l10n.loading,
            updates: updates.values
                .where((u) => u.$1 == url && _kind._typed(u.$2.type))
                .length,
            onTap: () => _open(url, catalog: true),
          );
        },
      );
    }
    final enabled = _kind._enabledLangs(_catalogs);
    final installed = _kind._installed;
    final rows = [
      for (final url in urls)
        for (final e in _catalogs.of(url) ?? const <RepoEntry>[])
          if (_kind._shown(e, enabled) &&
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
      itemBuilder: (_, i) => _EntryRow(
        kind: _kind,
        installed: installed.contains(rows[i].$2.pkg),
        key: ValueKey('${rows[i].$1}|${rows[i].$2.pkg}'),
        entry: rows[i].$2,
        update: updates[rows[i].$2.pkg]?.$2,
        repoName: _kind._nameOf(rows[i].$1),
      ),
    );
  }

  Widget _updatesTab(Map<String, (String, RepoEntry)> updates) {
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
          if (_kind._typed(u.type))
            SourceUpdateItem(
              id: u.pkg,
              name: u.name,
              detail: 'v${versions[u.pkg] ?? ''} → v${u.version}',
              group: _kind._nameOf(url),
              icon: u.icon,
              apply: () => _kind._applyUpdate(u),
            ),
      ],
    );
  }
}

/// All, then one tab per type of source.
class _TypeTabs extends StatefulWidget {
  const _TypeTabs({
    required this.types,
    required this.label,
    required this.selected,
  });

  final List<String> types;
  final String Function(String type) label;
  final ValueNotifier<String?> selected;

  @override
  State<_TypeTabs> createState() => _TypeTabsState();
}

class _TypeTabsState extends State<_TypeTabs>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(
    length: widget.types.length + 1,
    vsync: this,
    initialIndex: _index,
  );

  // -1 + 1 for null, which is All.
  int get _index => widget.types.indexOf(widget.selected.value ?? '') + 1;

  @override
  void initState() {
    super.initState();
    widget.selected.addListener(_follow);
  }

  void _follow() => _tabs.animateTo(_index);

  @override
  void dispose() {
    widget.selected.removeListener(_follow);
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
    padding: const EdgeInsets.all(4),
    decoration: ShapeDecoration(
      color: AppColors.surface,
      shape: const StadiumBorder(),
    ),
    child: TabBar(
      controller: _tabs,
      onTap: (i) => widget.selected.value = i == 0 ? null : widget.types[i - 1],
      dividerHeight: 0,
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      indicatorSize: TabBarIndicatorSize.tab,
      indicator: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: const StadiumBorder(),
      ),
      splashBorderRadius: BorderRadius.circular(18),
      labelColor: AppColors.accent,
      unselectedLabelColor: AppColors.textSecondary,
      labelStyle: AppText.body.copyWith(fontWeight: FontWeight.w600),
      tabs: [
        for (final t in [context.l10n.all, ...widget.types.map(widget.label)])
          Tab(
            height: 36,
            child: FittedBox(fit: BoxFit.scaleDown, child: Text(t)),
          ),
      ],
    ),
  );
}

class _RepoRow extends StatelessWidget {
  const _RepoRow({
    required this.name,
    required this.url,
    required this.detail,
    required this.updates,
    required this.onTap,
  });

  final String name;
  final String? url;
  final String detail;
  final int updates;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SourceRow(
    name: name,
    detail: detail,
    icon: repoAvatar(url),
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
class _LanguageAction extends StatelessWidget {
  const _LanguageAction({
    required this.kind,
    required this.catalogs,
    required this.repoUrls,
  });

  final RepoSourcesKind kind;
  final _Catalogs catalogs;
  final List<String> repoUrls;

  @override
  Widget build(BuildContext context) {
    final choice = kind.languages;
    if (choice == null) return const SizedBox.shrink();
    return FloatingGlassClusterAction(
      icon: Icons.language_rounded,
      tooltip: context.l10n.languages,
      onPressed: () => _show(context, choice),
    );
  }

  void _show(BuildContext context, LanguageChoice choice) {
    final counts = <String, int>{};
    void count(Iterable<String> langs) {
      for (final l in langs) {
        if (l.isNotEmpty) counts[l] = (counts[l] ?? 0) + 1;
      }
    }

    for (final url in repoUrls) {
      for (final e in catalogs.of(url) ?? const <RepoEntry>[]) {
        count(e.langs);
      }
    }
    // The choice also applies to the source picker, so a language only your
    // installed sources have needs a row too.
    final installed = {for (final s in kind.sources) kind.langKey(s.lang)};
    count(installed.where((l) => !counts.containsKey(l)).toList());
    showSourceLanguages(
      context,
      listenable: choice.changes,
      counts: counts,
      label: kind.langName,
      isOn: (code) => kind._enabledLangs(catalogs).contains(code),
      onChanged: (code, on) {
        final langs = {...kind._enabledLangs(catalogs)};
        choice.setEnabled(on ? (langs..add(code)) : (langs..remove(code)));
      },
      onShowAll: () =>
          choice.setEnabled({...kind._enabledLangs(catalogs), ...counts.keys}),
    );
  }
}

// ---------------------------------------------------------------------------
// One repo
// ---------------------------------------------------------------------------

/// A single repo's page: what you installed from it, or with [catalog] all it
/// offers. [url] null is the group of sources no added repo lists.
class _RepoPage extends StatefulWidget {
  const _RepoPage({
    required this.kind,
    required this.url,
    required this.catalog,
    required this.repoUrls,
    required this.catalogs,
    required this.onRemove,
  });

  final RepoSourcesKind kind;
  final String? url;
  final bool catalog;
  final List<String> repoUrls;
  final _Catalogs catalogs;
  final void Function(String url) onRemove;

  @override
  State<_RepoPage> createState() => _RepoPageState();
}

class _RepoPageState extends State<_RepoPage> {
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

  Future<void> _updateAll(List<RepoEntry> updates) async {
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

  void _showMenu(String url, List<RepoEntry> updates) => showSourceMenu(
    context,
    name: widget.kind._nameOf(url),
    detail: Uri.tryParse(url)?.host ?? url,
    icon: repoAvatar(url),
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
        widget.kind.type,
        widget.catalogs,
        ?widget.kind.languages?.changes,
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
              title: Text(widget.kind._nameOf(url), style: AppText.barTitle),
              actions: [
                if (widget.catalog)
                  _LanguageAction(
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
                    hint: widget.kind.searchHint(context.l10n),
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

  Widget _installed(Map<String, (String, RepoEntry)> updates) {
    final rows = widget.kind._rows(
      (widget.kind._groups(widget.catalogs, widget.repoUrls)[widget.url] ??
              const [])
          .where((s) => sourceSearchMatches(_query, s.name, s.lang)),
    );
    if (rows.isEmpty) {
      return _empty(
        _query.isEmpty
            ? widget.kind.noneInstalled(context.l10n)
            : context.l10n.srcNoInstalledMatch(_query),
      );
    }
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, i) => _installedRow(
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

  Widget _catalog(String url, Map<String, (String, RepoEntry)> updates) {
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
    final enabled = widget.kind._enabledLangs(widget.catalogs);
    final installed = widget.kind._installed;
    final rows = [
      for (final e in all)
        if (widget.kind._shown(e, enabled) &&
            sourceSearchMatches(_query, e.name, e.lang))
          e,
    ];
    if (rows.isEmpty) return _empty(context.l10n.noResults);
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, i) => _EntryRow(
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
mixin _Busy<T extends StatefulWidget> on State<T> {
  RepoSourcesKind get kind;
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

  Future<void> runUpdate(RepoEntry update) {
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
Widget _installedRow(
  RepoSourcesKind kind,
  List<InstalledSource> sources, {
  required Map<String, (String, RepoEntry)> updates,
  required bool obsolete,
  String? repoName,
}) {
  final update = updates[sources.first.pkg]?.$2;
  return sources.length == 1
      ? _SourceRow(
          key: ValueKey(sources.first.sourceId),
          kind: kind,
          source: sources.first,
          update: update,
          obsolete: obsolete,
          repoName: repoName,
        )
      : _LanguagesRow(
          key: ValueKey((sources.first.pkg, sources.first.name)),
          kind: kind,
          sources: sources,
          update: update,
          obsolete: obsolete,
          repoName: repoName,
        );
}

/// An extension with a source per language. Opens to show them.
class _LanguagesRow extends StatefulWidget {
  const _LanguagesRow({
    super.key,
    required this.kind,
    required this.sources,
    required this.update,
    required this.obsolete,
    this.repoName,
  });

  final RepoSourcesKind kind;
  final List<InstalledSource> sources;
  final RepoEntry? update;
  final bool obsolete;
  final String? repoName;

  @override
  State<_LanguagesRow> createState() => _LanguagesRowState();
}

class _LanguagesRowState extends State<_LanguagesRow> with _Busy {
  bool _open = false;

  @override
  RepoSourcesKind get kind => widget.kind;

  @override
  Widget build(BuildContext context) {
    final first = widget.sources.first;
    final update = widget.update;
    final sources = [...widget.sources]
      ..sort((a, b) => kind.langName(a.lang).compareTo(kind.langName(b.lang)));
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
            icon: first.icon,
            labels: [
              if (widget.obsolete) context.l10n.srcObsolete,
              if (first.nsfw) '18+',
            ],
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
                        _SourceRow(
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

/// An installed source. Tapping it makes it the active one.
class _SourceRow extends StatefulWidget {
  const _SourceRow({
    super.key,
    required this.kind,
    required this.source,
    required this.update,
    required this.obsolete,
    this.repoName,
    this.language = false,
  });

  final RepoSourcesKind kind;
  final InstalledSource source;

  /// Under its extension's row, where only the language tells it apart.
  final bool language;
  final RepoEntry? update;
  final bool obsolete;
  final String? repoName;

  @override
  State<_SourceRow> createState() => _SourceRowState();
}

class _SourceRowState extends State<_SourceRow> with _Busy {
  bool _hasSettings = false;

  @override
  RepoSourcesKind get kind => widget.kind;

  @override
  void initState() {
    super.initState();
    _checkSettings();
  }

  Future<void> _checkSettings() async {
    final has = await kind.hasSettings(widget.source);
    if (mounted) setState(() => _hasSettings = has);
  }

  String get _detail {
    final source = widget.source;
    // The code tells variants of a language apart.
    if (widget.language) return source.lang;
    return [
      kind.langName(source.lang),
      if (source.version.isNotEmpty) 'v${source.version}',
      // Results mix repos, and so types.
      if (widget.repoName != null) ?kind._typesOf([source.type]),
      ?widget.repoName,
    ].where((part) => part.isNotEmpty).join(' • ');
  }

  void _showMenu() {
    final source = widget.source;
    // One extension can hold several sources, and they are removed together.
    final together = kind.sources.where((s) => s.pkg == source.pkg).length;
    showSourceMenu(
      context,
      name: source.name,
      detail: _detail,
      icon: source.icon,
      items: [
        // An update takes the switch's place in the row.
        if (source.enabled case final on? when widget.update != null)
          SourceMenuItem(
            icon: Icons.power_settings_new_rounded,
            label: on ? context.l10n.turnOff : context.l10n.srcTurnOn,
            onTap: () => kind.setEnabled(source, !on),
          ),
        if (_hasSettings)
          SourceMenuItem(
            icon: Icons.tune_rounded,
            label: context.l10n.sourceSettings,
            onTap: () => kind.openSettings(context, source),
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
              ? context.l10n.srcUninstallTogether(together)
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
        name: widget.language ? kind.langName(source.lang) : source.name,
        detail: _detail,
        icon: source.icon,
        logoSize: widget.language ? 32 : 42,
        labels: [
          if (widget.obsolete) context.l10n.srcObsolete,
          if (source.nsfw && !widget.language) '18+',
        ],
        active: source.sourceId == activeId && source.enabled != false,
        dimmed: source.enabled == false,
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
            )
          else if (source.enabled case final on?)
            Switch.adaptive(
              value: on,
              activeThumbColor: AppColors.accent,
              onChanged: (v) => kind.setEnabled(source, v),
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
class _EntryRow extends StatefulWidget {
  const _EntryRow({
    super.key,
    required this.kind,
    required this.installed,
    required this.entry,
    required this.update,
    this.repoName,
  });

  final RepoSourcesKind kind;
  final bool installed;
  final RepoEntry entry;
  final RepoEntry? update;

  /// Shown in search results, where rows from every repo mix.
  final String? repoName;

  @override
  State<_EntryRow> createState() => _EntryRowState();
}

class _EntryRowState extends State<_EntryRow> with _Busy {
  @override
  RepoSourcesKind get kind => widget.kind;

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
      icon: entry.icon,
      labels: [if (entry.nsfw) '18+'],
      detail: [
        kind.langName(entry.lang),
        if (entry.version.isNotEmpty) 'v${entry.version}',
        if (widget.repoName != null) ?kind._typesOf([entry.type]),
        ?widget.repoName,
        if (onDevice) context.l10n.srcOnDevice,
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
