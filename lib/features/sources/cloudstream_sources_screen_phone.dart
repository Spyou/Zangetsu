// CloudStream sources — phone UI.
//
// Repos come first; tapping one opens a page with only that repo's sources, so
// nothing is one long scroll through every repo.
part of 'cloudstream_sources_screen.dart';

/// Categories offered as filter chips, and the plugin types behind each. Repos
/// spell a few of them differently. Any other type counts as [_csOthers].
const _csCategories = <String, Set<String>>{
  'Movies': {'Movie', 'Movies'},
  'Series': {'TvSeries'},
  'Anime': {'Anime', 'AnimeMovie', 'OVA'},
  'Cartoon': {'Cartoon'},
  'Asian drama': {'AsianDrama'},
  'Live TV': {'Live'},
  'Documentary': {'Documentary'},
  'Torrent': {'Torrent'},
  _csAdult: {'NSFW'},
  _csOthers: {},
};

const _csAdult = '18+';
const _csOthers = 'Others';

final _csKnownTypes = {for (final types in _csCategories.values) ...types};

/// A plugin's types. One repo writes several in a single string
/// ("Movie,Anime").
Set<String> _csTypesOf(CsPluginMeta p) => {
  for (final t in p.tvTypes)
    for (final one in t.split(','))
      if (one.trim().isNotEmpty) one.trim(),
};

/// The categories a plugin belongs to.
List<String> _csCategoriesOf(CsPluginMeta p) {
  final types = _csTypesOf(p);
  return [
    for (final c in _csCategories.entries)
      if (c.key == _csOthers
          ? !_csKnownTypes.containsAll(types)
          : c.value.any(types.contains))
        c.key,
  ];
}

/// "mx" is CloudStream's own code for Latin American Spanish.
String _csLangName(String? lang) {
  final base = sourceLangBase(lang ?? '');
  if (base == 'mx') return 'Latin Spanish';
  return base.isEmpty ? '' : sourceLangLabel(base);
}

Set<String> _csHiddenLangs() => sl.isRegistered<CloudStreamLangPrefs>()
    ? sl<CloudStreamLangPrefs>().hidden
    : const {};

bool _csLangShown(CsPluginMeta p, Set<String> hidden) =>
    !hidden.contains(sourceLangBase(p.language ?? ''));

String _csRepoName(BuildContext context, CsRepoGroup g) =>
    g.name.isNotEmpty ? g.name : context.l10n.cloudStream;

/// The repo owner's GitHub picture. An owner with a dot in it is a host, not a
/// GitHub name; those get the letter instead.
String? _csRepoAvatar(CsRepoGroup g) => g.owner.isEmpty || g.owner.contains('.')
    ? null
    : 'https://github.com/${g.owner}.png?size=120';

