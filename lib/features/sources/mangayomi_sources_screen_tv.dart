// Mangayomi sources — TV (D-pad) UI.
part of 'mangayomi_sources_screen.dart';

// ---------------------------------------------------------------------------
// TV view
// ---------------------------------------------------------------------------

/// The Mangayomi sources page on TV: Back + title, Installed/Repositories
/// chips, search, then one lazy list per tab. All state and actions (install,
/// update, uninstall, settings, repositories, search, the video-only filter)
/// live in [host]; this widget only lays them out for the D-pad.
class _MangayomiTvView extends StatefulWidget {
  /// Creates the TV page for [host].
  const _MangayomiTvView({required this.host});

  /// The screen state that owns the data and runs every action.
  final _MangayomiSourcesScreenState host;

  @override
  State<_MangayomiTvView> createState() => _MangayomiTvViewState();
}

/// Holds the selected tab and builds the header, tabs, search and lists.
class _MangayomiTvViewState extends State<_MangayomiTvView> {
  /// 0 = Installed, 1 = Repositories.
  int _tab = 0;

  /// Shorthand for the owning screen state.
  _MangayomiSourcesScreenState get _host => widget.host;

  @override
  Widget build(BuildContext context) {
    final host = _host;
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
                  Expanded(child: Text('Mangayomi', style: AppText.largeTitle)),
                ],
              ),
            ),
            // Tabs and search on separate rows — see zangetsu_sources_screen_tv.
            Padding(
              padding: const EdgeInsets.fromLTRB(40, 0, 40, 12),
              child: Row(
                children: [
                  _MangayomiTvTabChip(
                    title: context.l10n.installed,
                    selected: _tab == 0,
                    autofocus: true,
                    onTap: () => setState(() => _tab = 0),
                  ),
                  const SizedBox(width: 12),
                  _MangayomiTvTabChip(
                    title: context.l10n.repositories,
                    selected: _tab == 1,
                    onTap: () => setState(() => _tab = 1),
                  ),
                  const Spacer(),
                  if (host._langPrefs != null)
                    TvFocusable(
                      scale: 1.04,
                      onTap: () => host._pickLanguages(true),
                      semanticLabel: context.l10n.languages,
                      child: ExcludeSemantics(
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.surface,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Icon(
                            Icons.language_rounded,
                            color: AppColors.accent,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(40, 0, 40, 16),
              child: SourcesSearchField(
                controller: host._search,
                hint: 'Search sources',
                onChanged: host._onSearch,
              ),
            ),
            // Add-repo above the list — see zangetsu_sources_screen_tv.
            if (_tab == 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(40, 0, 40, 12),
                child: TvListFocusable(
                  onTap: host._addRepository,
                  waitForKeyUp: true,
                  semanticLabel: 'Add repository',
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
                            'Add repository',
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
            Expanded(child: _tab == 0 ? _installedList() : _repositoriesList()),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Installed tab
  // -------------------------------------------------------------------------

  /// The Installed tab's lines: each repository's header, then its sources
  /// unless the group is folded (a live search keeps every group open).
  List<_MangayomiTvLine> _installedLines() {
    final host = _host;
    final groups = <Uri, List<InstalledMangayomiSource>>{};
    for (final item in host._visibleInstalled()) {
      groups.putIfAbsent(item.source.repository, () => []).add(item);
    }
    final lines = <_MangayomiTvLine>[];
    for (final group in groups.entries) {
      final rows = group.value;
      final open =
          !host._collapsedInstalledRepositories.contains(group.key) ||
          host._query.isNotEmpty;
      lines.add(
        _MangayomiTvGroupLine(
          group.key,
          rows.length,
          open: open,
          first: lines.isEmpty,
        ),
      );
      if (!open) continue;
      for (var i = 0; i < rows.length; i++) {
        lines.add(
          _MangayomiTvInstalledLine(
            rows[i].source,
            first: i == 0,
            last: i == rows.length - 1,
          ),
        );
      }
    }
    return lines;
  }

  /// The Installed tab as ONE lazy list of group headers and source rows,
  /// so only the rows on screen are built.
  Widget _installedList() {
    final host = _host;
    final lines = _installedLines();
    // Worked out once per build, not once per row.
    final updates = {for (final s in host._manager.updates) s.key: s};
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
                    icon: Icons.extension_outlined,
                    message: host._query.isEmpty
                        ? 'No installed sources match the selected filters.'
                        : 'No installed sources match "${host._search.text.trim()}".',
                  ),
                ),
              ],
            );
          }
          return switch (lines[i - 1]) {
            final _MangayomiTvGroupLine h => _groupHeader(h),
            final _MangayomiTvInstalledLine r => _installedRow(
              r,
              updates[r.source.key],
            ),
            // Only the Repositories list uses the other lines.
            _ => const SizedBox.shrink(),
          };
        },
      ),
    );
  }

  /// An installed group header; OK folds or opens the group.
  Widget _groupHeader(_MangayomiTvGroupLine h) {
    final host = _host;
    final title = _MangayomiSourcesScreenState._repositoryName(h.repository);
    return Padding(
      padding: EdgeInsets.only(top: h.first ? 0 : 18),
      child: TvListFocusable(
        onTap: () => setState(() {
          final folded = host._collapsedInstalledRepositories;
          if (!folded.remove(h.repository)) folded.add(h.repository);
        }),
        semanticLabel: '$title, ${h.count} installed',
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
            child: Row(
              children: [
                Icon(
                  h.open ? Icons.expand_more : Icons.chevron_right,
                  color: AppColors.textTertiary,
                  size: 20,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    title.toUpperCase(),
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

  /// An installed source row as its slice of the group's rounded card, with
  /// independent Update (when [update] exists), settings and uninstall
  /// buttons and a row halo while any of them has focus.
  Widget _installedRow(_MangayomiTvInstalledLine r, MangayomiSource? update) {
    final host = _host;
    final source = r.source;
    final Widget actions;
    if (host._loading.contains(source.key)) {
      actions = const _MangayomiTvBusy();
    } else {
      actions = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (update != null) ...[
            TvActionChip(
              label: 'Update → v${update.version}',
              onTap: () => host._install(
                source.key,
                () => host._manager.install(update),
              ),
              semanticLabel: '${source.name}, update to v${update.version}',
            ),
            const SizedBox(width: 8),
          ],
          TvListFocusable(
            onTap: () => host._openSettings(source),
            waitForKeyUp: true,
            semanticLabel: '${source.name}, settings',
            child: const Padding(
              padding: EdgeInsets.all(8),
              child: Icon(
                Icons.tune_rounded,
                size: 20,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          TvListFocusable(
            onTap: () => host._uninstall(source.key),
            waitForKeyUp: true,
            semanticLabel: '${source.name}, uninstall',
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
      );
    }
    const radius = Radius.circular(14);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(
          top: r.first ? radius : Radius.zero,
          bottom: r.last ? radius : Radius.zero,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!r.first)
            const Divider(
              height: 0.5,
              thickness: 0.5,
              color: AppColors.hairline,
            ),
          _MangayomiTvRowFocusHalo(
            child: host._sourceTile(source, iconSize: 38, trailing: actions),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Repositories tab
  // -------------------------------------------------------------------------

  /// The Repositories tab's lines: each repository's header, then (unless
  /// folded) its error, loading or empty note, or its matching sources.
  List<_MangayomiTvLine> _repositoryLines(Set<String> offered) {
    final host = _host;
    final searching = host._query.isNotEmpty;
    final lines = <_MangayomiTvLine>[];
    for (final repository in host._visibleRepositories(offered)) {
      final error = host._errors[repository];
      final allSources = host._manager.catalogueFor(repository);
      final open =
          !host._collapsedRepositories.contains(repository) || searching;
      lines.add(
        _MangayomiTvRepoHeaderLine(
          repository,
          host._repositorySummary(error, allSources),
          open: open,
        ),
      );
      if (!open) continue;
      if (error != null) {
        lines.add(_MangayomiTvRepoStatusLine(repository, error: error));
        continue;
      }
      if (host._refreshing && allSources.isEmpty) {
        lines.add(_MangayomiTvRepoStatusLine(repository, loading: true));
        continue;
      }
      final sources = [
        for (final source in allSources)
          if (host._sourceMatches(source, offered)) source,
      ];
      if (sources.isEmpty) {
        lines.add(_MangayomiTvRepoStatusLine(repository));
        continue;
      }
      for (var i = 0; i < sources.length; i++) {
        lines.add(
          _MangayomiTvCatalogueLine(sources[i], last: i == sources.length - 1),
        );
      }
    }
    return lines;
  }

  /// The Repositories tab as ONE lazy list: repository headers and catalogue
  /// rows are built only as they scroll into view.
  Widget _repositoriesList() {
    final host = _host;
    final lines = _repositoryLines(host._presentLangs());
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
                if (host._refreshing)
                  const Padding(
                    padding: EdgeInsets.all(48),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: EmptyState(
                      icon: host._query.isNotEmpty
                          ? Icons.search_off_rounded
                          : Icons.dns_rounded,
                      message: host._manager.repositories.isEmpty
                          ? 'No repositories added yet. Add one to browse sources.'
                          : host._query.isNotEmpty
                          ? 'No extensions match "${host._search.text.trim()}".'
                          : 'No Streaming repositories match the selected filters.',
                    ),
                  ),
              ],
            );
          }
          return switch (lines[i - 1]) {
            final _MangayomiTvRepoHeaderLine h => _repoHeader(h),
            final _MangayomiTvRepoStatusLine s => _repoStatus(s),
            final _MangayomiTvCatalogueLine c => _catalogueRow(c),
            // Only the Installed list uses the other lines.
            _ => const SizedBox.shrink(),
          };
        },
      ),
    );
  }

  /// A slice of a repository's rounded card: [top] / [bottom] round those
  /// corners, and the card's last slice keeps the gap below the card.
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

  /// A repository header: full-width fold target plus the check-for-updates
  /// and remove actions — see cloudstream_sources_screen_tv.
  Widget _repoHeader(_MangayomiTvRepoHeaderLine h) {
    final host = _host;
    final repository = h.repository;
    final title = _MangayomiSourcesScreenState._repositoryName(repository);
    return _cardSlice(
      top: true,
      bottom: !h.open,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TvListFocusable(
              onTap: () => setState(() {
                final folded = host._collapsedRepositories;
                if (!folded.remove(repository)) folded.add(repository);
              }),
              semanticLabel: '$title, ${h.subtitle}',
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      Icon(
                        h.open ? Icons.expand_more : Icons.chevron_right,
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
                              h.subtitle,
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
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _MangayomiTvTextAction(
                    label: context.l10n.checkUpdates,
                    semanticLabel: '$title, check updates',
                    onTap: () =>
                        host._refreshRepositories(repository: repository),
                  ),
                  _MangayomiTvTextAction(
                    label: context.l10n.remove,
                    semanticLabel: '$title, remove repository',
                    onTap: () => host._removeRepository(repository),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The card's note when it has no source rows: the load error with a
  /// Retry chip, a spinner while loading, or "no matching sources".
  Widget _repoStatus(_MangayomiTvRepoStatusLine s) {
    final host = _host;
    final Widget child;
    if (s.error != null) {
      child = Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Could not load repository',
                    style: AppText.headline.copyWith(fontSize: 15),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s.error.toString(),
                    style: AppText.caption,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TvActionChip(
              label: context.l10n.retry,
              onTap: () => host._refreshRepositories(repository: s.repository),
              semanticLabel:
                  '${_MangayomiSourcesScreenState._repositoryName(s.repository)}, retry',
            ),
          ],
        ),
      );
    } else if (s.loading) {
      child = Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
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
      );
    } else {
      child = Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Text(
          host._query.isEmpty
              ? 'No sources match the selected filters'
              : 'No matching sources',
          textAlign: TextAlign.center,
          style: AppText.caption,
        ),
      );
    }
    return _cardSlice(
      top: false,
      bottom: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 0.5, thickness: 0.5, color: AppColors.hairline),
          child,
        ],
      ),
    );
  }

  /// A catalogue source row with the hairline above it and its
  /// Install / Update + Uninstall / Installed chips.
  Widget _catalogueRow(_MangayomiTvCatalogueLine c) {
    final host = _host;
    return _cardSlice(
      top: false,
      bottom: c.last,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 0.5, thickness: 0.5, color: AppColors.hairline),
          host._sourceTile(
            c.source,
            iconSize: 38,
            trailing: _catalogueActions(c.source),
          ),
        ],
      ),
    );
  }

  /// The chips for one catalogue source: a spinner while busy; Update and
  /// Uninstall when a newer version is listed; Installed (OK uninstalls)
  /// when current; else Install.
  Widget _catalogueActions(MangayomiSource source) {
    final host = _host;
    if (host._loading.contains(source.key)) return const _MangayomiTvBusy();
    final installed = host._manager.get(source.key)?.source;
    void install() =>
        host._install(source.key, () => host._manager.install(source));
    if (installed == null) {
      return TvActionChip(
        label: context.l10n.install,
        onTap: install,
        semanticLabel: '${source.name}, install',
      );
    }
    if (mangayomiVersionIsNewer(source.version, installed.version)) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TvActionChip(
            label: 'Update → v${source.version}',
            onTap: install,
            semanticLabel: '${source.name}, update to v${source.version}',
          ),
          // Keep uninstall reachable next to Update, as CloudStream does.
          const SizedBox(width: 8),
          TvActionChip(
            label: context.l10n.uninstall,
            emphasized: false,
            onTap: () => host._uninstall(source.key),
            semanticLabel: '${source.name}, uninstall',
          ),
        ],
      );
    }
    return TvActionChip(
      label: context.l10n.installed,
      emphasized: false,
      onTap: () => host._uninstall(source.key),
      semanticLabel: '${source.name}, uninstall',
    );
  }
}

