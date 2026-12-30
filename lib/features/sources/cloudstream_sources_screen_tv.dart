// CloudStream sources — TV (D-pad) UI.
part of 'cloudstream_sources_screen.dart';

// ---------------------------------------------------------------------------
// TV view
// ---------------------------------------------------------------------------

class _CsTvView extends StatefulWidget {
  const _CsTvView();

  @override
  State<_CsTvView> createState() => _CsTvViewState();
}

class _CsTvViewState extends State<_CsTvView> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _showAddCsRepoDialog() async {
    final l10n = context.l10n;
    final url = await showDialog<String>(
      context: context,
      builder: (_) => const _CsScreenTvAddRepoDialog(),
    );
    if (url == null || url.isEmpty) return;
    if (!mounted) return;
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

  @override
  Widget build(BuildContext context) {
    // CloudStream is Android-only (native plugin host) — the old TV screen
    // gated the whole section behind Platform.isAndroid; preserve that here.
    if (!Platform.isAndroid) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const TvBackHeader(),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.all(40),
                    child: Text(
                      context.l10n.cloudstreamIsnTAvailableOnThisDevice,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70, fontSize: 16),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final manager = sl<CloudStreamManager>();
    final groups = manager.repoGroups;
    final sources = [for (final g in groups) ...g.sources];
    final on = sources.where((s) => manager.isEnabled(s.sourceId)).length;
    return TvSourcesPage(
      icon: Icons.extension_outlined,
      tint: const Color(0xFF4D9DFF),
      title: context.l10n.cloudStream,
      subtitle: '$on of ${sources.length} on',
      search: _searchCtrl,
      onSearch: (q) => setState(() => _query = q),
      tabs: [
        TvSourcesTab(
          icon: Icons.download_done_rounded,
          label: context.l10n.installed,
          count: sources.length,
          help: 'Use, turn on or off, and set up your sources',
          body: _CsScreenTvInstalledList(query: _query),
        ),
        TvSourcesTab(
          icon: Icons.cloud_outlined,
          label: context.l10n.repositories,
          count: groups.where((g) => g.url.isNotEmpty).length,
          help: 'Install and update sources from your repositories',
          body: _CsScreenTvReposList(query: _query),
        ),
      ],
      actions: [
        TvSourcesAction(
          icon: Icons.add_rounded,
          label: context.l10n.addCSRepo,
          help: context.l10n.pasteACloudStreamRepositoryURL,
          onTap: _showAddCsRepoDialog,
        ),
      ],
    );
  }
}

/// One line of the lazy Installed list: a repo's group header, or one of its
/// source rows.
sealed class _CsTvInstalledLine {
  const _CsTvInstalledLine();
}

/// A group header: the repo's name and how many of its sources are shown.
class _CsTvInstalledHeaderLine extends _CsTvInstalledLine {
  const _CsTvInstalledHeaderLine(
    this.key,
    this.title,
    this.count, {
    this.first = false,
  });

  /// Repo url the group stands for (empty for the synthetic "Other" group).
  final String key;

  /// Repo name shown in capitals.
  final String title;

  /// Number of sources in the group.
  final int count;

  /// True for the topmost group, which needs no gap above it.
  final bool first;
}

/// An installed source row.
class _CsTvSourceLine extends _CsTvInstalledLine {
  const _CsTvSourceLine(this.source);

  /// The installed source this row shows.
  final CloudStreamProvider source;
}

/// The Installed tab as ONE lazy list: group headers and source rows are
/// built only as they scroll into view. With a hundred or more sources the
/// old nested columns built every row (switch, icons, focus halo) on each
/// change and every scroll step, which made the page crawl on a TV.
class _CsScreenTvInstalledList extends StatefulWidget {
  const _CsScreenTvInstalledList({this.query = ''});

  /// Live search text; only matching sources are listed.
  final String query;

  @override
  State<_CsScreenTvInstalledList> createState() =>
      _CsScreenTvInstalledListState();
}

/// Holds which groups are folded shut and builds the flat line list.
class _CsScreenTvInstalledListState extends State<_CsScreenTvInstalledList> {
  /// A live search opens every group, so no match stays hidden.
  bool get _searching => widget.query.trim().isNotEmpty;

  /// Repo urls of the groups folded shut.
  final Set<String> _collapsed = {};

