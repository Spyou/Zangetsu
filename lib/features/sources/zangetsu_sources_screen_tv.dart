// Zangetsu sources — TV (D-pad) UI.
part of 'zangetsu_sources_screen.dart';

// ---------------------------------------------------------------------------
// TV view
// ---------------------------------------------------------------------------

class _ZTvView extends StatefulWidget {
  const _ZTvView();

  @override
  State<_ZTvView> createState() => _ZTvViewState();
}

class _ZTvViewState extends State<_ZTvView> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _showAddRepoDialog() {
    final bloc = context.read<SourcesBloc>();
    return showDialog<void>(
      context: context,
      builder: (_) => _ZTvAddRepoDialog(bloc: bloc),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<SourcesBloc, SourcesState>(
      listenWhen: (a, b) =>
          b.notice != null &&
          (a.notice != b.notice || a.noticeSeq != b.noticeSeq),
      listener: (context, state) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(state.notice!)));
      },
      child: BlocBuilder<SourcesBloc, SourcesState>(
        buildWhen: (a, b) => a.installed != b.installed || a.repos != b.repos,
        builder: (context, state) {
          final on = state.installed.where((e) => e.enabled).length;
          return TvSourcesPage(
            icon: Icons.dns_rounded,
            tint: AppColors.accent,
            title: context.l10n.zangetsuProviders,
            subtitle: '$on of ${state.installed.length} on',
            search: _searchCtrl,
            onSearch: (q) => setState(() => _query = q),
            tabs: [
              TvSourcesTab(
                icon: Icons.download_done_rounded,
                label: context.l10n.installed,
                count: state.installed.length,
                help: 'Turn on or off, set up and remove your sources',
                body: _ZTvInstalledList(query: _query),
              ),
              TvSourcesTab(
                icon: Icons.cloud_outlined,
                label: context.l10n.repositories,
                count: state.repos.length,
                help: 'Install and update sources from your repositories',
                body: _ZTvReposList(query: _query),
              ),
            ],
            actions: [
              TvSourcesAction(
                icon: Icons.add_rounded,
                label: context.l10n.addRepo,
                help: context.l10n.pasteRepoIndexJsonUrlShort,
                onTap: _showAddRepoDialog,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// One line of the lazy Installed list: a group header, or a provider row.
sealed class _ZTvInstalledLine {
  const _ZTvInstalledLine();
}

/// A group header: the repo's name and how many of its providers are shown.
class _ZTvGroupHeaderLine extends _ZTvInstalledLine {
  const _ZTvGroupHeaderLine(
    this.key,
    this.title,
    this.count, {
    this.first = false,
  });

  /// Repo url the group stands for.
  final String key;

  /// Repo name shown in capitals.
  final String title;

  /// Number of providers in the group.
  final int count;

  /// True for the topmost group, which needs no gap above it.
  final bool first;
}

/// A provider row.
class _ZTvProviderLine extends _ZTvInstalledLine {
  const _ZTvProviderLine(this.entry);

  final ProviderRegistryEntry entry;
}

/// The Installed tab as ONE lazy list: group headers and provider rows are
/// built only as they scroll into view. With a hundred or more providers the
/// old nested columns built every row (switch, icons, focus halo) on each
/// change and every scroll step, which made the page crawl on a TV.
class _ZTvInstalledList extends StatefulWidget {
  const _ZTvInstalledList({this.query = ''});

  final String query;

  @override
  State<_ZTvInstalledList> createState() => _ZTvInstalledListState();
}

class _ZTvInstalledListState extends State<_ZTvInstalledList> {
  /// Repo urls of the groups folded shut.
  final Set<String> _collapsed = {};

  /// The rows in order, grouped by origin repo (built-in first, then repos
  /// by name), each group's providers by name.
  List<_ZTvInstalledLine> _lines(BuildContext context, SourcesState state) {
    final query = widget.query;
    final entries = state.installed
        .where(
          (e) => sourceSearchMatches(
            query,
            e.displayName.isNotEmpty ? e.displayName : e.name,
          ),
        )
        .toList();
    final groups = <String, List<ProviderRegistryEntry>>{};
    for (final e in entries) {
      final key = e.originRepoUrl.isEmpty ? kBundledRepoUrl : e.originRepoUrl;
      groups.putIfAbsent(key, () => []).add(e);
    }
    final repoByUrl = {for (final r in state.repos) r.url: r};
    String nameFor(String repoUrl) {
      if (repoUrl == kBundledRepoUrl) return context.l10n.builtIn;
      final repo = repoByUrl[repoUrl];
      if (repo != null) return repo.displayName;
      return groups[repoUrl]!
          .map((e) => e.displayName)
          .firstWhere((n) => n.isNotEmpty, orElse: () => repoUrl);
    }

    String shown(ProviderRegistryEntry e) =>
        (e.displayName.isNotEmpty ? e.displayName : e.name).toLowerCase();
    final keys = groups.keys.toList()
      ..sort((a, b) {
        if (a == kBundledRepoUrl) return -1;
        if (b == kBundledRepoUrl) return 1;
        return nameFor(a).toLowerCase().compareTo(nameFor(b).toLowerCase());
      });
    // A live search keeps every group open so its matches show.
    final searching = query.trim().isNotEmpty;
    final lines = <_ZTvInstalledLine>[];
    for (var g = 0; g < keys.length; g++) {
      final key = keys[g];
      final rows = groups[key]!..sort((a, b) => shown(a).compareTo(shown(b)));
      lines.add(
        _ZTvGroupHeaderLine(key, nameFor(key), rows.length, first: g == 0),
      );
      if (!searching && _collapsed.contains(key)) continue;
      lines.addAll(rows.map(_ZTvProviderLine.new));
    }
    return lines;
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SourcesBloc, SourcesState>(
      buildWhen: (a, b) => a.installed != b.installed || a.repos != b.repos,
      builder: (context, state) {
        final lines = _lines(context, state);
        return TvSourcesList(
          itemCount: lines.length,
          emptyIcon: Icons.dns_rounded,
          emptyMessage: widget.query.trim().isEmpty
              ? context.l10n.noProvidersInstalled
              : context.l10n.noInstalledProvidersMatchQuery(
                  widget.query.trim(),
                ),
          itemBuilder: (context, i) => switch (lines[i]) {
            final _ZTvGroupHeaderLine h => _header(h),
            final _ZTvProviderLine p => _ZTvInstalledRow(
              entry: p.entry,
              state: state,
            ),
          },
        );
      },
    );
  }

  /// A group header; OK folds or opens the group.
  Widget _header(_ZTvGroupHeaderLine h) => TvSourceGroup(
    title: h.title,
    count: h.count,
    first: h.first,
    open: !_collapsed.contains(h.key) || widget.query.trim().isNotEmpty,
    semanticLabel: '${h.title}, ${h.count} installed',
    onToggle: () => setState(() {
      if (!_collapsed.remove(h.key)) _collapsed.add(h.key);
    }),
  );
}

/// One installed JS provider row: OK turns it on or off, and update, settings
/// and remove are to the right.
class _ZTvInstalledRow extends StatelessWidget {
  const _ZTvInstalledRow({required this.entry, required this.state});

  final ProviderRegistryEntry entry;
  final SourcesState state;

  String get _key =>
      ProviderRegistry.providerKey(entry.originRepoUrl, entry.name);

  Future<void> _confirmRemove(BuildContext context) async {
    final bloc = context.read<SourcesBloc>();
    final name = entry.displayName.isNotEmpty ? entry.displayName : entry.name;
    final ok = await _zTvConfirm(
      context,
      title: context.l10n.removeNameQuestion(name),
      body: context.l10n.theProviderWillBeRemovedFromYourInstalledSources,
      confirmLabel: context.l10n.removeDownloadTooltip,
    );
    if (!ok) return;
    bloc.add(SourceUninstalled(_key, displayName: name));
  }

  @override
  Widget build(BuildContext context) {
    final bundled = entry.isBundled;
    final name = entry.displayName.isNotEmpty ? entry.displayName : entry.name;
    final hasUpdate = state.hasUpdate(_key);
    final newVersion = state.manifestVersions[_key];
    final meta = hasUpdate
        ? 'repo • v${entry.version} → v$newVersion'
        : '${bundled ? 'built-in' : 'repo'} • v${entry.version}';
    // Manifest first, install-time snapshot as the offline fallback.
    final saved = entry.logoUrl;
    final logo = state.manifestLogos[_key] ?? (saved.isEmpty ? null : saved);

    final enabled = entry.enabled;
    return TvSourceRow(
      name: name,
      detail: meta,
      iconUrl: logo,
      isOn: enabled,
      dim: !enabled,
      help: enabled
          ? 'OK to turn it off. Right for more'
          : 'OK to turn it on. Right for more',
      semanticLabel: '$name, ${enabled ? 'on' : 'off'}',
      onTap: () => context.read<SourcesBloc>().add(
        SourceEnabledToggled(_key, enabled: !enabled),
      ),
      actions: [
        if (hasUpdate)
          TvSourceButton(
            label: context.l10n.update,
            accent: true,
            semanticLabel: '$name, update to v$newVersion',
            help: 'Update to v$newVersion',
            onTap: () => context.read<SourcesBloc>().add(SourceUpdated(_key)),
          ),
        TvSourceButton(
          icon: Icons.tune_rounded,
          semanticLabel: '$name, settings',
          help: 'Settings for $name',
          onTap: () => TvSettingsPanel.maybeOf(context)?.open(
            SourceSettingsScreen(
              sourceId: entry.name,
              repoUrl: entry.originRepoUrl,
              displayName: name,
            ),
          ),
        ),
        // Built-in sources can't be removed.
        if (!bundled)
          TvSourceButton(
            icon: Icons.delete_outline_rounded,
            semanticLabel: '$name, remove',
            help: 'Remove $name',
            onTap: () => _confirmRemove(context),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Repos content.
// ---------------------------------------------------------------------------

/// The Repositories tab as ONE lazy list: each repo's header, then its
/// source rows, built only as they scroll into view. A repo's whole
/// catalogue used to be one list item, so every row was built at once.
class _ZTvReposList extends StatefulWidget {
  const _ZTvReposList({this.query = ''});

  /// Live search query: filters the rows and keeps every repo open.
  final String query;

  @override
  State<_ZTvReposList> createState() => _ZTvReposListState();
}

class _ZTvReposListState extends State<_ZTvReposList> {
  /// Urls of the repos folded shut.
  final Set<String> _collapsed = {};

  @override
  Widget build(BuildContext context) {
    final query = widget.query;
    final searching = query.trim().isNotEmpty;
    return BlocBuilder<SourcesBloc, SourcesState>(
      buildWhen: (a, b) => a.repos != b.repos || a.installed != b.installed,
      builder: (context, state) {
        // Search: keep only repos with at least one matching source.
        final repos = !searching
            ? state.repos
            : [
                for (final r in state.repos)
                  if (r.sources.any(
                    (s) => sourceSearchMatches(query, s.name, s.lang),
                  ))
                    r,
              ];
        final installedKeys = state.installedKeys;
        final updatableKeys = state.updatableKeys;
        // Read only when an adult source is listed, as before the list
        // went lazy.
        bool? nsfwOn;
        bool nsfw() => nsfwOn ??= sl<PlaybackPrefs>().nsfwSources;
        final lines = <Widget Function()>[];
        for (final repo in repos) {
          final updateCount = repo.sources
              .where(
                (s) => updatableKeys.contains(
                  ProviderRegistry.providerKey(repo.url, s.id),
                ),
              )
              .length;
          final open = searching || !_collapsed.contains(repo.url);
          final rows = <Widget Function()>[
            if (open && repo.sources.isEmpty)
              () => TvSourceNote(context.l10n.noSourcesInThisRepoYet)
            else if (open)
              // A live search also filters by name/lang.
              for (final source in repo.sources.where(
                (s) =>
                    (!s.nsfw || nsfw()) &&
                    sourceSearchMatches(query, s.name, s.lang),
              ))
                () {
                  final key = ProviderRegistry.providerKey(repo.url, source.id);
                  return _ZTvRepoSourceRow(
                    repo: repo,
                    source: source,
                    installed: installedKeys.contains(key),
                    hasUpdate: updatableKeys.contains(key),
                  );
                },
          ];
          final first = lines.isEmpty;
          lines.add(
            () => _ZTvRepoHeader(
              repo: repo,
              updateCount: updateCount,
              expanded: open,
              first: first,
              onToggle: () => setState(() {
                if (!_collapsed.remove(repo.url)) _collapsed.add(repo.url);
              }),
            ),
          );
          lines.addAll(rows);
        }
        return TvSourcesList(
          itemCount: lines.length,
          emptyIcon: Icons.cloud_off_rounded,
          emptyMessage: searching
              ? context.l10n.noProvidersMatchQuery(query.trim())
              : context.l10n.noReposAddedYetPress(context.l10n.addRepo),
          itemBuilder: (context, i) => lines[i](),
        );
      },
    );
  }
}

/// A repo's header on the Repositories tab: its name and source count (OK
/// folds or opens its rows), with Update, Refresh and Remove to the right.
class _ZTvRepoHeader extends StatelessWidget {
  const _ZTvRepoHeader({
    required this.repo,
    required this.updateCount,
    required this.expanded,
    required this.first,
    required this.onToggle,
  });

  final ProviderRepo repo;

  /// Installed sources of this repo with a newer version available.
  final int updateCount;

  /// Whether the repo's rows are shown.
  final bool expanded;

  /// The topmost repo, which needs no gap above it.
  final bool first;

  /// Folds or opens the repo's rows.
  final VoidCallback onToggle;

  Future<void> _removeRepo(BuildContext context) async {
    final bloc = context.read<SourcesBloc>();
    final ok = await _zTvConfirm(
      context,
      title: context.l10n.removeRepo,
      body:
          context.l10n.alreadyInstalledSourcesFromRepoStay(repo.displayName) +
          context.l10n.youCanAddRepoBackLater,
      confirmLabel: context.l10n.removeDownloadTooltip,
    );
    if (!ok) return;
    bloc.add(RepoRemoved(repo.url, displayName: repo.displayName));
  }

  @override
  Widget build(BuildContext context) {
    final name = repo.displayName;
    final count = repo.sources.length;
    return TvSourceGroup(
      title: name,
      detail: '$count source${count == 1 ? '' : 's'}',
      open: expanded,
      first: first,
      semanticLabel: '$name, $count sources',
      onToggle: onToggle,
      actions: [
        if (updateCount > 0)
          TvSourceButton(
            label: context.l10n.updateAllCount(updateCount),
            accent: true,
            semanticLabel: '$name, update all ($updateCount)',
            help: 'Update everything from this repository',
            onTap: () => context.read<SourcesBloc>().add(RepoUpdated(repo.url)),
          ),
        TvSourceButton(
          icon: Icons.refresh_rounded,
          semanticLabel: '$name, refresh',
          help: context.l10n.checkUpdates,
          onTap: () => context.read<SourcesBloc>().add(RepoRefreshed(repo.url)),
        ),
        TvSourceButton(
          icon: Icons.delete_outline_rounded,
          semanticLabel: '$name, remove',
          help: context.l10n.removeRepo,
          onTap: () => _removeRepo(context),
        ),
      ],
    );
  }
}

/// One repo source row: OK installs or uninstalls it, with Update to the right
/// when there is one.
class _ZTvRepoSourceRow extends StatelessWidget {
  const _ZTvRepoSourceRow({
    required this.repo,
    required this.source,
    required this.installed,
    required this.hasUpdate,
  });

  final ProviderRepo repo;
  final RepoSource source;
  final bool installed;
  final bool hasUpdate;

  String get _key => ProviderRegistry.providerKey(repo.url, source.id);

  Future<void> _uninstall(BuildContext context) async {
    final bloc = context.read<SourcesBloc>();
    final ok = await _zTvConfirm(
      context,
      title: context.l10n.uninstallNameQuestion(source.name),
      body: context.l10n.theProviderWillBeRemovedFromYourInstalledSources,
      confirmLabel: context.l10n.uninstall,
    );
    if (!ok) return;
    bloc.add(SourceUninstalled(_key, displayName: source.name));
  }

  @override
  Widget build(BuildContext context) {
    final name = source.name;
    return TvSourceRow(
      name: name,
      detail: '${source.lang} • v${source.version}',
      iconUrl: ProviderReposRegistry.resolveLogoUrl(repo, source),
      nsfw: source.nsfw,
      value: installed ? context.l10n.installed : context.l10n.install,
      valueAccent: !installed,
      help: installed ? 'OK to uninstall $name' : 'OK to install $name',
      semanticLabel: '$name, ${installed ? 'uninstall' : 'install'}',
      onTap: installed
          ? () => _uninstall(context)
          : () => context.read<SourcesBloc>().add(
              SourceInstalled(repo: repo, source: source),
            ),
      actions: [
        if (installed && hasUpdate)
          TvSourceButton(
            label: context.l10n.update,
            accent: true,
            semanticLabel: '$name, update',
            help: 'Update to v${source.version}',
            onTap: () => context.read<SourcesBloc>().add(SourceUpdated(_key)),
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
Future<bool> _zTvConfirm(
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
// TV Add-repo dialog.
// ---------------------------------------------------------------------------

class _ZTvAddRepoDialog extends StatefulWidget {
  const _ZTvAddRepoDialog({required this.bloc});
  final SourcesBloc bloc;

  @override
  State<_ZTvAddRepoDialog> createState() => _ZTvAddRepoDialogState();
}

class _ZTvAddRepoDialogState extends State<_ZTvAddRepoDialog> {
  final _urlCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _urlCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      setState(() => _error = 'Enter a manifest URL.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final name = _nameCtrl.text.trim();
    final error = await widget.bloc.addRepo(
      url,
      customName: name.isEmpty ? null : name,
    );
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _loading = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(context.l10n.addRepo, style: AppText.headline),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // TvTextField: focus without opening IME; OK/Select shows the keyboard
          // (bare TextField autofocus eats the remote and often never shows IME on TV).
          TvTextField(
            controller: _nameCtrl,
            enabled: !_loading,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(
              labelText: context.l10n.customNameOptional,
              hintText: context.l10n.leaveBlankToUseTheRepoSOwnName,
            ),
          ),
          const SizedBox(height: 12),
          TvTextField(
            controller: _urlCtrl,
            autofocus: true,
            enabled: !_loading,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: context.l10n.manifestUrl,
              hintText: context.l10n.manifestUrlHint,
            ),
          ),
          const SizedBox(height: 10),
          Text(context.l10n.pasteRepoIndexJsonUrlShort, style: AppText.caption),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: AppText.caption.copyWith(color: AppColors.accent),
            ),
          ],
        ],
      ),
      actions: [
        TvListFocusable(
          onTap: _loading ? () {} : () => Navigator.of(context).pop(),
          semanticLabel: context.l10n.cancel,
          child: ExcludeSemantics(
            child: TextButton(
              onPressed: _loading ? null : () => Navigator.of(context).pop(),
              child: Text(
                context.l10n.cancel,
                style: AppText.body.copyWith(color: AppColors.textSecondary),
              ),
            ),
          ),
        ),
        TvListFocusable(
          onTap: _loading ? () {} : _submit,
          semanticLabel: context.l10n.navTabsAdd,
          child: ExcludeSemantics(
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: _loading ? null : _submit,
              child: _loading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Text(context.l10n.navTabsAdd),
            ),
          ),
        ),
      ],
    );
  }
}