// ---------------------------------------------------------------------------
// List lines
// ---------------------------------------------------------------------------

/// One line of a lazy TV list: a header, a status note or a source row.
sealed class _MangayomiTvLine {
  /// Base constructor for the line kinds below.
  const _MangayomiTvLine();
}

/// Installed tab: a repository group header.
class _MangayomiTvGroupLine extends _MangayomiTvLine {
  /// A header for [repository] showing [count] sources.
  const _MangayomiTvGroupLine(
    this.repository,
    this.count, {
    required this.open,
    required this.first,
  });

  /// The repository the group stands for.
  final Uri repository;

  /// Number of sources shown in the group.
  final int count;

  /// False when the group is folded shut.
  final bool open;

  /// True for the topmost group, which needs no gap above it.
  final bool first;
}

/// Installed tab: one installed source, with its place in the group's card.
class _MangayomiTvInstalledLine extends _MangayomiTvLine {
  /// A row for [source].
  const _MangayomiTvInstalledLine(
    this.source, {
    required this.first,
    required this.last,
  });

  /// The installed source this row shows.
  final MangayomiSource source;

  /// First row of the group's card (top corners, no divider above).
  final bool first;

  /// Last row of the group's card (bottom corners).
  final bool last;
}

/// Repositories tab: a repository header, the top of its rounded card.
class _MangayomiTvRepoHeaderLine extends _MangayomiTvLine {
  /// A header for [repository] with [subtitle] under its name.
  const _MangayomiTvRepoHeaderLine(
    this.repository,
    this.subtitle, {
    required this.open,
  });