  /// The rows in order: each repo group (search keeps only matching sources
  /// and drops groups left with none) as a header followed by its sources,
  /// unless the group is folded and there is no search.
  List<_CsTvInstalledLine> _lines(BuildContext context) {
    final query = widget.query;
    final lines = <_CsTvInstalledLine>[];
    for (final g in sl<CloudStreamManager>().repoGroups) {
      final sources = [
        for (final s in g.sources)
          if (sourceSearchMatches(query, s.displayName)) s,
      ];
      if (sources.isEmpty) continue;
      lines.add(
        _CsTvInstalledHeaderLine(
          g.url,
          g.name.isNotEmpty ? g.name : context.l10n.cloudStream,
          sources.length,
          first: lines.isEmpty,
        ),
      );
      if (!_searching && _collapsed.contains(g.url)) continue;
      lines.addAll(sources.map(_CsTvSourceLine.new));
    }
    return lines;
  }

  @override
  Widget build(BuildContext context) {
    final lines = _lines(context);
    // Worked out once per build, not once per row: the helper walks every
    // repo group and catalog.
    final icons = cloudStreamIconUrls();
    return BlocBuilder<ActiveSourceCubit, String>(
      builder: (context, activeId) => TvSourcesList(
        itemCount: lines.length,
        emptyIcon: Icons.dns_rounded,
        emptyMessage: widget.query.trim().isEmpty
            ? context.l10n.noCloudStreamSourcesInstalled
            : 'No installed sources match "${widget.query.trim()}".',
        itemBuilder: (context, i) => switch (lines[i]) {
          final _CsTvInstalledHeaderLine h => _header(h),
          final _CsTvSourceLine s => _row(
            s.source,
            activeId,
            icons[s.source.sourceId],
          ),
        },
      ),
    );
  }

  /// A group header; OK folds or opens the group.
  Widget _header(_CsTvInstalledHeaderLine h) => TvSourceGroup(
    title: h.title,
    count: h.count,
    first: h.first,
    open: _searching || !_collapsed.contains(h.key),
    semanticLabel: '${h.title}, ${h.count} installed',
    onToggle: () => setState(() {
      if (!_collapsed.remove(h.key)) _collapsed.add(h.key);
    }),
  );

