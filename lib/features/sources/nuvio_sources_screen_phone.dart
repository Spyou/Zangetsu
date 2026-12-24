part of 'nuvio_sources_screen.dart';

/// The phone's Nuvio Plugins screen: the repos, and the shared settings. The
/// actions live in [_NuvioSourcesScreenState], which the TV screen uses too.
class _NuvioPhoneView extends StatefulWidget {
  const _NuvioPhoneView({required this.host});

  final _NuvioSourcesScreenState host;

  @override
  State<_NuvioPhoneView> createState() => _NuvioPhoneViewState();
}

class _NuvioPhoneViewState extends State<_NuvioPhoneView>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 2, vsync: this);
  final _searchCtrl = TextEditingController();
  String _query = '';

  _NuvioSourcesScreenState get _host => widget.host;
  NuvioManager get _manager => _host._manager;

  @override
  void dispose() {
    _tabs.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_manager, _host._refreshing]),
    builder: (context, _) {
      final l10n = context.l10n;
      final scrapers = _manager.scrapers;
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: floatingGlassPageAppBar(
          AppBar(
            title: _CountTitle(l10n.nuvioPlugins, scrapers),
            actions: [
              FloatingGlassClusterAction(
                buttonKey: const Key('nuvio_open_tester_btn'),
                icon: Icons.science_outlined,
                tooltip: l10n.nuvioTesterTitle,
                onPressed: _host._canTest ? _host._openTester : null,
              ),
            ],
            bottom: sourcesTabBar([
              l10n.nuvioStatPlugins,
              l10n.settingsTitle,
            ], controller: _tabs),
          ),
        ),
        // Not while searching: it would sit on the results' switches.
        floatingActionButton: _query.isEmpty
            ? SourcesTabReveal(
                controller: _tabs,
                tabs: const {0},
                child: KeyedSubtree(
                  key: const Key('nuvio_add_repo_btn'),
                  child: sourcesFab(
                    onPressed: _host._busy ? null : _host._promptAddRepo,
                    label: l10n.addRepo,
                  ),
                ),
              )
            : null,
        body: Column(
          children: [
            SourcesTabReveal(
              controller: _tabs,
              tabs: const {0},
              slide: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: SourcesSearchField(
                  controller: _searchCtrl,
                  onChanged: (q) => setState(() => _query = q.trim()),
                  hint: l10n.nuvioSearchPlugins,
                ),
              ),
            ),
            const LockedSourcesBanner(),
            if (_host._bannerError case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: _ErrorNote(
                  error,
                  key: const Key('nuvio_error_banner'),
                  onClose: _host._closeBanner,
                ),
              ),
            if (_host._busy)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: LinearProgressIndicator(
                  color: AppColors.accent,
                  backgroundColor: AppColors.surface2,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [_plugins(scrapers), _settings()],
              ),
            ),
          ],
        ),
      );
    },
  );

  static const _padding = EdgeInsets.only(top: 8, bottom: 96);

  Widget _plugins(List<NuvioScraper> scrapers) {
    final repos = _manager.repos;
    if (repos.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        message: context.l10n.nuvioRepoEmpty,
      );
    }
    if (_query.isNotEmpty) {
      final found = _matching(scrapers, _query);
      return found.isEmpty
          ? EmptyState(
              icon: Icons.extension_outlined,
              message: context.l10n.noResults,
            )
          : ListView.builder(
              padding: _padding,
              itemCount: found.length,
              itemBuilder: (_, i) => _PluginRow(host: _host, scraper: found[i]),
            );
    }
    return ListView(
      padding: _padding,
      children: [
        // Why nothing below does anything, with the switch to fix it.
        if (!_manager.globalEnabled)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: _SettingsTheme(child: SettingsCard(children: [_onOff()])),
          ),
        for (final repo in repos)
          SourceRow(
            key: Key('nuvio_expand_${repo.manifestUrl}'),
            name: repo.name,
            icon: repoAvatar(repo.manifestUrl),
            logoSize: 46,
            dimmed: !_manager.globalEnabled,
            detail: [
              _countOf(
                context,
                scrapers.where((s) => s.repoUrl == repo.manifestUrl),
              ),
              if (repo.error?.isNotEmpty ?? false) repo.error!,
            ].join(' • '),
            onTap: () => Navigator.of(context).push(
              SettingsContainerExpandRoute<void>(
                builder: (_) => _NuvioRepoPage(host: _host, repo: repo),
              ),
            ),
            trailing: [
              if (_host._refreshing.value.contains(repo.manifestUrl))
                const _RowSpinner(),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.textTertiary,
                  size: 22,
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _onOff() => _switchTile(
    switchKey: const Key('nuvio_global_switch'),
    icon: Icons.extension_rounded,
    title: context.l10n.nuvioGlobalToggle,
    subtitle: context.l10n.nuvioGlobalToggleSubtitle,
    value: _manager.globalEnabled,
    onChanged: _manager.setGlobalEnabled,
  );

  Widget _switchTile({
    required Key switchKey,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => SettingsTile(
    icon: icon,
    title: title,
    subtitle: subtitle,
    subtitleMaxLines: null,
    onTap: () => onChanged(!value),
    trailing: Switch(key: switchKey, value: value, onChanged: onChanged),
  );

  Widget _settings() {
    final l10n = context.l10n;
    final atOnce = _manager.maxConcurrentPlugins;
    return _SettingsTheme(
      child: ListView(
        padding: const EdgeInsets.only(top: 12, bottom: 48),
        children: [
          SettingsCard(
            children: [
              _onOff(),
              _switchTile(
                switchKey: const Key('nuvio_stremio_mode_switch'),
                icon: Icons.movie_filter_rounded,
                title: l10n.nuvioStremioModeToggle,
                subtitle: l10n.nuvioStremioModeSubtitle,
                value: _manager.enableInStremioMode,
                onChanged: _manager.setEnableInStremioMode,
              ),
              _switchTile(
                switchKey: const Key('nuvio_group_by_repo_switch'),
                icon: Icons.workspaces_rounded,
                title: l10n.nuvioGroupByRepoToggle,
                subtitle: l10n.nuvioGroupByRepoSubtitle,
                value: _manager.groupByRepo,
                onChanged: _manager.setGroupByRepo,
              ),
              SettingsTile(
                icon: Icons.speed_rounded,
                title: l10n.nuvioConcurrencyToggle,
                subtitle: l10n.nuvioConcurrencySubtitle,
                subtitleMaxLines: null,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      key: const Key('nuvio_concurrency_dec_btn'),
                      tooltip: l10n.nuvioConcurrencyDecrease,
                      visualDensity: VisualDensity.compact,
                      onPressed: atOnce > 1
                          ? () => _manager.setMaxConcurrentPlugins(atOnce - 1)
                          : null,
                      icon: const Icon(Icons.remove_rounded, size: 20),
                    ),
                    SizedBox(
                      width: 24,
                      child: Text(
                        '$atOnce',
                        key: const Key('nuvio_concurrency_value'),
                        textAlign: TextAlign.center,
                        style: AppText.headline.copyWith(
                          fontSize: 16,
                          color: AppColors.accent,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('nuvio_concurrency_inc_btn'),
                      tooltip: l10n.nuvioConcurrencyIncrease,
                      visualDensity: VisualDensity.compact,
                      onPressed: atOnce < NuvioManager.maxConcurrentPluginsLimit
                          ? () => _manager.setMaxConcurrentPlugins(atOnce + 1)
                          : null,
                      icon: const Icon(Icons.add_rounded, size: 20),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One repo: its plugins, and its own actions behind the ⋮.
class _NuvioRepoPage extends StatefulWidget {
  const _NuvioRepoPage({required this.host, required this.repo});

  final _NuvioSourcesScreenState host;
  final NuvioRepo repo;

  @override
  State<_NuvioRepoPage> createState() => _NuvioRepoPageState();
}

class _NuvioRepoPageState extends State<_NuvioRepoPage> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  _NuvioSourcesScreenState get _host => widget.host;
  NuvioManager get _manager => _host._manager;
  String get _url => widget.repo.manifestUrl;

  /// As it is now: a refresh can change its name, version and error.
  NuvioRepo? get _current =>
      _manager.repos.where((r) => r.manifestUrl == _url).firstOrNull;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _remove(NuvioRepo repo) async {
    await _host._confirmRemoveRepo(repo);
    if (mounted && _current == null) Navigator.of(context).pop();
  }

  void _showMenu(NuvioRepo repo) {
    final l10n = context.l10n;
    showSourceMenu(
      context,
      name: repo.name,
      icon: repoAvatar(_url),
      detail: [
        if (repo.version?.isNotEmpty ?? false) 'v${repo.version}',
        Uri.tryParse(_url)?.host ?? _url,
      ].join(' • '),
      about: [
        if (repo.description?.trim() case final text? when text.isNotEmpty)
          text,
        _url,
      ].join('\n\n'),
      items: [
        SourceMenuItem(
          icon: Icons.refresh_rounded,
          label: l10n.refresh,
          onTap: () => _host._refreshRepo(repo),
        ),
        if (_host._canTest)
          SourceMenuItem(
            icon: Icons.science_outlined,
            label: l10n.nuvioTestScraper,
            onTap: () => _host._openTester(repo: repo),
          ),
        SourceMenuItem(
          icon: Icons.link_rounded,
          label: l10n.copyLink,
          onTap: () async {
            await Clipboard.setData(ClipboardData(text: _url));
            _host._toast(l10n.torboxLinkCopied);
          },
        ),
        SourceMenuItem(
          icon: Icons.delete_outline_rounded,
          label: l10n.removeRepo2,
          destructive: true,
          onTap: () => _remove(repo),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_manager, _host._refreshing]),
    builder: (context, _) {
      final repo = _current ?? widget.repo;
      final all = [
        for (final s in _manager.scrapers)
          if (s.repoUrl == _url) s,
      ];
      final shown = _matching(all, _query);
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: floatingGlassPageAppBar(
          AppBar(
            title: _CountTitle(repo.name, all),
            actions: [
              FloatingGlassClusterAction(
                buttonKey: const Key('nuvio_repo_menu'),
                icon: Icons.more_vert_rounded,
                tooltip: context.l10n.more,
                onPressed: () => _showMenu(repo),
              ),
            ],
          ),
        ),
        body: CustomScrollView(
          slivers: [
            SliverList.list(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: SourcesSearchField(
                    controller: _searchCtrl,
                    onChanged: (q) => setState(() => _query = q.trim()),
                    hint: context.l10n.nuvioSearchPlugins,
                  ),
                ),
                const LockedSourcesBanner(),
                if (_host._refreshing.value.contains(_url))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: LinearProgressIndicator(
                      color: AppColors.accent,
                      backgroundColor: AppColors.surface2,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                if (repo.error case final error? when error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: _ErrorNote(error),
                  ),
              ],
            ),
            if (shown.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  icon: Icons.extension_outlined,
                  message: context.l10n.noResults,
                ),
              )
            else
              SliverList.builder(
                itemCount: shown.length,
                itemBuilder: (_, i) =>
                    _PluginRow(host: _host, scraper: shown[i]),
              ),
            const SliverPadding(padding: EdgeInsets.only(bottom: 48)),
          ],
        ),
      );
    },
  );
}

class _PluginRow extends StatelessWidget {
  const _PluginRow({required this.host, required this.scraper});

  final _NuvioSourcesScreenState host;
  final NuvioScraper scraper;

  String? get _logo {
    final url = Uri.tryParse(scraper.logo?.trim() ?? '');
    return url != null && url.host.isNotEmpty && url.scheme.startsWith('http')
        ? '$url'
        : null;
  }

  String _types(BuildContext context) => [
    for (final type in scraper.supportedTypes)
      switch (type.toLowerCase()) {
        'movie' => context.l10n.movie,
        'tv' || 'series' => context.l10n.nuvioMediaTypeTv,
        _ => type,
      },
  ].join(', ');

  void _showMenu(BuildContext context) => showSourceMenu(
    context,
    name: scraper.name,
    icon: _logo,
    detail: [
      if (scraper.version.isNotEmpty) 'v${scraper.version}',
      _types(context),
    ].join(' • '),
    about: [
      if (scraper.description?.trim() case final text? when text.isNotEmpty)
        text,
      if (scraper.languages.length > 1) _languageNames(scraper).join(', '),
    ].join('\n\n'),
    items: [
      if (scraper.hasSettings)
        SourceMenuItem(
          icon: Icons.settings_outlined,
          label: context.l10n.nuvioScraperSettings,
          onTap: () => host._openSettings(scraper),
        ),
      if (host._canTest && scraper.enabled)
        SourceMenuItem(
          icon: Icons.science_outlined,
          label: context.l10n.nuvioTestScraper,
          onTap: () => host._openTester(scraper: scraper),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final languages = _languageNames(scraper);
    // Off in the repo itself: the switch can't change that.
    final onChanged = scraper.manifestEnabled
        ? (bool on) => host._toggle(scraper, on)
        : null;
    return SourceRow(
      name: scraper.name,
      icon: _logo,
      dimmed: !scraper.enabled || !host._manager.globalEnabled,
      detail: [
        if (languages.isNotEmpty)
          languages.length == 1
              ? languages.first
              : '${languages.first} +${languages.length - 1}',
        _types(context),
      ].join(' • '),
      onTap: onChanged == null ? null : () => onChanged(!scraper.enabled),
      onLongPress: () => _showMenu(context),
      trailing: [
        Switch.adaptive(
          key: Key('nuvio_switch_${scraper.uid}'),
          value: scraper.enabled,
          activeThumbColor: AppColors.accent,
          onChanged: onChanged,
        ),
        IconButton(
          key: Key('nuvio_menu_${scraper.uid}'),
          tooltip: context.l10n.more,
          icon: const Icon(Icons.more_vert_rounded, size: 20),
          color: AppColors.textSecondary,
          onPressed: () => _showMenu(context),
        ),
      ],
    );
  }
}

/// A page title with "28 of 29 on" under it.
class _CountTitle extends StatelessWidget {
  const _CountTitle(this.title, this.scrapers);

  final String title;
  final List<NuvioScraper> scrapers;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        title,
        style: AppText.barTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      if (scrapers.isNotEmpty)
        Text(
          _countOf(context, scrapers),
          style: AppText.caption.copyWith(color: AppColors.textSecondary),
        ),
    ],
  );
}

class _RowSpinner extends StatelessWidget {
  const _RowSpinner();

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 18,
    child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
  );
}

/// The look and controls of the Settings screens.
class _SettingsTheme extends StatelessWidget {
  const _SettingsTheme({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      SettingsPresentation(child: SettingsControls(child: child));
}

String _countOf(BuildContext context, Iterable<NuvioScraper> scrapers) =>
    context.l10n.nuvioRepoEnabledCount(
      scrapers.where((s) => s.enabled).length,
      scrapers.length,
    );

List<NuvioScraper> _matching(List<NuvioScraper> scrapers, String query) => [
  for (final s in scrapers)
    if (sourceSearchMatches(query, s.name)) s,
]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

/// Repos mix two- and three-letter codes, sometimes for the same language.
const _shortCodes = {
  'eng': 'en',
  'hin': 'hi',
  'tam': 'ta',
  'tel': 'te',
  'mal': 'ml',
  'kan': 'kn',
  'ben': 'bn',
  'mar': 'mr',
  'pan': 'pa',
};

List<String> _languageNames(NuvioScraper scraper) => {
  for (final code in scraper.languages)
    if (sourceLangBase(code) case final base when base.isNotEmpty)
      sourceLangLabel(_shortCodes[base] ?? base),
}.toList();