  /// The repository this header stands for.
  final Uri repository;

  /// Extension count and types, or "Failed to load".
  final String subtitle;

  /// False when folded: the header is then the whole card.
  final bool open;
}

/// Repositories tab: the card's note when it has no source rows. Always the
/// last line of its card.
class _MangayomiTvRepoStatusLine extends _MangayomiTvLine {
  /// A note for [repository]: [error] when set, else a spinner when
  /// [loading], else "no matching sources".
  const _MangayomiTvRepoStatusLine(
    this.repository, {
    this.error,
    this.loading = false,
  });

  /// The repository the note belongs to (Retry refreshes it).
  final Uri repository;

  /// Why the repository failed to load, if it did.
  final Object? error;

  /// True while the repository's catalogue is being fetched.
  final bool loading;
}

/// Repositories tab: one catalogue source row.
class _MangayomiTvCatalogueLine extends _MangayomiTvLine {
  /// A row for [source].
  const _MangayomiTvCatalogueLine(this.source, {required this.last});

  /// The catalogue source this row shows.
  final MangayomiSource source;

  /// Last row of the repository's card (bottom corners and the gap below).
  final bool last;
}

// ---------------------------------------------------------------------------
// Small widgets
// ---------------------------------------------------------------------------

/// Focusable tab chip for TV — D-pad-friendly stand-in for a [TabBar]. The
/// selected chip keeps its accent highlight after focus moves into the list.
class _MangayomiTvTabChip extends StatelessWidget {
  /// A chip labelled [title]; [onTap] selects its tab.
  const _MangayomiTvTabChip({
    required this.title,
    required this.selected,
    required this.onTap,
    this.autofocus = false,
  });