  /// An installed source: OK makes it the active one, then a switch and its
  /// settings to the right.
  Widget _row(CloudStreamProvider source, String activeId, String? icon) {
    final manager = sl<CloudStreamManager>();
    final name = source.displayName;
    final enabled = manager.isEnabled(source.sourceId);
    final active = source.sourceId == activeId;
    return TvSourceRow(
      name: name,
      detail: context.l10n.cloudstream,
      iconUrl: icon,
      dim: !enabled,
      value: active ? 'In use' : null,
      valueAccent: true,
      help: active
          ? 'This is the source you are using now'
          : 'OK to use this source. Right for more',
      semanticLabel: active ? '$name, active' : '$name, set active source',
      onTap: () {
        context.read<ActiveSourceCubit>().setSource(source.sourceId);
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text(context.l10n.activeSourceColon(name))),
          );
      },
      actions: [
        TvSourceButton(
          isOn: enabled,
          semanticLabel: '$name, ${enabled ? 'on' : 'off'}',
          help: enabled ? 'Turn $name off' : 'Turn $name on',
          onTap: () => manager.setEnabled(source.sourceId, !enabled),
        ),
        Builder(
          builder: (context) => TvSourceButton(
            icon: Icons.tune_rounded,
            semanticLabel: '$name, settings',
            help: 'Settings for $name',
            onTap: () => TvSettingsPanel.maybeOf(context)?.open(
              SourceSettingsScreen(
                sourceId: source.sourceId,
                repoUrl: '',
                displayName: name,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Repositories
// ---------------------------------------------------------------------------

/// One line of the lazy Repositories list: a repo's header, a status line
/// (loading / nothing to install), or one catalog plugin row.
sealed class _CsTvRepoLine {
  const _CsTvRepoLine();
}

/// A repo header: name, install counts, update / check / remove actions.
class _CsTvRepoHeaderLine extends _CsTvRepoLine {
  const _CsTvRepoHeaderLine({
    required this.group,
    required this.title,
    required this.subtitle,
    required this.updates,
    required this.first,
  });

  /// The repo (search may hand a filtered copy).
  final CsRepoGroup group;

  /// Repo name, or "CloudStream" when it has none.
  final String title;

  /// "x of y installed • owner" style line under the title.
  final String subtitle;

  /// Updates waiting for this repo's plugins.
  final List<CsUpdate> updates;

  /// True for the topmost repo, which needs no gap above it.
  final bool first;
}

/// The catalog is empty: a spinner while it loads, else a "nothing to
/// install" note.
class _CsTvRepoStatusLine extends _CsTvRepoLine {
  const _CsTvRepoStatusLine({required this.loading});

  /// True while the repo's catalog is being fetched.
  final bool loading;
}

/// One catalog plugin row.
class _CsTvPluginLine extends _CsTvRepoLine {
  const _CsTvPluginLine({
    required this.plugin,
    required this.repoUrl,
    required this.isOther,
  });

  /// The plugin this row shows.
  final CsPluginMeta plugin;

  /// Repo the plugin installs from (empty for the "Other" group).
  final String repoUrl;

  /// True in the synthetic "Other" group, which has no updates.
  final bool isOther;
}

/// The Repositories tab as ONE lazy list: repo headers and catalog plugin
/// rows are built only as they scroll into view, instead of every repo's
/// whole catalog at once.
class _CsScreenTvReposList extends StatefulWidget {
  const _CsScreenTvReposList({this.query = ''});

  /// Live search text; only matching catalog plugins are listed.
  final String query;

  @override
  State<_CsScreenTvReposList> createState() => _CsScreenTvReposListState();
}

/// Holds folded repos and catalog fetches, builds the flat line list and
/// runs each repo's update / remove actions.
class _CsScreenTvReposListState extends State<_CsScreenTvReposList> {
  /// Repo urls of the repos folded shut.
  final Set<String> _collapsed = {};

  /// Repo urls whose catalog is being fetched right now.
  final Set<String> _fetching = {};

  /// Repo urls whose catalog fetch was already started once, so a repo that
  /// really has no catalog is not fetched again on every rebuild.
  final Set<String> _fetchTried = {};

  /// Starts the lazy catalog fetch for each repo that has none yet. Skipped
  /// while searching: the handed-in catalog may be a filtered subset.
  void _maybeFetchCatalogs(List<CsRepoGroup> groups) {
    for (final g in groups) {
      final url = g.url;
      if (url.isEmpty || g.catalog.isNotEmpty) continue;
      if (_fetching.contains(url) || !_fetchTried.add(url)) continue;
      _fetching.add(url);
      sl<CloudStreamManager>().ensureCatalog(url).whenComplete(() {
        if (mounted) setState(() => _fetching.remove(url));
      });
    }
  }

  /// The "Other" group's catalog: its loaded sources as plugin entries.
  List<CsPluginMeta> _otherCatalog(CsRepoGroup group) => [
    for (final s in group.sources)
      CsPluginMeta(
        internalName: (s.sourcePlugin ?? s.name).split('@').first,
        name: s.displayName,
        url: '',
        version: 0,
      ),
  ];

  /// The lines in order: each repo's header, then (unless folded) its
  /// status line or plugin rows. Per-repo counts and updates are worked out
  /// here once, not on every row.
  List<_CsTvRepoLine> _lines(BuildContext context, List<CsRepoGroup> groups) {
    final manager = sl<CloudStreamManager>();
    final searching = widget.query.trim().isNotEmpty;
    final lines = <_CsTvRepoLine>[];
    for (final group in groups) {
      final isOther = group.url.isEmpty;
      final updates = isOther
          ? const <CsUpdate>[]
          : manager.updatesFor(group.url);
      final catalog = isOther ? _otherCatalog(group) : group.catalog;
      final title = group.name.isNotEmpty
          ? group.name
          : context.l10n.cloudStream;
      final installedCount = isOther
          ? group.sources.length
          : catalog
                .where(
                  (p) => manager.isPluginInstalled(
                    p.internalName,
                    repoUrl: group.url,
                  ),
                )
                .length;
      final subtitle = isOther
          ? '${group.sources.length} installed'
          : (catalog.isEmpty
                ? (group.owner.isNotEmpty
                      ? group.owner
                      : context.l10n.cloudstream)
                : '$installedCount of ${catalog.length} installed'
                      '${group.owner.isNotEmpty ? ' • ${group.owner}' : ''}');
      // A live search forces every repo open.
      final open = searching || !_collapsed.contains(group.url);
      lines.add(
        _CsTvRepoHeaderLine(
          group: group,
          title: title,
          subtitle: subtitle,
          updates: updates,
          first: lines.isEmpty,
        ),
      );
      if (!open) continue;
      if (catalog.isEmpty) {
        lines.add(_CsTvRepoStatusLine(loading: _fetching.contains(group.url)));
        continue;
      }
      for (final plugin in catalog) {
        lines.add(
          _CsTvPluginLine(plugin: plugin, repoUrl: group.url, isOther: isOther),
        );
      }
    }
    return lines;
  }

  /// Checks [group] for plugin updates and reports the count.
  Future<void> _checkUpdates(CsRepoGroup group) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(context.l10n.checkingForUpdates)));
    try {
      final updates = await sl<CloudStreamManager>().checkRepoUpdates(
        group.url,
      );
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              updates.isEmpty
                  ? context.l10n.upToDate
                  : context.l10n.nUpdatesAvailable(updates.length),
            ),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(context.l10n.checkFailed('$e'))));
    }
  }