void _openCsRepo(
  BuildContext context,
  CsRepoGroup group, {
  required bool catalog,
}) {
  final active = context.read<ActiveSourceCubit>();
  Navigator.of(context).push(
    SettingsContainerExpandRoute<void>(
      builder: (_) => BlocProvider.value(
        value: active,
        child: _CsRepoPage(url: group.url, catalog: catalog),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Main screen: repos, and search across all of them
// ---------------------------------------------------------------------------

class _CsPhoneView extends StatefulWidget {
  const _CsPhoneView();

  @override
  State<_CsPhoneView> createState() => _CsPhoneViewState();
}

class _CsPhoneViewState extends State<_CsPhoneView>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, vsync: this)..addListener(_onTab);
  final _searchCtrl = TextEditingController();
  String _query = '';
  int _tab = 0;

  void _onTab() {
    if (_tabs.index != _tab) setState(() => _tab = _tabs.index);
  }

  @override
  void initState() {
    super.initState();
    // A repo added before lists were saved has none yet.
    final manager = sl<CloudStreamManager>();
    for (final g in manager.repoGroups) {
      if (g.catalog.isEmpty) manager.ensureCatalog(g.url);
    }
    // So the Updates tab knows. Does nothing if checked in the last half hour.
    manager.checkAllUpdates();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final manager = sl<CloudStreamManager>();
    final updates = [
      for (final g in manager.repoGroups)
        if (g.url.isNotEmpty) ...manager.updatesFor(g.url),
    ].length;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: floatingGlassPageAppBar(
        AppBar(
          title: Text(context.l10n.cloudStream, style: AppText.barTitle),
          actions: [if (_tab == 1) const _CsLanguageAction()],
          bottom: sourcesTabBar(
            [context.l10n.installed, context.l10n.repositories, 'Updates'],
            controller: _tabs,
            updates: updates,
          ),
        ),
      ),
      // Not while searching: it would sit on the results' Install buttons.
      floatingActionButton: _tab == 1 && _query.trim().isEmpty
          ? sourcesFab(
              onPressed: () => _showAddCsRepoDialog(context),
              label: context.l10n.addCSRepo,
            )
          : null,
      // NOT const: the outer ListenableBuilder rebuilds this view when the
      // manager changes, and a const child would be skipped.
      body: Column(
        children: [
          if (_tab != 2)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: SourcesSearchField(
                controller: _searchCtrl,
                onChanged: (q) => setState(() => _query = q),
              ),
            ),
          const LockedSourcesBanner(),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _CsInstalledTab(query: _query.trim()),
                _CsReposTab(query: _query.trim()),
                _CsUpdatesTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

const _csListPadding = EdgeInsets.only(top: 8, bottom: 96);

/// The repos you have sources from. With just one, its sources straight away.
class _CsInstalledTab extends StatelessWidget {
  const _CsInstalledTab({this.query = ''});

  final String query;

  @override
  Widget build(BuildContext context) {
    final groups = [
      for (final g in sl<CloudStreamManager>().repoGroups)
        if (g.sources.isNotEmpty) g,
    ];
    if (query.isNotEmpty || groups.length == 1) {
      final rows = [
        for (final g in groups)
          for (final s in g.sources)
            if (sourceSearchMatches(query, s.displayName)) (g, s),
      ];
      if (rows.isEmpty) {
        return EmptyState(
          icon: Icons.dns_rounded,
          message: 'No installed sources match "$query".',
        );
      }
      final icons = cloudStreamIconUrls();
      return ListView.builder(
        padding: _csListPadding,
        itemCount: rows.length,
        itemBuilder: (_, i) => _CsSourceRow(
          key: ValueKey(rows[i].$2.sourceId),
          group: rows[i].$1,
          source: rows[i].$2,
          icon: icons[rows[i].$2.sourceId],
          showRepo: groups.length > 1,
        ),
      );
    }
    if (groups.isEmpty) {
      return EmptyState(
        icon: Icons.dns_rounded,
        message: context.l10n.noCloudStreamSourcesInstalled,
      );
    }
    return BlocBuilder<ActiveSourceCubit, String>(
      builder: (context, activeId) => ListView.builder(
        padding: _csListPadding,
        itemCount: groups.length,
        itemBuilder: (context, i) {
          final g = groups[i];
          final active = g.sources
              .where((s) => s.sourceId == activeId)
              .firstOrNull;
          final count = context.l10n.sourcesCount(g.sources.length);
          return _CsRepoRow(
            group: g,
            detail: active == null ? count : '$count • ${active.displayName}',
            catalog: false,
          );
        },
      ),
    );
  }
}

/// Every added repo. Tapping one shows what it offers.
class _CsReposTab extends StatelessWidget {
  const _CsReposTab({this.query = ''});

  final String query;

  @override
  Widget build(BuildContext context) {
    final manager = sl<CloudStreamManager>();
    final groups = [
      for (final g in manager.repoGroups)
        if (g.url.isNotEmpty) g,
    ];
    if (groups.isEmpty) {
      return EmptyState(
        icon: Icons.cloud_outlined,
        message: context.l10n.noCloudStreamReposAddedYetTap(
          context.l10n.addCSRepo,
        ),
      );
    }
    if (query.isEmpty) {
      return ListView.builder(
        padding: _csListPadding,
        itemCount: groups.length,
        itemBuilder: (context, i) {
          final g = groups[i];
          final installed = g.catalog
              .where(
                (p) =>
                    manager.isPluginInstalled(p.internalName, repoUrl: g.url),
              )
              .length;
          return _CsRepoRow(
            group: g,
            detail: g.catalog.isEmpty
                ? (g.owner.isNotEmpty ? g.owner : g.url)
                : '$installed of ${g.catalog.length} installed',
            catalog: true,
          );
        },
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        if (sl.isRegistered<CloudStreamLangPrefs>()) sl<CloudStreamLangPrefs>(),
      ]),
      builder: (context, _) {
        final hidden = _csHiddenLangs();
        final rows = [
          for (final g in groups)
            for (final p in g.catalog)
              if (_csLangShown(p, hidden) &&
                  sourceSearchMatches(query, p.name, p.language))
                (g, p),
        ];
        if (rows.isEmpty) {
          return EmptyState(
            icon: Icons.cloud_outlined,
            message: context.l10n.noExtensionsMatchQuery(query),
          );
        }
        return ListView.builder(
          padding: _csListPadding,
          itemCount: rows.length,
          itemBuilder: (_, i) => _CsPluginRow(
            key: ValueKey('${rows[i].$1.url}|${rows[i].$2.internalName}'),
            plugin: rows[i].$2,
            repoUrl: rows[i].$1.url,
            repoName: _csRepoName(context, rows[i].$1),
          ),
        );
      },
    );
  }
}

class _CsRepoRow extends StatelessWidget {
  const _CsRepoRow({
    required this.group,
    required this.detail,
    required this.catalog,
  });

  final CsRepoGroup group;
  final String detail;
  final bool catalog;

  @override
  Widget build(BuildContext context) {
    final updates = group.url.isEmpty
        ? 0
        : sl<CloudStreamManager>().updatesFor(group.url).length;
    return SourceRow(
      name: _csRepoName(context, group),
      detail: detail,
      icon: _csRepoAvatar(group),
      logoSize: 46,
      onTap: () => _openCsRepo(context, group, catalog: catalog),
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
}

/// Updates tab: every installed plugin with a newer version in its repo.
class _CsUpdatesTab extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final manager = sl<CloudStreamManager>();
    return SourceUpdatesTab(
      flat: true,
      items: [
        for (final g in manager.repoGroups)
          if (g.url.isNotEmpty)
            for (final u in manager.updatesFor(g.url))
              SourceUpdateItem(
                id: '${g.url}|${u.internalName}',
                name: u.name,
                detail: 'v${u.installedVersion} → v${u.onlineVersion}',
                group: g.name.isNotEmpty ? g.name : null,
                icon: g.catalog
                    .where((p) => p.internalName == u.internalName)
                    .firstOrNull
                    ?.iconUrl,
                apply: () => manager.updatePlugin(u, repoUrl: g.url),
              ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Languages
// ---------------------------------------------------------------------------

/// The globe in the top bar, tinted while a language is switched off.
class _CsLanguageAction extends StatelessWidget {
  const _CsLanguageAction();

  @override
  Widget build(BuildContext context) {
    if (!sl.isRegistered<CloudStreamLangPrefs>()) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: sl<CloudStreamLangPrefs>(),
      builder: (context, _) => FloatingGlassClusterAction(
        icon: Icons.language_rounded,
        tooltip: context.l10n.languages,
        iconColor: _csHiddenLangs().isEmpty ? null : AppColors.accent,
        onPressed: () => _showCsLanguages(context),
      ),
    );
  }
}

/// Which languages the repo lists show. Only the ones your repos have, most
/// sources first.
Future<void> _showCsLanguages(BuildContext context) {
  final prefs = sl<CloudStreamLangPrefs>();
  final counts = <String, int>{};
  for (final g in sl<CloudStreamManager>().repoGroups) {
    for (final p in g.catalog) {
      final code = sourceLangBase(p.language ?? '');
      if (code.isNotEmpty) counts[code] = (counts[code] ?? 0) + 1;
    }
  }
  final codes = counts.keys.toList()
    ..sort((a, b) {
      final byCount = counts[b]!.compareTo(counts[a]!);
      return byCount != 0 ? byCount : a.compareTo(b);
    });
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    // Tall: at the default half height most languages were out of sight.
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.85,
    ),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (_) => SafeArea(
      child: ListenableBuilder(
        listenable: prefs,
        builder: (context, _) {
          final hidden = prefs.hidden;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.l10n.languages,
                        style: AppText.headline,
                      ),
                    ),
                    TextButton(
                      onPressed: hidden.isEmpty
                          ? null
                          : () => prefs.setHidden(const {}),
                      child: Text(context.l10n.showAllProviders),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final code in codes)
                      CheckboxListTile(
                        value: !hidden.contains(code),
                        activeColor: AppColors.accent,
                        visualDensity: const VisualDensity(vertical: -3),
                        title: Text.rich(
                          TextSpan(
                            text: _csLangName(code),
                            children: [
                              TextSpan(
                                text: '  ${counts[code]}',
                                style: AppText.caption,
                              ),
                            ],
                          ),
                        ),
                        onChanged: (on) => prefs.setHidden(
                          on ?? false
                              ? ({...hidden}..remove(code))
                              : {...hidden, code},
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// One repo
// ---------------------------------------------------------------------------

/// A single repo's page: what you installed from it, or with [catalog] all it
/// offers. Search and categories scroll away with the list.
class _CsRepoPage extends StatefulWidget {
  const _CsRepoPage({required this.url, required this.catalog});

  final String url;
  final bool catalog;

  @override
  State<_CsRepoPage> createState() => _CsRepoPageState();
}

class _CsRepoPageState extends State<_CsRepoPage> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  String? _category;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (widget.catalog) _refresh();
  }

  /// Picks up plugins the repo added since last time. The saved list shows
  /// meanwhile.
  Future<void> _refresh() async {
    _loading = true;
    await sl<CloudStreamManager>().checkRepoUpdates(widget.url);
    if (mounted) setState(() => _loading = false);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Undoes the search and category first; the saved language choice only when
  /// that is what emptied the list.
  void _clearFilters() {
    final byLanguage = _query.isEmpty && _category == null;
    _searchCtrl.clear();
    setState(() {
      _query = '';
      _category = null;
    });
    if (byLanguage && sl.isRegistered<CloudStreamLangPrefs>()) {
      sl<CloudStreamLangPrefs>().setHidden(const {});
    }
  }

  void _showMenu(CsRepoGroup group) {
    final updates = sl<CloudStreamManager>().updatesFor(group.url).length;
    showSourceMenu(
      context,
      name: _csRepoName(context, group),
      detail: group.owner.isNotEmpty ? group.owner : group.url,
      icon: _csRepoAvatar(group),
      items: [
        SourceMenuItem(
          icon: Icons.refresh_rounded,
          label: context.l10n.checkForUpdates,
          onTap: () => _checkCsUpdates(context, group),
        ),
        if (updates > 0)
          SourceMenuItem(
            icon: Icons.system_update_alt_rounded,
            label: context.l10n.updateAllCount(updates),
            onTap: () => _applyCsRepoUpdates(context, group),
          ),
        SourceMenuItem(
          icon: Icons.delete_outline_rounded,
          label: context.l10n.removeRepo2,
          destructive: true,
          onTap: () async {
            await _confirmDeleteCsRepo(context, group);
            if (!mounted) return;
            final gone = !sl<CloudStreamManager>().repoGroups.any(
              (g) => g.url == widget.url,
            );
            // Only this page: the viewer may have gone back meanwhile.
            if (gone && (ModalRoute.of(context)?.isCurrent ?? false)) {
              Navigator.of(context).pop();
            }
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final manager = sl<CloudStreamManager>();
    return ListenableBuilder(
      listenable: Listenable.merge([
        manager,
        if (sl.isRegistered<CloudStreamLangPrefs>()) sl<CloudStreamLangPrefs>(),
      ]),
      builder: (context, _) {
        final group = manager.repoGroups
            .where((g) => g.url == widget.url)
            .firstOrNull;
        return Scaffold(
          backgroundColor: AppColors.bg,
          appBar: floatingGlassPageAppBar(
            AppBar(
              title: Text(
                group == null ? '' : _csRepoName(context, group),
                style: AppText.barTitle,
              ),
              actions: [
                if (widget.catalog) const _CsLanguageAction(),
                if (group != null && group.url.isNotEmpty)
                  FloatingGlassClusterAction(
                    icon: Icons.more_vert_rounded,
                    tooltip: context.l10n.more,
                    onPressed: () => _showMenu(group),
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
              if (group == null)
                _empty(context.l10n.noCloudStreamSourcesInstalled)
              else
                ...(widget.catalog ? _catalog(group) : _installed(group)),
              const SliverPadding(padding: EdgeInsets.only(bottom: 48)),
            ],
          ),
        );
      },
    );
  }

  Widget _empty(String message, {bool filtered = false}) => SliverFillRemaining(
    hasScrollBody: false,
    child: EmptyState(
      icon: Icons.cloud_outlined,
      message: message,
      actionLabel: filtered ? context.l10n.showAllProviders : null,
      onAction: filtered ? _clearFilters : null,
    ),
  );

  List<Widget> _installed(CsRepoGroup group) {
    final sources = [
      for (final s in group.sources)
        if (sourceSearchMatches(_query, s.displayName)) s,
    ];
    if (sources.isEmpty) {
      return [
        _empty(
          _query.isEmpty
              ? context.l10n.noCloudStreamSourcesInstalled
              : 'No installed sources match "$_query".',
        ),
      ];
    }
    final icons = cloudStreamIconUrls();
    return [
      SliverList.builder(
        itemCount: sources.length,
        itemBuilder: (_, i) => _CsSourceRow(
          key: ValueKey(sources[i].sourceId),
          group: group,
          source: sources[i],
          icon: icons[sources[i].sourceId],
        ),
      ),
    ];
  }

  List<Widget> _catalog(CsRepoGroup group) {
    if (group.catalog.isEmpty) {
      return [
        if (_loading)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: CircularProgressIndicator(color: AppColors.accent),
            ),
          )
        else
          _empty(context.l10n.noInstallableSourcesFoundInThisRepo),
      ];
    }
    final hidden = _csHiddenLangs();
    final offered = [
      for (final p in group.catalog)
        if (_csLangShown(p, hidden)) p,
    ];
    final counts = <String, int>{};
    for (final p in offered) {
      for (final c in _csCategoriesOf(p)) {
        counts[c] = (counts[c] ?? 0) + 1;
      }
    }
    // A category the language filter emptied has no chip to switch it off.
    final category = counts.containsKey(_category) ? _category : null;
    final rows = [
      for (final p in offered)
        if ((category == null || _csCategoriesOf(p).contains(category)) &&
            sourceSearchMatches(_query, p.name, p.language))
          p,
    ];
    return [
      if (counts.length > 1)
        SliverToBoxAdapter(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                _chip(null, offered.length, category),
                for (final c in _csCategories.keys)
                  if (counts[c] != null) _chip(c, counts[c]!, category),
              ],
            ),
          ),
        ),
      if (rows.isEmpty)
        _empty(context.l10n.noResults, filtered: true)
      else
        SliverList.builder(
          itemCount: rows.length,
          itemBuilder: (_, i) => _CsPluginRow(
            key: ValueKey('${group.url}|${rows[i].internalName}'),
            plugin: rows[i],
            repoUrl: group.url,
          ),
        ),
    ];
  }

  Widget _chip(String? category, int count, String? selected) {
    final on = category == selected;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: ChoiceChip(
        label: Text('${category ?? context.l10n.all} $count'),
        selected: on,
        showCheckmark: false,
        onSelected: (_) => setState(() => _category = category),
        labelStyle: AppText.caption.copyWith(
          fontSize: 14,
          fontWeight: on ? FontWeight.w700 : FontWeight.w500,
          color: on ? AppColors.accent : AppColors.textSecondary,
        ),
        backgroundColor: AppColors.surface2,
        selectedColor: AppColors.accent.withValues(alpha: 0.18),
        side: BorderSide.none,
        shape: const StadiumBorder(),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Rows
// ---------------------------------------------------------------------------

/// An installed source. Tapping it makes it the active one; the switch turns it
/// on or off; settings and uninstall are behind ⋮. While a newer version waits,
/// Update takes the switch's place and the switch moves into the menu.
class _CsSourceRow extends StatefulWidget {
  const _CsSourceRow({
    super.key,
    required this.source,
    required this.group,
    this.icon,
    this.showRepo = false,
  });

  final CloudStreamProvider source;
  final CsRepoGroup group;
  final String? icon;
  final bool showRepo;

  @override
  State<_CsSourceRow> createState() => _CsSourceRowState();
}

class _CsSourceRowState extends State<_CsSourceRow> {
  bool _busy = false;

  /// The version in the file id: `name@version` or `name@version@repo`.
  String? get _version =>
      (widget.source.sourcePlugin ?? '').split('@').elementAtOrNull(1);

  String get _detail => [
    _csLangName(widget.source.lang),
    if (_version?.isNotEmpty ?? false) 'v$_version',
    if (widget.showRepo) _csRepoName(context, widget.group),
  ].where((s) => s.isNotEmpty).join(' • ');

  Future<void> _uninstall() async {
    final source = widget.source;
    final internalName = (source.sourcePlugin ?? source.name).split('@').first;
    final plugin =
        widget.group.catalog
            .where((p) => p.internalName == internalName)
            .firstOrNull ??
        CsPluginMeta(
          internalName: internalName,
          name: source.displayName,
          url: '',
          version: 0,
        );
    setState(() => _busy = true);
    try {
      await _uninstallCsPlugin(context, plugin, widget.group.url);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _update(CsUpdate update) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await sl<CloudStreamManager>().updatePlugin(
        update,
        repoUrl: widget.group.url,
      );
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.updatedName(update.name))));
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.updateFailed('$e'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showMenu({required bool withSwitch}) {
    final source = widget.source;
    final manager = sl<CloudStreamManager>();
    final enabled = manager.isEnabled(source.sourceId);
    showSourceMenu(
      context,
      name: source.displayName,
      detail: _detail,
      icon: widget.icon,
      items: [
        if (withSwitch)
          SourceMenuItem(
            icon: Icons.power_settings_new_rounded,
            label: enabled ? 'Turn off' : 'Turn on',
            onTap: () => manager.setEnabled(source.sourceId, !enabled),
          ),
        SourceMenuItem(
          icon: Icons.tune_rounded,
          label: context.l10n.sourceSettings,
          onTap: () => Navigator.of(context).push(
            SettingsContainerExpandRoute(
              builder: (_) => SourceSettingsScreen(
                sourceId: source.sourceId,
                repoUrl: '',
                displayName: source.displayName,
              ),
            ),
          ),
        ),
        SourceMenuItem(
          icon: Icons.delete_outline_rounded,
          label: context.l10n.uninstall,
          destructive: true,
          onTap: _uninstall,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final manager = sl<CloudStreamManager>();
    final enabled = manager.isEnabled(source.sourceId);
    final update = widget.group.url.isEmpty
        ? null
        : manager.updateFor(
            (source.sourcePlugin ?? '').split('@').first,
            widget.group.url,
          );
    return BlocBuilder<ActiveSourceCubit, String>(
      builder: (context, activeId) => SourceRow(
        name: source.displayName,
        detail: _detail,
        icon: widget.icon,
        active: enabled && source.sourceId == activeId,
        dimmed: !enabled,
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
          if (update != null)
            SourcePillButton(
              label: context.l10n.update,
              busy: _busy,
              onPressed: () => _update(update),
            )
          else
            Switch.adaptive(
              value: enabled,
              activeThumbColor: AppColors.accent,
              onChanged: (v) => manager.setEnabled(source.sourceId, v),
            ),
          IconButton(
            tooltip: context.l10n.more,
            icon: const Icon(Icons.more_vert_rounded, size: 20),
            color: AppColors.textSecondary,
            onPressed: _busy
                ? null
                : () => _showMenu(withSwitch: update != null),
          ),
        ],
      ),
    );
  }
}

/// A plugin a repo offers, with Install, Update or Installed (tap to remove).
class _CsPluginRow extends StatefulWidget {
  const _CsPluginRow({
    super.key,
    required this.plugin,
    required this.repoUrl,
    this.repoName,
  });

  final CsPluginMeta plugin;

  /// Threaded into install / uninstall so the file is tagged per repo (same
  /// plugin, two repos → two independent installs).
  final String repoUrl;

  /// Shown in search results, where rows from every repo mix.
  final String? repoName;

  @override
  State<_CsPluginRow> createState() => _CsPluginRowState();
}

class _CsPluginRowState extends State<_CsPluginRow> {
  bool _busy = false;

  Future<void> _install() async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await sl<CloudStreamManager>().installPlugin(
        widget.plugin,
        repoUrl: widget.repoUrl,
      );
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(l10n.installedName(widget.plugin.name))),
        );
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.installFailed('$e'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _update(CsUpdate update) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await sl<CloudStreamManager>().updatePlugin(
        update,
        repoUrl: widget.repoUrl,
      );
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(l10n.updatedName(widget.plugin.name))),
        );
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.updateFailed('$e'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uninstall() async {
    setState(() => _busy = true);
    try {
      await _uninstallCsPlugin(context, widget.plugin, widget.repoUrl);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = sl<CloudStreamManager>();
    final plugin = widget.plugin;
    final categories = _csCategoriesOf(plugin);
    final installed = manager.isPluginInstalled(
      plugin.internalName,
      repoUrl: widget.repoUrl,
    );
    final onDevice =
        !installed &&
        manager.isPluginInstalled(
          plugin.internalName,
          repoUrl: widget.repoUrl,
          anyProfile: true,
        );
    final update = installed
        ? manager.updateFor(plugin.internalName, widget.repoUrl)
        : null;
    return SourceRow(
      name: plugin.name,
      icon: plugin.iconUrl,
      detail: [
        _csLangName(plugin.language),
        'v${plugin.version}',
        widget.repoName ??
            // 18+ is already a label on the row.
            categories.where((c) => c != _csAdult).take(2).join(', '),
        if (onDevice) kOnDeviceTag,
      ].where((s) => s.isNotEmpty).join(' • '),
      warning: plugin.status == 0 ? 'Down' : null,
      labels: [
        if (plugin.status == 2) context.l10n.slow,
        if (plugin.status == 3) 'Beta',
        if (categories.contains(_csAdult)) _csAdult,
      ],
      trailing: [
        if (_busy || !installed)
          SourcePillButton(
            label: context.l10n.install,
            busy: _busy,
            onPressed: _install,
          )
        else if (update != null)
          SourcePillButton(
            label: context.l10n.update,
            onPressed: () => _update(update),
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

// ---------------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------------

/// Prompts for a CloudStream repo URL, then adds it via [CloudStreamManager].
/// The dialog owns its own controller (see [_CsScreenAddRepoDialog]) —
/// building one here and disposing it right after the await crashes the exit
/// animation.
Future<void> _showAddCsRepoDialog(BuildContext context) async {
  final l10n = context.l10n;
  final url = await showDialog<String>(
    context: context,
    builder: (_) => const _CsScreenAddRepoDialog(),
  );
  if (url == null || url.isEmpty) return;
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final count = await sl<CloudStreamManager>().addRepo(url);
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            count == 0
                ? l10n.repoAdded
                : l10n.repoAddedWithSourcesAvailable(count),
          ),
        ),
      );
  } on CsRepoShortcodeException catch (e) {
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text('$e')));
  } catch (e) {
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(l10n.failedToAddRepo('$e'))));
  }
}

Future<void> _uninstallCsPlugin(
  BuildContext context,
  CsPluginMeta plugin,
  String repoUrl,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = context.l10n;
  final ok = await AppDialog.confirm(
    context,
    title: l10n.uninstallNameQuestion(plugin.name),
    message: l10n.thisRemovesTheSourceFromYourInstalledList,
    confirmLabel: l10n.uninstall,
    destructive: true,
  );
  if (ok != true || !context.mounted) return;
  final successMessage = l10n.uninstalledName(plugin.name);
  try {
    await sl<CloudStreamManager>().uninstallPlugin(plugin, repoUrl: repoUrl);
    if (!messenger.mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(successMessage)));
  } catch (e) {
    if (!context.mounted || !messenger.mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(l10n.uninstallFailed('$e'))));
  }
}

/// Confirms then removes an entire CloudStream repo (its sources too) via
/// [CloudStreamManager.deleteRepo]; shows a context.l10n.removed snackbar on success.
Future<void> _confirmDeleteCsRepo(
  BuildContext context,
  CsRepoGroup group,
) async {
  final l10n = context.l10n;
  final messenger = ScaffoldMessenger.of(context);
  final ok = await AppDialog.confirm(
    context,
    title: context.l10n.removeRepository2,
    message: context.l10n.removeThisRepositoryAndItsSources,
    confirmLabel: context.l10n.removeDownloadTooltip,
    destructive: true,
  );
  if (ok != true) return;
  await sl<CloudStreamManager>().deleteRepo(group.url);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(l10n.removed)));
}

/// READ-ONLY check of a CloudStream repo for plugin updates via
/// [CloudStreamManager.checkRepoUpdates] (no download). Reports how many
/// updates are available; the accent badge + per-plugin context.l10n.update buttons then
/// appear.
Future<void> _checkCsUpdates(BuildContext context, CsRepoGroup group) async {
  final l10n = context.l10n;
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(context.l10n.checkingForUpdates)));
  try {
    final updates = await sl<CloudStreamManager>().checkRepoUpdates(group.url);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            updates.isEmpty
                ? l10n.upToDate
                : l10n.nUpdatesAvailable(updates.length),
          ),
        ),
      );
  } catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.checkFailed('$e'))));
  }
}

