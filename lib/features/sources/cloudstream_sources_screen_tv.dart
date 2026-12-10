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
  int _tab = 0;
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _showAddCsRepoDialog() async {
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
                  ? context.l10n.repoAdded
                  : context.l10n.repoAddedWithSourcesAvailable(count),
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
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.failedToAddRepo('$e'))),
        );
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
    return Scaffold(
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
                      context.l10n.cloudStream,
                      style: AppText.largeTitle,
                    ),
                  ),
                ],
              ),
            ),
            // Tabs and search on separate rows — see zangetsu_sources_screen_tv.
            Padding(
              padding: const EdgeInsets.fromLTRB(40, 0, 40, 12),
              child: Row(
                children: [
                  _CsTvTabChip(
                    title: context.l10n.installed,
                    selected: _tab == 0,
                    autofocus: true,
                    onTap: () => setState(() => _tab = 0),
                  ),
                  const SizedBox(width: 12),
                  _CsTvTabChip(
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
            // Add-repo above the list — see zangetsu_sources_screen_tv.
            if (_tab == 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(40, 0, 40, 12),
                child: TvListFocusable(
                  onTap: _showAddCsRepoDialog,
                  semanticLabel: context.l10n.addCSRepo,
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
                            context.l10n.addCSRepo,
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
                  ? _CsScreenTvInstalledList(query: _query)
                  : _CsScreenTvReposList(query: _query),
            ),
          ],
        ),
      ),
    );
  }
}

/// Focusable 2-tab switcher chip for TV — D-pad-friendly stand-in for a
/// [TabBar]. A selected chip shows the accent highlight even when it isn't
/// currently focused, so the active zone stays legible after focus moves
/// down into the content.
class _CsTvTabChip extends StatelessWidget {
  const _CsTvTabChip({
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
      variant: TvFocusVariant.float,
      scale: 1.0,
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
// Lifted verbatim (CS-only slice) from sources_screen_tv.dart — Installed.
// Mirrors _TvCsInstalledGroupList / _TvCsInstalledGroup / _TvCsSourceRow.
// ---------------------------------------------------------------------------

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

/// An installed source row, with its place in the group's rounded card.
class _CsTvSourceLine extends _CsTvInstalledLine {
  const _CsTvSourceLine(this.source, {required this.first, required this.last});

  /// The installed source this row shows.
  final CloudStreamProvider source;

  /// First row of the group's card (top corners, no divider above).
  final bool first;

  /// Last row of the group's card (bottom corners).
  final bool last;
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
  /// Repo urls of the groups folded shut.
  final Set<String> _collapsed = {};

  /// The rows in order: each repo group (search keeps only matching sources
  /// and drops groups left with none) as a header followed by its sources,
  /// unless the group is folded.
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
      if (_collapsed.contains(g.url)) continue;
      for (var i = 0; i < sources.length; i++) {
        lines.add(
          _CsTvSourceLine(
            sources[i],
            first: i == 0,
            last: i == sources.length - 1,
          ),
        );
      }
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
      builder: (context, activeId) => ListView.builder(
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
            final query = widget.query.trim();
            return Column(
              children: [
                const LockedSourcesBanner(),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: EmptyState(
                    icon: Icons.dns_rounded,
                    message: query.isEmpty
                        ? context.l10n.noCloudStreamSourcesInstalled
                        : 'No installed sources match "$query".',
                  ),
                ),
              ],
            );
          }
          return switch (lines[i - 1]) {
            final _CsTvInstalledHeaderLine h => _header(h),
            final _CsTvSourceLine s => _row(s, activeId, icons),
          };
        },
      ),
    );
  }

  /// A group header; OK folds or opens the group.
  Widget _header(_CsTvInstalledHeaderLine h) {
    final open = !_collapsed.contains(h.key);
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

  /// A source row drawn as its slice of the group's rounded card.
  Widget _row(_CsTvSourceLine s, String activeId, Map<String, String> icons) {
    const r = Radius.circular(14);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(
          top: s.first ? r : Radius.zero,
          bottom: s.last ? r : Radius.zero,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!s.first)
            const Divider(
              height: 0.5,
              thickness: 0.5,
              color: AppColors.hairline,
            ),
          _CsScreenTvSourceRow(
            source: s.source,
            activeId: activeId,
            icon: icons[s.source.sourceId],
          ),
        ],
      ),
    );
  }
}

