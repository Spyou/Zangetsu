// Mangayomi sources — TV (D-pad) UI.
part of 'mangayomi_sources_screen.dart';

// ---------------------------------------------------------------------------
// TV view
// ---------------------------------------------------------------------------

/// The Mangayomi sources page on TV. All state and actions (install, update,
/// uninstall, settings, repositories, search, the video-only filter) live in
/// [host]; this widget only lays them out for the D-pad.
class _MangayomiTvView extends StatefulWidget {
  /// Creates the TV page for [host].
  const _MangayomiTvView({required this.host});

  /// The screen state that owns the data and runs every action.
  final _MangayomiSourcesScreenState host;

  @override
  State<_MangayomiTvView> createState() => _MangayomiTvViewState();
}

/// Builds the menu and the lists.
class _MangayomiTvViewState extends State<_MangayomiTvView> {
  /// Shorthand for the owning screen state.
  _MangayomiSourcesScreenState get _host => widget.host;

  @override
  Widget build(BuildContext context) {
    final host = _host;
    final langPrefs = host._langPrefs;
    final installed = host._manager.installed
        .where(
          (i) =>
              i.source.contentType == _MangayomiSourcesScreenState._typeFilter,
        )
        .length;
    return TvSourcesPage(
      icon: Icons.extension_rounded,
      tint: const Color(0xFF8B9CF6),
      title: 'Mangayomi',
      subtitle: '$installed installed',
      search: host._search,
      onSearch: host._onSearch,
      searchHint: 'Search sources',
      tabs: [
        TvSourcesTab(
          icon: Icons.download_done_rounded,
          label: context.l10n.installed,
          count: installed,
          help: 'Set up, update and remove your sources',
          body: _installedList(),
        ),
        TvSourcesTab(
          icon: Icons.cloud_outlined,
          label: context.l10n.repositories,
          count: host._visibleRepositories(host._presentLangs()).length,
          help: 'Install and update sources from your repositories',
          body: _repositoriesList(),
        ),
        if (langPrefs != null)
          TvSourcesTab(
            icon: Icons.language_rounded,
            label: context.l10n.languages,
            help: 'Show only the languages you want',
            body: TvSourceLanguages(
              prefs: langPrefs,
              present: host._presentLangs(),
            ),
          ),
      ],
      actions: [
        TvSourcesAction(
          icon: Icons.add_rounded,
          label: 'Add repository',
          help: 'Paste the anime_index.json link',
          onTap: host._addRepository,
        ),
      ],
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
      for (final row in rows) {
        lines.add(_MangayomiTvInstalledLine(row.source));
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
    return TvSourcesList(
      itemCount: lines.length,
      emptyIcon: Icons.extension_outlined,
      emptyMessage: host._query.isEmpty
          ? 'No installed sources match the selected filters.'
          : 'No installed sources match "${host._search.text.trim()}".',
      itemBuilder: (context, i) => switch (lines[i]) {
        final _MangayomiTvGroupLine h => _groupHeader(h),
        final _MangayomiTvInstalledLine r => _installedRow(
          r.source,
          updates[r.source.key],
        ),
        // Only the Repositories list uses the other lines.
        _ => const SizedBox.shrink(),
      },
    );
  }

  /// An installed group header; OK folds or opens the group.
  Widget _groupHeader(_MangayomiTvGroupLine h) {
    final title = _MangayomiSourcesScreenState._repositoryName(h.repository);
    return TvSourceGroup(
      title: title,
      count: h.count,
      open: h.open,
      first: h.first,
      semanticLabel: '$title, ${h.count} installed',
      onToggle: () => setState(() {
        final folded = _host._collapsedInstalledRepositories;
        if (!folded.remove(h.repository)) folded.add(h.repository);
      }),
    );
  }

  String _detail(MangayomiSource source) =>
      '${_typeName(source.contentType)} · ${source.language}';

  /// An installed source: OK opens its settings, with Update (when [update]
  /// exists) and uninstall to the right.
  Widget _installedRow(MangayomiSource source, MangayomiSource? update) {
    final host = _host;
    return Builder(
      builder: (context) => TvSourceRow(
        name: source.name,
        detail: _detail(source),
        iconUrl: source.iconUrl?.toString(),
        nsfw: source.isNsfw,
        busy: host._loading.contains(source.key),
        value: context.l10n.settingsTitle,
        help: 'OK for its settings. Right for more',
        semanticLabel: '${source.name}, settings',
        onTap: () => _openMangayomiSettings(context, source.key, source.name),
        actions: [
          if (update != null)
            TvSourceButton(
              label: context.l10n.update,
              accent: true,
              semanticLabel: '${source.name}, update to v${update.version}',
              help: 'Update to v${update.version}',
              onTap: () => host._install(
                source.key,
                () => host._manager.install(update),
              ),
            ),
          TvSourceButton(
            icon: Icons.delete_outline_rounded,
            semanticLabel: '${source.name}, uninstall',
            help: 'Uninstall ${source.name}',
            onTap: () => host._uninstall(source.key),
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
          first: lines.isEmpty,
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
      lines.addAll(sources.map(_MangayomiTvCatalogueLine.new));
    }
    return lines;
  }

  /// The Repositories tab as ONE lazy list: repository headers and catalogue
  /// rows are built only as they scroll into view.
  Widget _repositoriesList() {
    final host = _host;
    final lines = _repositoryLines(host._presentLangs());
    return TvSourcesList(
      itemCount: lines.length,
      loading: host._refreshing,
      emptyIcon: host._query.isNotEmpty
          ? Icons.search_off_rounded
          : Icons.dns_rounded,
      emptyMessage: host._manager.repositories.isEmpty
          ? 'No repositories added yet. Add one to browse sources.'
          : host._query.isNotEmpty
          ? 'No extensions match "${host._search.text.trim()}".'
          : 'No Streaming repositories match the selected filters.',
      itemBuilder: (context, i) => switch (lines[i]) {
        final _MangayomiTvRepoHeaderLine h => _repoHeader(h),
        final _MangayomiTvRepoStatusLine s => _repoStatus(s),
        final _MangayomiTvCatalogueLine c => _catalogueRow(c.source),
        // Only the Installed list uses the other lines.
        _ => const SizedBox.shrink(),
      },
    );
  }

  /// A repository header: OK folds it, with check for updates (which also
  /// retries one that failed) and remove to the right.
  Widget _repoHeader(_MangayomiTvRepoHeaderLine h) {
    final host = _host;
    final repository = h.repository;
    final title = _MangayomiSourcesScreenState._repositoryName(repository);
    return TvSourceGroup(
      title: title,
      detail: h.subtitle,
      open: h.open,
      first: h.first,
      semanticLabel: '$title, ${h.subtitle}',
      onToggle: () => setState(() {
        final folded = host._collapsedRepositories;
        if (!folded.remove(repository)) folded.add(repository);
      }),
      actions: [
        TvSourceButton(
          icon: Icons.refresh_rounded,
          semanticLabel: '$title, check updates',
          help: context.l10n.checkUpdates,
          onTap: () => host._refreshRepositories(repository: repository),
        ),
        TvSourceButton(
          icon: Icons.delete_outline_rounded,
          semanticLabel: '$title, remove repository',
          help: context.l10n.removeRepo,
          onTap: () => host._removeRepository(repository),
        ),
      ],
    );
  }

  /// What a repository shows when it has no source rows: the load error with
  /// Retry, a spinner while loading, or "no matching sources".
  Widget _repoStatus(_MangayomiTvRepoStatusLine s) {
    final host = _host;
    if (s.error != null) {
      return Row(
        children: [
          Expanded(
            child: TvSourceNote('Could not load repository. ${s.error}'),
          ),
          TvSourceButton(
            label: context.l10n.retry,
            accent: true,
            semanticLabel:
                '${_MangayomiSourcesScreenState._repositoryName(s.repository)}, retry',
            onTap: () => host._refreshRepositories(repository: s.repository),
          ),
        ],
      );
    }
    if (s.loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: TvSourceSpinner(),
      );
    }
    return TvSourceNote(
      host._query.isEmpty
          ? 'No sources match the selected filters'
          : 'No matching sources',
    );
  }

  /// A catalogue source: OK installs or uninstalls it, with Update to the
  /// right when a newer version is listed.
  Widget _catalogueRow(MangayomiSource source) {
    final host = _host;
    final name = source.name;
    final installed = host._manager.get(source.key)?.source;
    void install() =>
        host._install(source.key, () => host._manager.install(source));
    return TvSourceRow(
      name: name,
      detail: _detail(source),
      iconUrl: source.iconUrl?.toString(),
      nsfw: source.isNsfw,
      busy: host._loading.contains(source.key),
      value: installed == null ? context.l10n.install : context.l10n.installed,
      valueAccent: installed == null,
      help: installed == null ? 'OK to install $name' : 'OK to uninstall $name',
      semanticLabel: '$name, ${installed == null ? 'install' : 'uninstall'}',
      onTap: installed == null ? install : () => host._uninstall(source.key),
      actions: [
        if (installed != null &&
            mangayomiVersionIsNewer(source.version, installed.version))
          TvSourceButton(
            label: context.l10n.update,
            accent: true,
            semanticLabel: '$name, update to v${source.version}',
            help: 'Update to v${source.version}',
            onTap: install,
          ),
      ],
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

/// Installed tab: one installed source.
class _MangayomiTvInstalledLine extends _MangayomiTvLine {
  /// A row for [source].
  const _MangayomiTvInstalledLine(this.source);

  /// The installed source this row shows.
  final MangayomiSource source;
}

/// Repositories tab: a repository header.
class _MangayomiTvRepoHeaderLine extends _MangayomiTvLine {
  /// A header for [repository] with [subtitle] under its name.
  const _MangayomiTvRepoHeaderLine(
    this.repository,
    this.subtitle, {
    required this.open,
    required this.first,
  });

  /// The repository this header stands for.
  final Uri repository;

  /// Extension count and types, or "Failed to load".
  final String subtitle;

  /// False when the repository is folded shut.
  final bool open;

  /// True for the topmost repository, which needs no gap above it.
  final bool first;
}

/// Repositories tab: the note of a repository with no source rows.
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
  const _MangayomiTvCatalogueLine(this.source);

  /// The catalogue source this row shows.
  final MangayomiSource source;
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