  /// Applies every waiting update in [group].
  Future<void> _applyUpdates(CsRepoGroup group) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(context.l10n.updating)));
    try {
      final count = await sl<CloudStreamManager>().updateRepo(group.url);
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              count == 0
                  ? context.l10n.alreadyUpToDate
                  : context.l10n.updatedNSources(count),
            ),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.updateFailed('$e'))),
        );
    }
  }

  /// Asks, then removes [group] and its sources.
  Future<void> _removeRepo(CsRepoGroup group) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await _csScreenTvConfirm(
      context,
      title: context.l10n.removeRepository2,
      body: context.l10n.removeThisRepositoryAndItsSources,
      confirmLabel: context.l10n.removeDownloadTooltip,
    );
    if (!ok) return;
    await sl<CloudStreamManager>().deleteRepo(group.url);
    if (!mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(context.l10n.removed)));
  }

  @override
  Widget build(BuildContext context) {
    final query = widget.query;
    final searching = query.trim().isNotEmpty;
    final all = sl<CloudStreamManager>().repoGroups;
    // Search: keep only matching catalog plugins; drop repos left with none.
    final groups = !searching
        ? all
        : [
            for (final g in all)
              if (g.catalog.any(
                (m) => sourceSearchMatches(query, m.name, m.language),
              ))
                CsRepoGroup(
                  url: g.url,
                  name: g.name,
                  owner: g.owner,
                  catalog: [
                    for (final m in g.catalog)
                      if (sourceSearchMatches(query, m.name, m.language)) m,
                  ],
                  sources: g.sources,
                ),
          ];
    if (!searching) _maybeFetchCatalogs(groups);
    final lines = _lines(context, groups);
    return TvSourcesList(
      itemCount: lines.length,
      emptyIcon: Icons.cloud_outlined,
      emptyMessage: searching
          ? context.l10n.noExtensionsMatchQuery(query.trim())
          : context.l10n.noCloudStreamReposAddedYetPress(
              context.l10n.addCSRepo,
            ),
      itemBuilder: (context, i) => switch (lines[i]) {
        final _CsTvRepoHeaderLine h => _header(h),
        final _CsTvRepoStatusLine s =>
          s.loading
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: TvSourceSpinner(),
                )
              : TvSourceNote(context.l10n.noInstallableSourcesFoundInThisRepo),
        final _CsTvPluginLine p => _pluginRow(p),
      },
    );
  }

  /// A repo header: OK folds it; update, check and remove to the right.
  Widget _header(_CsTvRepoHeaderLine h) {
    final group = h.group;
    final updates = h.updates.length;
    final updatesLabel = updates == 1
        ? context.l10n.oneUpdate
        : '$updates updates';
    return TvSourceGroup(
      title: h.title,
      detail: h.subtitle,
      first: h.first,
      open: widget.query.trim().isNotEmpty || !_collapsed.contains(group.url),
      semanticLabel: '${h.title}, ${h.subtitle}',
      onToggle: () => setState(() {
        if (!_collapsed.remove(group.url)) _collapsed.add(group.url);
      }),
      actions: [
        if (updates > 0)
          TvSourceButton(
            label: updatesLabel,
            accent: true,
            semanticLabel: '${h.title}, apply $updatesLabel',
            help: 'Update everything from this repository',
            onTap: () => _applyUpdates(group),
          ),
        if (group.url.isNotEmpty) ...[
          TvSourceButton(
            icon: Icons.refresh_rounded,
            semanticLabel: '${h.title}, check updates',
            help: context.l10n.checkUpdates,
            onTap: () => _checkUpdates(group),
          ),
          TvSourceButton(
            icon: Icons.delete_outline_rounded,
            semanticLabel: '${h.title}, remove repo',
            help: context.l10n.removeThisRepositoryAndItsSources,
            onTap: () => _removeRepo(group),
          ),
        ],
      ],
    );
  }

  /// A catalog plugin row. Install state and the waiting update are looked up
  /// only for rows actually built.
  Widget _pluginRow(_CsTvPluginLine p) {
    final manager = sl<CloudStreamManager>();
    return _CsScreenTvPluginRow(
      // Keyed so a row's busy state stays with its plugin when folding a repo
      // shifts the rows below.
      key: ValueKey('${p.repoUrl}|${p.plugin.internalName}'),
      plugin: p.plugin,
      repoUrl: p.repoUrl,
      update: p.isOther
          ? null
          : manager.updateFor(p.plugin.internalName, p.repoUrl),
    );
  }
}

