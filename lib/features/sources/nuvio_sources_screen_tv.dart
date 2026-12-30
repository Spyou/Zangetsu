// Nuvio plugins — TV (D-pad) UI.
part of 'nuvio_sources_screen.dart';

/// The plugin manager on TV. Every action lives in [host]; this lays them out
/// for the D-pad.
class _NuvioTvView extends StatefulWidget {
  const _NuvioTvView({required this.host});

  final _NuvioSourcesScreenState host;

  @override
  State<_NuvioTvView> createState() => _NuvioTvViewState();
}

class _NuvioTvViewState extends State<_NuvioTvView> {
  final _search = TextEditingController();
  String _query = '';

  /// Repositories folded shut in the plugin list.
  final Set<String> _collapsed = {};

  _NuvioSourcesScreenState get _host => widget.host;
  NuvioManager get _manager => _host._manager;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_manager, _host._refreshing]),
    builder: (context, _) {
      final l10n = context.l10n;
      final scrapers = _manager.scrapers;
      final on = scrapers.where((s) => s.enabled).length;
      return TvSourcesPage(
        icon: Icons.extension_outlined,
        tint: AppColors.accent,
        title: l10n.nuvioPlugins,
        subtitle: '$on of ${scrapers.length} on · Beta',
        search: _search,
        onSearch: (q) => setState(() => _query = q),
        tabs: [
          TvSourcesTab(
            icon: Icons.extension_rounded,
            label: l10n.nuvioStatPlugins,
            count: scrapers.length,
            help: 'Turn plugins on or off, set them up and test them',
            body: _plugins(l10n),
          ),
          TvSourcesTab(
            icon: Icons.cloud_outlined,
            label: l10n.repositories,
            count: _manager.repos.length,
            help: 'Where your plugins come from',
            body: _repositories(l10n),
          ),
          TvSourcesTab(
            icon: Icons.tune_rounded,
            label: 'Plugin settings',
            help: 'How the app uses your plugins',
            body: _settings(l10n),
          ),
        ],
        actions: [
          TvSourcesAction(
            key: const Key('nuvio_add_repo_btn'),
            icon: Icons.add_rounded,
            label: l10n.addRepo,
            help: l10n.nuvioAddRepoHint,
            onTap: _host._busy ? () {} : _host._promptAddRepo,
          ),
          TvSourcesAction(
            key: const Key('nuvio_open_tester_btn'),
            icon: Icons.science_outlined,
            label: l10n.nuvioTestPlugin,
            help: 'See which links your plugins find',
            onTap: _host._openTester,
          ),
        ],
      );
    },
  );

  /// What went wrong, and a spinner while a repository is being added.
  List<Widget> _notes(AppLocalizations l10n) => [
    if (_host._busy)
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: TvSourceSpinner(),
      ),
    if (_host._bannerError case final error?)
      Row(
        key: const Key('nuvio_error_banner'),
        children: [
          Expanded(child: TvSourceNote(error)),
          TvSourceButton(
            icon: Icons.close_rounded,
            semanticLabel: l10n.close,
            help: l10n.close,
            onTap: _host._closeBanner,
          ),
        ],
      ),
  ];

  Widget _plugins(AppLocalizations l10n) {
    final searching = _query.trim().isNotEmpty;
    final rows = <Widget Function()>[];
    for (final repo in _manager.repos) {
      final plugins = [
        for (final s in _manager.scrapers)
          if (s.repoUrl == repo.manifestUrl &&
              sourceSearchMatches(_query, s.name))
            s,
      ];
      if (plugins.isEmpty) continue;
      final open = searching || !_collapsed.contains(repo.manifestUrl);
      final first = rows.isEmpty;
      rows.add(
        () => TvSourceGroup(
          title: repo.name,
          count: plugins.length,
          open: open,
          first: first,
          semanticLabel: '${repo.name}, ${plugins.length} plugins',
          onToggle: () => setState(() {
            if (!_collapsed.remove(repo.manifestUrl)) {
              _collapsed.add(repo.manifestUrl);
            }
          }),
        ),
      );
      if (open)
        rows.addAll(
          plugins.map(
            (s) =>
                () => _pluginRow(l10n, s),
          ),
        );
    }
    return TvSourcesList(
      top: _notes(l10n),
      itemCount: rows.length,
      itemBuilder: (_, i) => rows[i](),
      emptyIcon: Icons.extension_outlined,
      emptyMessage: searching
          ? l10n.noExtensionsMatchQuery(_query.trim())
          : l10n.nuvioRepoEmpty,
    );
  }

  Widget _pluginRow(AppLocalizations l10n, NuvioScraper scraper) {
    final name = scraper.name;
    final on = scraper.enabled;
    final description = scraper.description?.trim() ?? '';
    return TvSourceRow(
      key: Key('nuvio_switch_${scraper.uid}'),
      name: name,
      detail: [
        if (scraper.version.isNotEmpty) 'v${scraper.version}',
        if (scraper.supportedTypes.isNotEmpty)
          scraper.supportedTypes.join(', '),
        if (description.isNotEmpty) description,
      ].join(' · '),
      iconUrl: scraper.logo,
      isOn: on,
      dim: !on || !_manager.globalEnabled,
      help: on
          ? 'OK to turn it off. Right for more'
          : 'OK to turn it on. Right for more',
      semanticLabel: '$name, ${on ? 'on' : 'off'}',
      onTap: () => _host._toggle(scraper, !on),
      actions: [
        if (scraper.hasSettings)
          TvSourceButton(
            key: Key('nuvio_settings_${scraper.uid}'),
            icon: Icons.tune_rounded,
            semanticLabel: '$name, ${l10n.nuvioPluginSettings}',
            help: 'Settings for $name',
            onTap: () => _host._openSettings(scraper),
          ),
        TvSourceButton(
          key: Key('nuvio_test_${scraper.uid}'),
          icon: Icons.play_arrow_rounded,
          semanticLabel: '$name, ${l10n.nuvioTestPlugin}',
          help: 'See which links $name finds',
          onTap: () => _host._openTester(scraper: scraper),
        ),
      ],
    );
  }

  Widget _repositories(AppLocalizations l10n) {
    final repos = [
      for (final r in _manager.repos)
        if (sourceSearchMatches(_query, r.name)) r,
    ];
    return TvSourcesList(
      top: _notes(l10n),
      itemCount: repos.length,
      itemBuilder: (_, i) => _repoRow(l10n, repos[i]),
      emptyIcon: Icons.cloud_outlined,
      emptyMessage: _query.trim().isEmpty
          ? l10n.nuvioRepoEmpty
          : l10n.noExtensionsMatchQuery(_query.trim()),
    );
  }

  /// A repository: OK checks it for updates.
  Widget _repoRow(AppLocalizations l10n, NuvioRepo repo) {
    final url = repo.manifestUrl;
    final plugins = _manager.scrapers.where((s) => s.repoUrl == url);
    final description = repo.description?.trim() ?? '';
    final error = repo.error ?? '';
    return Column(
      key: ValueKey(url),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TvSourceRow(
          key: Key('nuvio_refresh_$url'),
          name: repo.name,
          detail: [
            l10n.nuvioRepoEnabledCount(
              plugins.where((s) => s.enabled).length,
              plugins.length,
            ),
            if (repo.version?.isNotEmpty ?? false) 'v${repo.version}',
            if (description.isNotEmpty) description,
          ].join(' · '),
          value: l10n.refresh,
          help: url,
          semanticLabel: '${repo.name}, ${l10n.refresh}',
          busy: _host._refreshing.value.contains(url),
          onTap: () => _host._refreshRepo(repo),
          actions: [
            TvSourceButton(
              key: Key('nuvio_remove_$url'),
              icon: Icons.delete_outline_rounded,
              semanticLabel: '${repo.name}, ${l10n.removeRepo}',
              help: l10n.removeRepo,
              onTap: () => _host._confirmRemoveRepo(repo),
            ),
          ],
        ),
        if (error.isNotEmpty) TvSourceNote(error),
      ],
    );
  }

  Widget _settings(AppLocalizations l10n) {
    final count = _manager.maxConcurrentPlugins;
    Widget toggle(
      String key,
      IconData icon,
      String title,
      String help,
      bool value,
      ValueChanged<bool> onChanged,
    ) => TvSettingsRow(
      key: Key(key),
      icon: icon,
      title: title,
      help: help,
      semanticLabel: '$title, ${value ? 'on' : 'off'}',
      trailing: TvSettingsSwitch(value: value),
      onTap: () => onChanged(!value),
    );
    return SingleChildScrollView(
      child: Column(
        children: [
          toggle(
            'nuvio_global_switch',
            Icons.bolt_rounded,
            l10n.nuvioGlobalToggle,
            l10n.nuvioGlobalToggleSubtitle,
            _manager.globalEnabled,
            _manager.setGlobalEnabled,
          ),
          toggle(
            'nuvio_stremio_mode_switch',
            Icons.movie_filter_outlined,
            l10n.nuvioStremioModeToggle,
            l10n.nuvioStremioModeSubtitle,
            _manager.enableInStremioMode,
            _manager.setEnableInStremioMode,
          ),
          toggle(
            'nuvio_group_by_repo_switch',
            Icons.workspaces_outlined,
            l10n.nuvioGroupByRepoToggle,
            l10n.nuvioGroupByRepoSubtitle,
            _manager.groupByRepo,
            _manager.setGroupByRepo,
          ),
          Builder(
            builder: (context) => TvSettingsRow(
              key: const Key('nuvio_concurrency_value'),
              icon: Icons.speed_rounded,
              title: l10n.nuvioConcurrencyToggle,
              help: l10n.nuvioConcurrencySubtitle,
              semanticLabel: '${l10n.nuvioConcurrencyToggle}, $count',
              trailing: TvSettingsValue('$count'),
              onTap: () async {
                final picked = await pickInTvPanel<int>(
                  Navigator.of(context),
                  title: l10n.nuvioConcurrencyToggle,
                  help: l10n.nuvioConcurrencySubtitle,
                  current: count,
                  options: [
                    for (
                      var i = 1;
                      i <= NuvioManager.maxConcurrentPluginsLimit;
                      i++
                    )
                      (i, '$i'),
                  ],
                );
                if (picked != null) _manager.setMaxConcurrentPlugins(picked);
              },
            ),
          ),
        ],
      ),
    );
  }
}