  /// Tab name.
  final String title;

  /// Whether this tab is the one shown.
  final bool selected;

  /// Selects this tab.
  final VoidCallback onTap;

  /// Whether the chip takes focus when the page opens.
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

/// A small focusable text action on a repository header (Check updates,
/// Remove).
class _MangayomiTvTextAction extends StatelessWidget {
  /// An action showing [label] that runs [onTap].
  const _MangayomiTvTextAction({
    required this.label,
    required this.semanticLabel,
    required this.onTap,
  });

  /// Visible text.
  final String label;

  /// What a screen reader announces.
  final String semanticLabel;

  /// Runs the action.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TvListFocusable(
      onTap: onTap,
      waitForKeyUp: true,
      semanticLabel: semanticLabel,
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            label,
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
        ),
      ),
    );
  }
}

/// The spinner shown in place of a row's buttons while it installs,
/// updates or uninstalls.
class _MangayomiTvBusy extends StatelessWidget {
  /// Creates the spinner.
  const _MangayomiTvBusy();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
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
    );
  }
}

/// Row-level focus halo for an installed row: tints and outlines the whole
/// row while any of its buttons has focus, so the source being acted on is
/// obvious alongside the button's own highlight.
class _MangayomiTvRowFocusHalo extends StatefulWidget {
  /// Wraps [child] in the halo.
  const _MangayomiTvRowFocusHalo({required this.child});

