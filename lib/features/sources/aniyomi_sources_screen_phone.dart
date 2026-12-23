// Aniyomi sources — phone UI. Same shape as the CloudStream screen: repos
// first, then one repo's sources.
part of 'aniyomi_sources_screen.dart';

AniyomiManager get _aniManager => sl<AniyomiManager>();

Set<String> _aniEnabledLangs() =>
    (sl.isRegistered<AnimeLangPrefs>() ? sl<AnimeLangPrefs>().enabled : null) ??
    defaultSourceLangs();

/// The languages an extension offers. A multi-language one lists them on its
/// sources, not on itself.
Set<String> _aniLangsOf(AniyomiRepoEntry e) => e.sources.isEmpty
    ? {sourceLangBase(e.lang)}
    : {for (final s in e.sources) sourceLangBase(s.lang)};

/// Shown when any of its languages is on; '' is a source for every language.
bool _aniLangShown(AniyomiRepoEntry e, Set<String> enabled) =>
    _aniLangsOf(e).any((l) => l.isEmpty || enabled.contains(l));

String _aniLangName(String lang) {
  final base = sourceLangBase(lang);
  return base.isEmpty ? 'Multi-language' : sourceLangLabel(base);
}

/// Owner and name of a repo kept on GitHub, or null.
(String, String)? _aniGitHubRepo(String url) {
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
String _aniRepoName(String? url) {
  if (url == null) return 'Other';
  final repo = _aniGitHubRepo(url);
  if (repo != null) return '${repo.$1}/${repo.$2}';
  final host = Uri.tryParse(url)?.host ?? '';
  return host.isEmpty ? url : host;
}

String? _aniRepoAvatar(String? url) {
  final repo = url == null ? null : _aniGitHubRepo(url);
  return repo == null ? null : 'https://github.com/${repo.$1}.png?size=120';
}

/// What every added repo offers, fetched once while the screen is open.
class _AniCatalogs extends ChangeNotifier {
  _AniCatalogs(this._fetch);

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

/// Installed sources by the repo they came from, in the order of [urls].
/// Sources in no repo are last, under null.
Map<String?, List<AniyomiProvider>> _aniGroups(
  _AniCatalogs catalogs,
  List<String> urls,
) {
  final byRepo = <String?, List<AniyomiProvider>>{};
  for (final s in _aniManager.all.whereType<AniyomiProvider>()) {
    (byRepo[catalogs.repoOf(s.info.pkg, urls)] ??= []).add(s);
  }
  return {
    for (final url in [...urls, null])
      if (byRepo[url] != null) url: byRepo[url]!,
  };
}

/// Updates waiting, by package, with the repo they come from. Only for what
/// this profile still has: updating a removed one would install it again. When
/// two repos have one, the repo it was installed from wins. Read off the loaded
/// repo lists, so it needs no check of its own.
Map<String, (String, AniyomiUpdate)> _aniUpdates(
  _AniCatalogs catalogs,
  List<String> urls,
) {
  final codes = _aniManager.installedCodes;
  final out = <String, (String, AniyomiUpdate)>{};
  for (final url in urls) {
    for (final e in catalogs.of(url) ?? const <AniyomiRepoEntry>[]) {
      final code = codes[e.pkg];
      if (code == null || code >= e.code || !_aniManager.owns(e.pkg)) continue;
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

Future<void> _applyAniUpdate(AniyomiUpdate update) async {
  // Returns an empty list instead of throwing, which must not count as done.
  final done = await AniyomiExtensionService().installFromRepo(
    update.entry,
    manager: _aniManager,
    claim: false,
  );
  if (done.isEmpty) throw Exception('the new version could not be installed');
  _aniManager.clearUpdatesForPkg(update.pkg);
}

/// Asks, then takes the extension off this profile, and off the device when no
/// other profile has it.
Future<void> _uninstallAni(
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
  if (ok != true) return;
  if (!await _aniManager.releaseExtension(pkg)) return;
  const boxName = AniyomiExtensionService.installedBoxName;
  if (Hive.isBoxOpen(boxName)) {
    final box = Hive.box<dynamic>(boxName);
    final apkPath = box.get(pkg) as String?;
    if (apkPath != null) {
      try {
        await File(apkPath).delete();
      } catch (_) {}
    }
    await box.delete(pkg);
  }
  _aniManager.removeWhere((p) => p is AniyomiProvider && p.info.pkg == pkg);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(l10n.uninstalledName(name))));
}

// ---------------------------------------------------------------------------
// Main screen: repos, and search across all of them
// ---------------------------------------------------------------------------

class _AniScreenPhoneView extends StatefulWidget {
  const _AniScreenPhoneView({
    required this.repoUrls,
    required this.fetchIndex,
    required this.onAddRepo,
    required this.onRemoveRepo,
  });

  final List<String> repoUrls;
  final Future<List<AniyomiRepoEntry>> Function(String url) fetchIndex;
  final VoidCallback onAddRepo;
  final void Function(String url) onRemoveRepo;

  @override
  State<_AniScreenPhoneView> createState() => _AniScreenPhoneViewState();
}

class _AniScreenPhoneViewState extends State<_AniScreenPhoneView>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, vsync: this);
  late final _catalogs = _AniCatalogs(widget.fetchIndex);
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    widget.repoUrls.forEach(_catalogs.load);
  }

  @override
  void didUpdateWidget(_AniScreenPhoneView old) {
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
          child: _AniRepoPage(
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
        _aniManager,
        _catalogs,
        if (sl.isRegistered<AnimeLangPrefs>()) sl<AnimeLangPrefs>(),
      ]),
      builder: (context, _) {
        final updates = _aniUpdates(_catalogs, widget.repoUrls);
        final query = _query.trim();
        return Scaffold(
          backgroundColor: AppColors.bg,
          appBar: floatingGlassPageAppBar(
            AppBar(
              title: sourcesTabTitle(
                context.l10n.aniyomi,
                action: SourcesTabReveal(
                  controller: _tabs,
                  tabs: const {1},
                  child: _AniLanguageAction(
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
                    label: context.l10n.addAniyomiRepo,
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
    final groups = _aniGroups(_catalogs, widget.repoUrls);
    if (groups.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        message: context.l10n.noAniyomiSourcesInstalled,
      );
    }
    // Repos still loading may yet claim what is in none so far.
    final sorting = groups.containsKey(null) && _catalogs.loading;
    if (query.isNotEmpty || (groups.length == 1 && !sorting)) {
      final rows = [
        for (final g in groups.entries)
          for (final s in g.value)
            if (sourceSearchMatches(query, s.displayName, s.info.lang))
              (g.key, s),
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
        itemBuilder: (_, i) => _AniSourceRow(
          key: ValueKey(rows[i].$2.sourceId),
          source: rows[i].$2,
          update: updates[rows[i].$2.info.pkg]?.$2,
          obsolete: _catalogs.isObsolete(rows[i].$2.info.pkg, widget.repoUrls),
          repoName: groups.length > 1 ? _aniRepoName(rows[i].$1) : null,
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
            _AniRepoRow(
              url: g.key,
              detail: [
                g.value.length == 1
                    ? '1 source'
                    : context.l10n.sourcesCount(g.value.length),
                for (final s in g.value)
                  if (s.sourceId == activeId) s.displayName,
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
        message: context.l10n.noAniyomiReposAddedYetNTapAddAniyomiRepoToAddOne,
      );
    }
    if (query.isEmpty) {
      return ListView.builder(
        padding: _padding,
        itemCount: urls.length,
        itemBuilder: (context, i) {
          final url = urls[i];
          final list = _catalogs.of(url);
          return _AniRepoRow(
            url: url,
            detail: list != null
                ? '${list.where((e) => _aniInstalled(e.pkg)).length} of '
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
    final enabled = _aniEnabledLangs();
    final rows = [
      for (final url in urls)
        for (final e in _catalogs.of(url) ?? const <AniyomiRepoEntry>[])
          if (_aniLangShown(e, enabled) &&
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
      itemBuilder: (_, i) => _AniEntryRow(
        key: ValueKey('${rows[i].$1}|${rows[i].$2.pkg}'),
        entry: rows[i].$2,
        update: updates[rows[i].$2.pkg]?.$2,
        repoName: _aniRepoName(rows[i].$1),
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
    final versions = {
      for (final p in _aniManager.all.whereType<AniyomiProvider>())
        p.info.pkg: p.info.version,
    };
    return SourceUpdatesTab(
      flat: true,
      items: [
        for (final (url, u) in updates.values)
          SourceUpdateItem(
            id: u.pkg,
            name: u.name,
            detail: 'v${versions[u.pkg] ?? ''} → v${u.availableVersion}',
            group: _aniRepoName(url),
            icon: u.entry.iconUrl,
            apply: () => _applyAniUpdate(u),
          ),
      ],
    );
  }
}

class _AniRepoRow extends StatelessWidget {
  const _AniRepoRow({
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
    name: _aniRepoName(url),
    detail: detail,
    icon: _aniRepoAvatar(url),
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
class _AniLanguageAction extends StatelessWidget {
  const _AniLanguageAction({required this.catalogs, required this.repoUrls});

  final _AniCatalogs catalogs;
  final List<String> repoUrls;

  @override
  Widget build(BuildContext context) {
    if (!sl.isRegistered<AnimeLangPrefs>()) return const SizedBox.shrink();
    return FloatingGlassClusterAction(
      icon: Icons.language_rounded,
      tooltip: context.l10n.languages,
      onPressed: () => _show(context),
    );
  }

  void _show(BuildContext context) {
    final prefs = sl<AnimeLangPrefs>();
    final counts = <String, int>{};
    void count(Iterable<String> langs) {
      for (final l in langs) {
        if (l.isNotEmpty) counts[l] = (counts[l] ?? 0) + 1;
      }
    }

    for (final url in repoUrls) {
      for (final e in catalogs.of(url) ?? const <AniyomiRepoEntry>[]) {
        count(_aniLangsOf(e));
      }
    }
    // The choice also applies to the source picker, so a language only your
    // installed sources have needs a row too.
    final installed = presentLangCodes(
      _aniManager.all.whereType<AniyomiProvider>(),
      (p) => p.info.lang,
    );
    count(installed.where((l) => !counts.containsKey(l)).toList());
    showSourceLanguages(
      context,
      listenable: prefs,
      counts: counts,
      label: _aniLangName,
      isOn: (code) => _aniEnabledLangs().contains(code),
      onChanged: (code, on) {
        final langs = {..._aniEnabledLangs()};
        prefs.setEnabled(on ? (langs..add(code)) : (langs..remove(code)));
      },
      onShowAll: () =>
          prefs.setEnabled({..._aniEnabledLangs(), ...counts.keys}),
    );
  }
}

// ---------------------------------------------------------------------------
// One repo
// ---------------------------------------------------------------------------

/// A single repo's page: what you installed from it, or with [catalog] all it
/// offers. [url] null is the group of sources no added repo lists.
class _AniRepoPage extends StatefulWidget {
  const _AniRepoPage({
    required this.url,
    required this.catalog,
    required this.repoUrls,
    required this.catalogs,
    required this.onRemove,
  });

  final String? url;
  final bool catalog;
  final List<String> repoUrls;
  final _AniCatalogs catalogs;
  final void Function(String url) onRemove;

  @override
  State<_AniRepoPage> createState() => _AniRepoPageState();
}

class _AniRepoPageState extends State<_AniRepoPage> {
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
    final n = _aniUpdates(
      widget.catalogs,
      widget.repoUrls,
    ).values.where((u) => u.$1 == url).length;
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
        await _applyAniUpdate(u);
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
    name: _aniRepoName(url),
    detail: Uri.tryParse(url)?.host ?? url,
    icon: _aniRepoAvatar(url),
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
        _aniManager,
        widget.catalogs,
        if (sl.isRegistered<AnimeLangPrefs>()) sl<AnimeLangPrefs>(),
      ]),
      builder: (context, _) {
        final updates = _aniUpdates(widget.catalogs, widget.repoUrls);
        final here = [
          for (final (from, u) in updates.values)
            if (from == url) u,
        ];
        return Scaffold(
          backgroundColor: AppColors.bg,
          appBar: floatingGlassPageAppBar(
            AppBar(
              title: Text(_aniRepoName(url), style: AppText.barTitle),
              actions: [
                if (widget.catalog)
                  _AniLanguageAction(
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
    final sources = [
      for (final s
          in _aniGroups(widget.catalogs, widget.repoUrls)[widget.url] ??
              const <AniyomiProvider>[])
        if (sourceSearchMatches(_query, s.displayName, s.info.lang)) s,
    ];
    if (sources.isEmpty) {
      return _empty(
        _query.isEmpty
            ? context.l10n.noAniyomiSourcesInstalled
            : 'No installed sources match "$_query".',
      );
    }
    return SliverList.builder(
      itemCount: sources.length,
      itemBuilder: (_, i) => _AniSourceRow(
        key: ValueKey(sources[i].sourceId),
        source: sources[i],
        update: updates[sources[i].info.pkg]?.$2,
        obsolete: widget.catalogs.isObsolete(
          sources[i].info.pkg,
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
    final enabled = _aniEnabledLangs();
    final rows = [
      for (final e in all)
        if (_aniLangShown(e, enabled) &&
            sourceSearchMatches(_query, e.name, e.lang))
          e,
    ];
    if (rows.isEmpty) return _empty(context.l10n.noResults);
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, i) => _AniEntryRow(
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

/// Installed for the active profile. Reads the box, not the manager: an
/// extension that failed to load still has to be removable.
bool _aniInstalled(String pkg) {
  const boxName = AniyomiExtensionService.installedBoxName;
  return Hive.isBoxOpen(boxName) &&
      Hive.box<dynamic>(boxName).containsKey(pkg) &&
      _aniManager.owns(pkg);
}

/// Shared by both rows: runs one install or update with a spinner and says how
/// it went.
mixin _AniBusy<T extends StatefulWidget> on State<T> {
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
      () => _applyAniUpdate(update),
      done: l10n.updatedName(update.name),
      failed: l10n.updateFailed,
    );
  }
}

/// An installed source. Tapping it makes it the active one. There is no switch:
/// Aniyomi sources are always on.
class _AniSourceRow extends StatefulWidget {
  const _AniSourceRow({
    super.key,
    required this.source,
    required this.update,
    required this.obsolete,
    this.repoName,
  });

  final AniyomiProvider source;
  final AniyomiUpdate? update;
  final bool obsolete;
  final String? repoName;

  @override
  State<_AniSourceRow> createState() => _AniSourceRowState();
}

class _AniSourceRowState extends State<_AniSourceRow> with _AniBusy {
  bool _hasSettings = false;

  AniyomiSourceInfo get _info => widget.source.info;

  @override
  void initState() {
    super.initState();
    _checkSettings();
  }

  Future<void> _checkSettings() async {
    final has = await AniyomiExtensionService().hasSourceSettings(_info.id);
    if (mounted) setState(() => _hasSettings = has);
  }

  String get _detail => [
    _aniLangName(_info.lang),
    if (_info.version.isNotEmpty) 'v${_info.version}',
    ?widget.repoName,
  ].join(' • ');

  void _showMenu() {
    final source = widget.source;
    // One extension can hold several sources, and they are removed together.
    final together = _aniManager.all
        .whereType<AniyomiProvider>()
        .where((p) => p.info.pkg == _info.pkg)
        .length;
    showSourceMenu(
      context,
      name: source.displayName,
      detail: _detail,
      icon: SourceIconStore.urlFor(_info.pkg),
      items: [
        if (_hasSettings)
          SourceMenuItem(
            icon: Icons.tune_rounded,
            label: context.l10n.sourceSettings,
            onTap: () => source_actions.openSourceSettings(
              context,
              source.sourceId,
              _info.name,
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
              _uninstallAni(context, pkg: _info.pkg, name: source.displayName),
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
        name: source.displayName,
        detail: _detail,
        icon: SourceIconStore.urlFor(_info.pkg),
        labels: [if (widget.obsolete) 'Obsolete', if (_info.nsfw) '18+'],
        active: source.sourceId == activeId,
        onTap: () {
          context.read<ActiveSourceCubit>().setSource(source.sourceId);
          ScaffoldMessenger.of(context)
            ..clearSnackBars()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  context.l10n.activeSourceColon(source.displayName),
                ),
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
class _AniEntryRow extends StatefulWidget {
  const _AniEntryRow({
    super.key,
    required this.entry,
    required this.update,
    this.repoName,
  });

  final AniyomiRepoEntry entry;
  final AniyomiUpdate? update;

  /// Shown in search results, where rows from every repo mix.
  final String? repoName;

  @override
  State<_AniEntryRow> createState() => _AniEntryRowState();
}

class _AniEntryRowState extends State<_AniEntryRow> with _AniBusy {
  Future<void> _install() {
    final l10n = context.l10n;
    final entry = widget.entry;
    return run(
      () async {
        // Returns an empty list instead of throwing.
        final providers = await AniyomiExtensionService().installFromRepo(
          entry,
          manager: _aniManager,
        );
        if (providers.isEmpty) throw Exception(l10n.noSourceLoaded);
      },
      done: l10n.installedName(entry.name),
      failed: l10n.installFailed,
    );
  }

  Future<void> _uninstall() async {
    await _uninstallAni(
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
    final installed = _aniInstalled(entry.pkg);
    final onDevice =
        !installed &&
        _aniManager.allInstalled.whereType<AniyomiProvider>().any(
          (p) => p.info.pkg == entry.pkg,
        );
    return SourceRow(
      name: entry.name,
      icon: entry.iconUrl,
      labels: [if (entry.nsfw) '18+'],
      detail: [
        _aniLangName(entry.lang),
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