/// Applies all available updates for a repo (re-download newer `.cs3`s) via
/// [CloudStreamManager.updateRepo], with progress + an honest result count.
Future<void> _applyCsRepoUpdates(
  BuildContext context,
  CsRepoGroup group,
) async {
  final l10n = context.l10n;
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(context.l10n.updating)));
  try {
    final count = await sl<CloudStreamManager>().updateRepo(group.url);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            count == 0 ? l10n.alreadyUpToDate : l10n.updatedNSources(count),
          ),
        ),
      );
  } catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.updateFailed('$e'))));
  }
}

/// URL-input dialog for adding a CloudStream repo. Owns its own controller
/// and disposes it in [dispose] — the controller must outlive the dialog's
/// exit animation, so it cannot be created/disposed around an `await
/// showDialog`. Returns the trimmed URL via `Navigator.pop`, or null on
/// cancel.
class _CsScreenAddRepoDialog extends StatefulWidget {
  const _CsScreenAddRepoDialog();

  @override
  State<_CsScreenAddRepoDialog> createState() => _CsScreenAddRepoDialogState();
}

class _CsScreenAddRepoDialogState extends State<_CsScreenAddRepoDialog> {
  final _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _urlCtrl.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(context.l10n.addCSRepo, style: AppText.headline),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _urlCtrl,
              autofocus: false,
              keyboardType: TextInputType.url,
              cursorColor: AppColors.accent,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: context.l10n.repoUrl,
                hintText: context.l10n.repoUrlOrShortcodeHint,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              context.l10n.pasteCloudStreamRepoUrlFull,
              style: AppText.caption,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            context.l10n.cancel,
            style: AppText.body.copyWith(color: AppColors.textSecondary),
          ),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.accent,
            foregroundColor: Colors.white,
          ),
          onPressed: _submit,
          child: Text(context.l10n.navTabsAdd),
        ),
      ],
    );
  }
}