  /// The row.
  final Widget child;

  @override
  State<_MangayomiTvRowFocusHalo> createState() =>
      _MangayomiTvRowFocusHaloState();
}

/// Tracks whether focus is inside the row.
class _MangayomiTvRowFocusHaloState extends State<_MangayomiTvRowFocusHalo> {
  /// True while a control in the row has focus.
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

/// TV dialog for adding an anime repository: a TV text field and D-pad
/// Cancel / Add buttons. Pops the trimmed URL, or null on cancel.
class _MangayomiTvAddRepoDialog extends StatefulWidget {
  /// Creates the dialog.
  const _MangayomiTvAddRepoDialog();

  @override
  State<_MangayomiTvAddRepoDialog> createState() =>
      _MangayomiTvAddRepoDialogState();
}

/// Owns the URL field's controller.
class _MangayomiTvAddRepoDialogState extends State<_MangayomiTvAddRepoDialog> {
  /// The typed repository URL.
  final _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  /// Closes the dialog with the typed URL.
  void _submit() => Navigator.pop(context, _urlCtrl.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text('Add Anime repository', style: AppText.headline),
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
              decoration: const InputDecoration(
                labelText: 'HTTPS repository URL',
                hintText: 'https://example.com/anime_index.json',
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Paste the anime_index.json link of a Mangayomi repository.',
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
