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
  int _tab = 0;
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
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 48, 16),
                child: Row(
                  children: [
                    const TvBackButton(),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        context.l10n.zangetsuProviders,
                        style: AppText.largeTitle,
                      ),
                    ),
                  ],
                ),
              ),
              // Tabs and search on separate rows so D-pad up from the list
              // lands on search (focus only — no IME until OK), then up again
              // to the tabs / Back. Sharing one row made search steal focus
              // geometrically from the first source row.
              Padding(
                padding: const EdgeInsets.fromLTRB(40, 0, 40, 12),
                child: Row(
                  children: [
                    _ZTvTabChip(
                      title: context.l10n.installed,
                      selected: _tab == 0,
                      autofocus: true,
                      onTap: () => setState(() => _tab = 0),
                    ),
                    const SizedBox(width: 12),
                    _ZTvTabChip(
                      title: context.l10n.repositories,
                      selected: _tab == 1,
                      onTap: () => setState(() => _tab = 1),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(40, 0, 40, 16),
                child: SourcesSearchField(
                  controller: _searchCtrl,
                  onChanged: (q) => setState(() => _query = q),
                ),
              ),
              // Add-repo lives ABOVE the list (not as a ListView sibling after
              // a tall nested Column). Directional focus otherwise skips the
              // nested repo rows and jumps straight to Add repo at the bottom.
              if (_tab == 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(40, 0, 40, 12),
                  child: TvListFocusable(
                    onTap: _showAddRepoDialog,
                    semanticLabel: context.l10n.addRepo,
                    child: ExcludeSemantics(
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 14,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.add, color: AppColors.accent, size: 18),
                            const SizedBox(width: 8),
                            Text(
                              context.l10n.addRepo,
                              style: AppText.headline.copyWith(
                                color: AppColors.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: _tab == 0
                    ? _ZTvInstalledList(query: _query)
                    : _ZTvReposList(query: _query),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Focusable 2-tab switcher chip for TV — D-pad-friendly stand-in for a
/// [TabBar]. A selected chip shows the accent highlight even when it isn't
/// currently focused, so the active zone stays legible after focus moves
/// down into the content.
class _ZTvTabChip extends StatelessWidget {
  const _ZTvTabChip({
    required this.title,
    required this.selected,
    required this.onTap,
    this.autofocus = false,
  });

  final String title;
  final bool selected;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      // Poster-style white outline; no scale so ListView/row clip won't shave it.
      variant: TvFocusVariant.float,
      scale: 1.0,
      // Match the stadium chip (r=20) so the ring hugs the pill ends.
      borderRadius: 20,
      autofocus: autofocus,
      onTap: onTap,
      semanticLabel: title,
      // Excluded — semanticLabel above already announces the tab name.
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.18)
                : AppColors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? AppColors.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Text(
            title,
            style: AppText.headline.copyWith(
              color: selected ? AppColors.accent : AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Lifted verbatim (JS-only slice) from sources_screen_tv.dart — Installed.
// ---------------------------------------------------------------------------

/// One line of the lazy Installed list: a repo's group header, or one of its
/// provider rows.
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

/// A provider row, with its place in the group's rounded card.
class _ZTvProviderLine extends _ZTvInstalledLine {
  const _ZTvProviderLine(this.entry, {required this.first, required this.last});

  final ProviderRegistryEntry entry;

  /// First and last row of the group's card (rounded corners, divider).
  final bool first;
  final bool last;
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
      for (var i = 0; i < rows.length; i++) {
        lines.add(
          _ZTvProviderLine(rows[i], first: i == 0, last: i == rows.length - 1),
        );
      }
    }
    return lines;
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SourcesBloc, SourcesState>(
      buildWhen: (a, b) => a.installed != b.installed || a.repos != b.repos,
      builder: (context, state) {
        final lines = _lines(context, state);
        return ListView.builder(
          // Clipped, so rows scrolled up never cover Back and the title;
          // the top inset leaves room for the focused row's outline.
          clipBehavior: Clip.hardEdge,
          padding: const EdgeInsets.fromLTRB(40, 8, 40, 48),
          // Rows a little past the screen edge are ready before the D-pad
          // reaches them.
          cacheExtent: 400,
          itemCount: lines.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              if (lines.isNotEmpty) return const LockedSourcesBanner();
              return Column(
                children: [
                  const LockedSourcesBanner(),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: EmptyState(
                      icon: Icons.dns_rounded,
                      message: widget.query.trim().isEmpty
                          ? context.l10n.noProvidersInstalled
                          : context.l10n.noInstalledProvidersMatchQuery(
                              widget.query.trim(),
                            ),
                    ),
                  ),
                ],
              );
            }
            return switch (lines[i - 1]) {
              final _ZTvGroupHeaderLine h => _header(h),
              final _ZTvProviderLine p => _row(p, state),
            };
          },
        );
      },
    );
  }

  /// A group header; OK folds or opens the group.
  Widget _header(_ZTvGroupHeaderLine h) {
    final open = !_collapsed.contains(h.key) || widget.query.trim().isNotEmpty;
    return Padding(
      padding: EdgeInsets.only(top: h.first ? 0 : 18),
      child: TvListFocusable(
        onTap: () => setState(() {
          if (!_collapsed.remove(h.key)) _collapsed.add(h.key);
        }),
        semanticLabel: '${h.title}, ${h.count} installed',
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
            child: Row(
              children: [
                Icon(
                  open ? Icons.expand_more : Icons.chevron_right,
                  color: AppColors.textTertiary,
                  size: 20,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    h.title.toUpperCase(),
                    style: AppText.overline.copyWith(
                      color: AppColors.textTertiary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '${h.count}',
                  style: AppText.overline.copyWith(
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A provider row drawn as its slice of the group's rounded card.
  Widget _row(_ZTvProviderLine p, SourcesState state) {
    const r = Radius.circular(14);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(
          top: p.first ? r : Radius.zero,
          bottom: p.last ? r : Radius.zero,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!p.first)
            const Divider(
              height: 0.5,
              thickness: 0.5,
              color: AppColors.hairline,
            ),
          _ZTvInstalledRow(entry: p.entry, state: state),
        ],
      ),
    );
  }
}

/// One installed JS provider row. Each action (update / enable toggle /
/// settings / remove) is an independent [TvFocusable] so the D-pad can
/// reach them independently.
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

    return _ZRowFocusHalo(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 6, 8),
        child: Row(
          children: [
            // The repo manifest's `logo`, falling back to the install-time
            // snapshot. Letter tile when neither has one.
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 14),
              child: SourceIconTile(size: 38, name: name, icon: logo),
            ),
            // Source name + meta (non-interactive label).
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: AppText.headline.copyWith(fontSize: 15),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    style: AppText.caption.copyWith(
                      color: hasUpdate ? AppColors.accent : null,
                    ),
                  ),
                ],
              ),
            ),
            // Update button — present only when a newer version is available.
            if (hasUpdate)
              TvListFocusable(
                onTap: () =>
                    context.read<SourcesBloc>().add(SourceUpdated(_key)),
                semanticLabel: '$name, update to v$newVersion',
                child: Tooltip(
                  message: 'Update to v$newVersion',
                  child: Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(
                      Icons.download_rounded,
                      size: 20,
                      color: AppColors.accent,
                    ),
                  ),
                ),
              ),
            // Enable / disable switch — OK flips the toggle.
            TvListFocusable(
              onTap: () => context.read<SourcesBloc>().add(
                SourceEnabledToggled(_key, enabled: !entry.enabled),
              ),
              variant: TvFocusVariant.none,
              semanticLabel: '$name, ${entry.enabled ? 'on' : 'off'}',
              // Excluded — the Switch's own "toggled" semantics would
              // otherwise double-announce the on/off state above.
              child: ExcludeSemantics(
                child: Switch.adaptive(
                  value: entry.enabled,
                  activeThumbColor: AppColors.accent,
                  onChanged: (v) => context.read<SourcesBloc>().add(
                    SourceEnabledToggled(_key, enabled: v),
                  ),
                ),
              ),
            ),
            // Settings gear — OK pushes SourceSettingsScreen.
            TvListFocusable(
              onTap: () => Navigator.of(context).push(
                SettingsContainerExpandRoute<void>(
                  builder: (_) => SourceSettingsScreen(
                    sourceId: entry.name,
                    repoUrl: entry.originRepoUrl,
                    displayName: name,
                  ),
                ),
              ),
              semanticLabel: '$name, settings',
              child: const Padding(
                padding: EdgeInsets.all(8),
                child: Icon(
                  Icons.tune_rounded,
                  size: 20,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            // Remove button — non-bundled sources only, OK shows confirm.
            if (!bundled)
              TvListFocusable(
                onTap: () => _confirmRemove(context),
                semanticLabel: '$name, remove',
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(
                    Icons.delete_outline_rounded,
                    size: 20,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Row-level focus halo for [_ZTvInstalledRow]. Wraps the whole row and
/// tints + outlines it whenever any control inside holds focus, so the
/// source you're acting on is obvious alongside the per-control highlight.
class _ZRowFocusHalo extends StatefulWidget {
  const _ZRowFocusHalo({required this.child});
  final Widget child;

  @override
  State<_ZRowFocusHalo> createState() => _ZRowFocusHaloState();
}

class _ZRowFocusHaloState extends State<_ZRowFocusHalo> {
  bool _hasFocus = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) {
        if (f != _hasFocus) setState(() => _hasFocus = f);
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            if (_hasFocus)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.accent.withValues(alpha: 0.10),
                      border: Border.all(
                        color: AppColors.accent.withValues(alpha: 0.55),
                        width: 2,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Lifted verbatim from sources_screen_tv.dart — Repos content.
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
              () => Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  context.l10n.noSourcesInThisRepoYet,
                  textAlign: TextAlign.center,
                  style: AppText.caption,
                ),
              )
            else if (open)
              // A live search also filters by name/lang.
              for (final source in repo.sources.where(
                (s) =>
                    (!s.nsfw || nsfw()) &&
                    sourceSearchMatches(query, s.name, s.lang),
              ))
                () {
                  final key = ProviderRegistry.providerKey(repo.url, source.id);
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Divider(
                        height: 0.5,
                        thickness: 0.5,
                        color: AppColors.hairline,
                      ),
                      _ZTvRepoSourceRow(
                        repo: repo,
                        source: source,
                        installed: installedKeys.contains(key),
                        hasUpdate: updatableKeys.contains(key),
                      ),
                    ],
                  );
                },
          ];
          lines.add(
            () => _slice(
              _ZTvRepoHeader(
                repo: repo,
                updateCount: updateCount,
                expanded: open,
                onToggle: () => setState(() {
                  if (!_collapsed.remove(repo.url)) _collapsed.add(repo.url);
                }),
              ),
              first: true,
              last: rows.isEmpty,
            ),
          );
          for (var i = 0; i < rows.length; i++) {
            lines.add(
              () => _slice(rows[i](), first: false, last: i == rows.length - 1),
            );
          }
        }
        return TvRowListNav(
          child: ListView.builder(
            // Clipped, so rows scrolled up never cover Back and the title;
            // the top inset leaves room for the focused row's outline.
            clipBehavior: Clip.hardEdge,
            padding: const EdgeInsets.fromLTRB(40, 8, 40, 48),
            cacheExtent: 400,
            itemCount: lines.length + 1,
            itemBuilder: (context, i) {
              if (i > 0) return lines[i - 1]();
              if (repos.isNotEmpty) return const LockedSourcesBanner();
              return Column(
                children: [
                  const LockedSourcesBanner(),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: EmptyState(
                      icon: Icons.cloud_off_rounded,
                      message: searching
                          ? context.l10n.noProvidersMatchQuery(query.trim())
                          : context.l10n.noReposAddedYetPress(
                              context.l10n.addRepo,
                            ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  /// One part of a repo's rounded card: top corners on the header, bottom
  /// corners and the gap below on the last part.
  Widget _slice(Widget child, {required bool first, required bool last}) {
    const r = Radius.circular(14);
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 16 : 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(
            top: first ? r : Radius.zero,
            bottom: last ? r : Radius.zero,
          ),
        ),
        child: child,
      ),
    );
  }
}

/// A repo's header on the Repositories tab: its name and source count (OK
/// folds or opens its rows) over Refresh, Update all and Remove.
class _ZTvRepoHeader extends StatelessWidget {
  const _ZTvRepoHeader({
    required this.repo,
    required this.updateCount,
    required this.expanded,
    required this.onToggle,
  });

  final ProviderRepo repo;

  /// Installed sources of this repo with a newer version available.
  final int updateCount;

  /// Whether the repo's rows are shown.
  final bool expanded;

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
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TvListFocusable(
            onTap: onToggle,
            semanticLabel:
                '${repo.displayName}, ${repo.sources.length} sources',
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                child: Row(
                  children: [
                    Icon(
                      expanded ? Icons.expand_more : Icons.chevron_right,
                      color: AppColors.textSecondary,
                      size: 22,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            repo.displayName,
                            style: AppText.headline,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            updateCount > 0
                                ? '${repo.sources.length} sources · '
                                      '$updateCount update${updateCount == 1 ? '' : 's'}'
                                : '${repo.sources.length} sources',
                            style: AppText.caption.copyWith(
                              color: updateCount > 0
                                  ? AppColors.accent
                                  : AppColors.textTertiary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                TvListFocusable(
                  onTap: () =>
                      context.read<SourcesBloc>().add(RepoRefreshed(repo.url)),
                  semanticLabel: '${repo.displayName}, refresh',
                  child: ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Text(
                        context.l10n.refresh,
                        style: AppText.caption.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
                if (updateCount > 0)
                  TvListFocusable(
                    onTap: () =>
                        context.read<SourcesBloc>().add(RepoUpdated(repo.url)),
                    semanticLabel:
                        '${repo.displayName}, update all ($updateCount)',
                    child: ExcludeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Text(
                          context.l10n.updateAllCount(updateCount),
                          style: AppText.caption.copyWith(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                TvListFocusable(
                  onTap: () => _removeRepo(context),
                  semanticLabel: '${repo.displayName}, remove',
                  child: ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Text(
                        context.l10n.removeDownloadTooltip,
                        style: AppText.caption.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One repo source row. The action button (Install / Update / Uninstall) is
/// a single [TvFocusable] — D-pad OK fires the same bloc event as the phone.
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 14),
            child: SourceIconTile(
              size: 38,
              name: source.name,
              icon: ProviderReposRegistry.resolveLogoUrl(repo, source),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        source.name,
                        style: AppText.headline.copyWith(fontSize: 15),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (source.nsfw) ...[
                      const SizedBox(width: 8),
                      _ZNsfwBadge(),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${source.lang} • v${source.version}',
                  style: AppText.caption,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (installed && hasUpdate) ...[
            TvActionChip(
              label: context.l10n.update,
              icon: Icons.download_rounded,
              onTap: () => context.read<SourcesBloc>().add(SourceUpdated(_key)),
              semanticLabel: '${source.name}, update',
            ),
            // Keep uninstall reachable: with only the Update chip, a source
            // that had an update could not be removed with the remote.
            const SizedBox(width: 8),
            TvActionChip(
              label: context.l10n.uninstall,
              emphasized: false,
              onTap: () => _uninstall(context),
              semanticLabel: '${source.name}, uninstall',
            ),
          ] else if (installed)
            TvActionChip(
              label: context.l10n.installed,
              emphasized: false,
              onTap: () => _uninstall(context),
              semanticLabel: '${source.name}, uninstall',
            )
          else
            TvActionChip(
              label: context.l10n.install,
              onTap: () => context.read<SourcesBloc>().add(
                SourceInstalled(repo: repo, source: source),
              ),
              semanticLabel: '${source.name}, install',
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Lifted verbatim from sources_screen_tv.dart — TV confirm dialog.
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
// Lifted verbatim from sources_screen_tv.dart — TV Add-repo dialog.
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

/// Small context.l10n.nsfw chip shown next to a source flagged 18+ in its manifest.
class _ZNsfwBadge extends StatelessWidget {
  const _ZNsfwBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.5)),
      ),
      child: Text(
        context.l10n.nsfw,
        style: AppText.overline.copyWith(
          color: AppColors.accent,
          fontWeight: FontWeight.w700,
          fontSize: 9,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}