/// One CS plugin row: OK installs or uninstalls it, with Update to the right
/// when there is one.
class _CsScreenTvPluginRow extends StatefulWidget {
  const _CsScreenTvPluginRow({
    super.key,
    required this.plugin,
    this.repoUrl = '',
    this.update,
  });

  final CsPluginMeta plugin;
  final String repoUrl;
  final CsUpdate? update;

  @override
  State<_CsScreenTvPluginRow> createState() => _CsScreenTvPluginRowState();
}

class _CsScreenTvPluginRowState extends State<_CsScreenTvPluginRow> {
  bool _busy = false;

  String get _meta {
    final parts = <String>[
      if (widget.plugin.language != null) widget.plugin.language!,
      if (widget.plugin.tvTypes.isNotEmpty) widget.plugin.tvTypes.join(' / '),
    ];
    return parts.isEmpty ? context.l10n.cloudstream : parts.join(' • ');
  }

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

  Future<void> _update() async {
    final l10n = context.l10n;
    final upd = widget.update;
    if (upd == null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await sl<CloudStreamManager>().updatePlugin(upd, repoUrl: widget.repoUrl);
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
    final l10n = context.l10n;
    final ok = await _csScreenTvConfirm(
      context,
      title: context.l10n.uninstallNameQuestion(widget.plugin.name),
      body: context.l10n.thisRemovesTheSourceFromYourInstalledList,
      confirmLabel: context.l10n.uninstall,
    );
    if (!ok) return;
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await sl<CloudStreamManager>().uninstallPlugin(
        widget.plugin,
        repoUrl: widget.repoUrl,
      );
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(l10n.uninstalledName(widget.plugin.name))),
        );
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.uninstallFailed('$e'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Read live from the manager so this row's own setState after _install or
    // _uninstall shows the new state even if the list hasn't rebuilt.
    final installed = sl<CloudStreamManager>().isPluginInstalled(
      widget.plugin.internalName,
      repoUrl: widget.repoUrl,
    );
    final name = widget.plugin.name;
    final update = installed ? widget.update : null;
    return TvSourceRow(
      name: name,
      detail: _meta,
      iconUrl: widget.plugin.iconUrl,
      busy: _busy,
      value: installed ? context.l10n.installed : context.l10n.install,
      valueAccent: !installed,
      help: installed ? 'OK to uninstall $name' : 'OK to install $name',
      semanticLabel: '$name, ${installed ? 'uninstall' : 'install'}',
      onTap: installed ? _uninstall : _install,
      actions: [
        if (update != null)
          TvSourceButton(
            label: context.l10n.update,
            accent: true,
            semanticLabel: '$name, update to v${update.onlineVersion}',
            help: 'Update to v${update.onlineVersion}',
            onTap: _update,
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// TV confirm dialog.
// ---------------------------------------------------------------------------

/// Shows a D-pad-navigable confirmation dialog. [Cancel] gets autofocus
/// (safe default). Returns true only when the user confirms.
Future<bool> _csScreenTvConfirm(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
}) {
  return AppDialog.confirm(
    context,
    title: title,
    message: body,
    confirmLabel: confirmLabel,
    destructive: true,
  );
}

// ---------------------------------------------------------------------------
// TV Add-CS-repo dialog.
// ---------------------------------------------------------------------------

class _CsScreenTvAddRepoDialog extends StatefulWidget {
  const _CsScreenTvAddRepoDialog();

  @override
  State<_CsScreenTvAddRepoDialog> createState() =>
      _CsScreenTvAddRepoDialogState();
}

class _CsScreenTvAddRepoDialogState extends State<_CsScreenTvAddRepoDialog> {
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
            TvTextField(
              controller: _urlCtrl,
              autofocus: true,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: context.l10n.repoUrl,
                hintText: context.l10n.repoUrlOrShortcodeHint,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              context.l10n.pasteACloudStreamRepositoryURL,
              style: AppText.caption,
            ),
          ],
        ),
      ),
      actions: [
        TvListFocusable(
          onTap: () => Navigator.of(context).pop(),
          semanticLabel: context.l10n.cancel,
          child: ExcludeSemantics(
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(
                context.l10n.cancel,
                style: AppText.body.copyWith(color: AppColors.textSecondary),
              ),
            ),
          ),
        ),
        TvListFocusable(
          onTap: _submit,
          semanticLabel: context.l10n.navTabsAdd,
          child: ExcludeSemantics(
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: _submit,
              child: Text(context.l10n.navTabsAdd),
            ),
          ),
        ),
      ],
    );
  }
}