/// One installed CS source row: tapping the name sets the active source,
/// a separate TvFocusable toggles enable/disable, and a gear opens settings.
class _CsScreenTvSourceRow extends StatelessWidget {
  const _CsScreenTvSourceRow({
    required this.source,
    required this.activeId,
    this.icon,
  });

  final CloudStreamProvider source;
  final String activeId;

  /// Icon url from the repo catalog, looked up once by the list.
  final String? icon;

  @override
  Widget build(BuildContext context) {
    final manager = sl<CloudStreamManager>();
    final enabled = manager.isEnabled(source.sourceId);
    final active = source.sourceId == activeId;
    final nameColor = !enabled
        ? AppColors.textSecondary
        : active
        ? AppColors.accent
        : AppColors.textPrimary;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 6, 8),
      child: Row(
        children: [
          // Row body — OK sets this as the active source.
          Expanded(
            child: TvListFocusable(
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
              semanticLabel: active
                  ? '${source.displayName}, active'
                  : '${source.displayName}, set active source',
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 4, 8, 4),
                  child: Row(
                    children: [
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 14),
                        child: SourceIconTile(
                          size: 38,
                          name: source.displayName,
                          icon: icon,
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              source.displayName,
                              style: AppText.headline.copyWith(
                                fontSize: 15,
                                color: nameColor,
                                fontWeight: active ? FontWeight.w600 : null,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              context.l10n.cloudstream,
                              style: AppText.caption,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Enable/disable toggle — OK flips the state.
          TvListFocusable(
            onTap: () => manager.setEnabled(source.sourceId, !enabled),
            semanticLabel: '${source.displayName}, ${enabled ? 'on' : 'off'}',
            // Excluded — the Switch's own "toggled" semantics would
            // otherwise double-announce the on/off state above.
            child: ExcludeSemantics(
              child: Switch.adaptive(
                value: enabled,
                activeThumbColor: AppColors.accent,
                onChanged: (v) => manager.setEnabled(source.sourceId, v),
              ),
            ),
          ),
          // Settings gear.
          TvListFocusable(
            onTap: () => Navigator.of(context).push(
              SettingsContainerExpandRoute<void>(
                builder: (_) => SourceSettingsScreen(
                  sourceId: source.sourceId,
                  repoUrl: '',
                  displayName: source.displayName,
                ),
              ),
            ),
            semanticLabel: '${source.displayName}, settings',
            child: const Padding(
              padding: EdgeInsets.all(8),
              child: Icon(
                Icons.tune_rounded,
                size: 20,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Lifted verbatim from sources_screen_tv.dart — _TvCloudStreamContent (repo
// catalog list) + _TvCsRepoSection + _TvCsPluginRow.
// ---------------------------------------------------------------------------

/// One line of the lazy Repositories list: a repo's header, a status line
/// (loading / nothing to install), or one catalog plugin row.
sealed class _CsTvRepoLine {
  const _CsTvRepoLine();
}

/// A repo header: name, install counts, update / check / remove actions. It
/// is the top of the repo's rounded card.
class _CsTvRepoHeaderLine extends _CsTvRepoLine {
  const _CsTvRepoHeaderLine({
    required this.group,
    required this.title,
    required this.subtitle,
    required this.updates,
    required this.isOther,
    required this.hasBody,
  });

  /// The repo (search may hand a filtered copy).
  final CsRepoGroup group;

  /// Repo name, or "CloudStream" when it has none.
  final String title;

  /// "x of y installed • owner" style line under the title.
  final String subtitle;

  /// Updates waiting for this repo's plugins.
  final List<CsUpdate> updates;

  /// True for the synthetic "Other" group (sources from no known repo).
  final bool isOther;

  /// False when the repo is folded: the header is then the whole card.
  final bool hasBody;
}

/// The catalog is empty: a spinner while it loads, else a "nothing to
/// install" note. Always the last line of its card.
class _CsTvRepoStatusLine extends _CsTvRepoLine {
  const _CsTvRepoStatusLine({required this.loading});

  /// True while the repo's catalog is being fetched.
  final bool loading;
}

/// One catalog plugin row, with a hairline above it.
class _CsTvPluginLine extends _CsTvRepoLine {
  const _CsTvPluginLine({
    required this.plugin,
    required this.repoUrl,
    required this.isOther,
    required this.last,
  });

  /// The plugin this row shows.
  final CsPluginMeta plugin;

  /// Repo the plugin installs from (empty for the "Other" group).
  final String repoUrl;

  /// True in the synthetic "Other" group, which has no updates.
  final bool isOther;

  /// Last row of the repo's card (bottom corners and the gap below).
  final bool last;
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
          isOther: isOther,
          hasBody: open,
        ),
      );
      if (!open) continue;
      if (catalog.isEmpty) {
        lines.add(_CsTvRepoStatusLine(loading: _fetching.contains(group.url)));
        continue;
      }
      for (var i = 0; i < catalog.length; i++) {
        lines.add(
          _CsTvPluginLine(
            plugin: catalog[i],
            repoUrl: group.url,
            isOther: isOther,
            last: i == catalog.length - 1,
          ),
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
    return TvRowListNav(
      child: ListView.builder(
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
                    icon: Icons.cloud_outlined,
                    message: searching
                        ? context.l10n.noExtensionsMatchQuery(query.trim())
                        : context.l10n.noCloudStreamReposAddedYetPress(
                            context.l10n.addCSRepo,
                          ),
                  ),
                ),
              ],
            );
          }
          return switch (lines[i - 1]) {
            final _CsTvRepoHeaderLine h => _header(h),
            final _CsTvRepoStatusLine s => _status(s),
            final _CsTvPluginLine p => _pluginRow(p),
          };
        },
      ),
    );
  }

  /// A slice of a repo's rounded card: [top] / [bottom] round those corners,
  /// and the card's last slice keeps the gap below the card.
  Widget _cardSlice({
    required bool top,
    required bool bottom,
    required Widget child,
  }) {
    const r = Radius.circular(14);
    return Padding(
      padding: EdgeInsets.only(bottom: bottom ? 16 : 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(
            top: top ? r : Radius.zero,
            bottom: bottom ? r : Radius.zero,
          ),
        ),
        child: child,
      ),
    );
  }

  /// A repo header: full-width fold target plus the update / check / remove
  /// actions — see zangetsu_sources_screen_tv.
  Widget _header(_CsTvRepoHeaderLine h) {
    final group = h.group;
    final title = h.title;
    final subtitle = h.subtitle;
    final updates = h.updates;
    final open = !_collapsed.contains(group.url);
    return _cardSlice(
      top: true,
      bottom: !h.hasBody,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TvListFocusable(
              onTap: () => setState(() {
                if (!_collapsed.remove(group.url)) _collapsed.add(group.url);
              }),
              semanticLabel: '$title, $subtitle',
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                  child: Row(
                    children: [
                      Icon(
                        open ? Icons.expand_more : Icons.chevron_right,
                        color: AppColors.textSecondary,
                        size: 22,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: AppText.headline,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              subtitle,
                              style: AppText.caption.copyWith(
                                color: AppColors.textTertiary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!h.isOther || updates.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (updates.isNotEmpty)
                      TvListFocusable(
                        onTap: () => _applyUpdates(group),
                        semanticLabel:
                            '$title, apply ${updates.length == 1 ? context.l10n.oneUpdate : '${updates.length} updates'}',
                        child: ExcludeSemantics(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.accent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              updates.length == 1
                                  ? context.l10n.oneUpdate
                                  : '${updates.length} updates',
                              style: AppText.caption.copyWith(
                                color: AppColors.accent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (group.url.isNotEmpty)
                      TvListFocusable(
                        onTap: () => _checkUpdates(group),
                        semanticLabel: '$title, check updates',
                        child: ExcludeSemantics(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            child: Text(
                              context.l10n.checkUpdates,
                              style: AppText.caption.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (group.url.isNotEmpty)
                      TvListFocusable(
                        onTap: () => _removeRepo(group),
                        semanticLabel: '$title, remove repo',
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
      ),
    );
  }

  /// The empty-catalog line: a spinner while loading, else a note.
  Widget _status(_CsTvRepoStatusLine s) {
    return _cardSlice(
      top: false,
      bottom: true,
      child: s.loading
          ? Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.accent,
                  ),
                ),
              ),
            )
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                context.l10n.noInstallableSourcesFoundInThisRepo,
                textAlign: TextAlign.center,
                style: AppText.caption,
              ),
            ),
    );
  }

  /// A catalog plugin row with the hairline above it. Install state and the
  /// waiting update are looked up only for rows actually built.
  Widget _pluginRow(_CsTvPluginLine p) {
    final manager = sl<CloudStreamManager>();
    return _cardSlice(
      top: false,
      bottom: p.last,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 0.5, thickness: 0.5, color: AppColors.hairline),
          _CsScreenTvPluginRow(
            // Keyed so a row's busy state stays with its plugin when folding
            // a repo shifts the rows below.
            key: ValueKey('${p.repoUrl}|${p.plugin.internalName}'),
            plugin: p.plugin,
            repoUrl: p.repoUrl,
            installed: manager.isPluginInstalled(
              p.plugin.internalName,
              repoUrl: p.repoUrl,
            ),
            update: p.isOther
                ? null
                : manager.updateFor(p.plugin.internalName, p.repoUrl),
          ),
        ],
      ),
    );
  }
}

/// One CS plugin row with a single [TvFocusable] Install / Installed / Update
/// action button — mirrors the phone's [_CsScreenPluginRow].
class _CsScreenTvPluginRow extends StatefulWidget {
  const _CsScreenTvPluginRow({
    super.key,
    required this.plugin,
    required this.installed,
    this.repoUrl = '',
    this.update,
  });

  final CsPluginMeta plugin;
  final bool installed;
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
          SnackBar(
            content: Text(context.l10n.installedName(widget.plugin.name)),
          ),
        );
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.installFailed('$e'))),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _update() async {
    final upd = widget.update;
    if (upd == null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await sl<CloudStreamManager>().updatePlugin(upd, repoUrl: widget.repoUrl);
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.updatedName(widget.plugin.name))),
        );
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.updateFailed('$e'))),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uninstall() async {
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
          SnackBar(
            content: Text(context.l10n.uninstalledName(widget.plugin.name)),
          ),
        );
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.uninstallFailed('$e'))),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Read live from the manager (not the parent-computed widget.installed) so
    // this row's own setState after _install/_uninstall reflects the new state
    // immediately, even if the parent group hasn't rebuilt.
    final installed = sl<CloudStreamManager>().isPluginInstalled(
      widget.plugin.internalName,
      repoUrl: widget.repoUrl,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 14),
            child: SourceIconTile(
              size: 38,
              name: widget.plugin.name,
              icon: widget.plugin.iconUrl,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.plugin.name,
                  style: AppText.headline.copyWith(fontSize: 15),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(_meta, style: AppText.caption),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_busy)
            SizedBox(
              width: 80,
              height: 36,
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.accent,
                  ),
                ),
              ),
            )
          else if (installed && widget.update != null) ...[
            TvActionChip(
              label: 'Update → v${widget.update!.onlineVersion}',
              onTap: _update,
              semanticLabel:
                  '${widget.plugin.name}, update to v${widget.update!.onlineVersion}',
            ),
            // Keep uninstall reachable: with only the Update chip, a plugin
            // that had an update could not be removed with the remote.
            const SizedBox(width: 8),
            TvActionChip(
              label: context.l10n.uninstall,
              emphasized: false,
              onTap: _uninstall,
              semanticLabel: '${widget.plugin.name}, uninstall',
            ),
          ] else if (installed)
            TvActionChip(
              label: context.l10n.installed,
              emphasized: false,
              onTap: _uninstall,
              semanticLabel: '${widget.plugin.name}, uninstall',
            )
          else
            TvActionChip(
              label: context.l10n.install,
              onTap: _install,
              semanticLabel: '${widget.plugin.name}, install',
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
// Lifted verbatim from sources_screen_tv.dart — TV Add-CS-repo dialog.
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
