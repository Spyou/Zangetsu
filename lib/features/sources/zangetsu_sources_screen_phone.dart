// Zangetsu sources — phone UI.
part of 'zangetsu_sources_screen.dart';

class _ZPhoneView extends StatefulWidget {
  const _ZPhoneView({this.openToRepos = false});

  /// See [ZangetsuSourcesScreen.openToRepos].
  final bool openToRepos;

  @override
  State<_ZPhoneView> createState() => _ZPhoneViewState();
}

class _ZPhoneViewState extends State<_ZPhoneView> {
  late final _bloc = context.read<SourcesBloc>();
  late final _kind = _ZangetsuKind(_bloc);

  @override
  void dispose() {
    _kind.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocConsumer<SourcesBloc, SourcesState>(
    listenWhen: (a, b) =>
        b.notice != null &&
        (a.notice != b.notice || a.noticeSeq != b.noticeSeq),
    listener: (context, state) => ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(state.notice!))),
    buildWhen: (a, b) => a.repos != b.repos,
    builder: (context, state) {
      // The registry puts the last refreshed one first, which would shuffle
      // them on every visit.
      final repos = [...state.repos]
        ..sort(
          (a, b) => a.displayName.toLowerCase().compareTo(
            b.displayName.toLowerCase(),
          ),
        );
      return RepoSourcesView(
        kind: _kind,
        repoUrls: [for (final r in repos) r.url],
        openToRepos: widget.openToRepos,
        onAddRepo: () => showDialog<void>(
          context: context,
          builder: (_) => _ZAddRepoDialog(bloc: _bloc),
        ),
        onRemoveRepo: (url) =>
            _bloc.add(RepoRemoved(url, displayName: _kind.repoName(url))),
      );
    },
  );
}

class _ZangetsuKind extends RepoSourcesKind {
  _ZangetsuKind(this._bloc) {
    _sub = _bloc.stream.listen((_) => changes.value++);
  }

  final SourcesBloc _bloc;
  late final StreamSubscription<SourcesState> _sub;

  ProviderRegistry get _registry => sl<ProviderRegistry>();
  ProviderReposRegistry get _repos => sl<ProviderReposRegistry>();

  @override
  final ValueNotifier<int> changes = ValueNotifier(0);

  void dispose() {
    _sub.cancel();
    changes.dispose();
  }

  @override
  String title(AppLocalizations l10n) => l10n.zangetsuProviders;
  @override
  String addRepo(AppLocalizations l10n) => l10n.addZangetsuRepo;
  @override
  String noneInstalled(AppLocalizations l10n) => l10n.noProvidersInstalled;
  @override
  String noRepos(AppLocalizations l10n) =>
      l10n.noReposAddedYetTap('"${l10n.addZangetsuRepo}"');

  /// These lists are short, so they have no language filter.
  @override
  LanguageChoice? get languages => null;
  @override
  Set<String> defaultLangs(Set<String> offered) => offered;
  @override
  String langKey(String lang) =>
      lang.toLowerCase() == 'multi' ? '' : super.langKey(lang);
  @override
  String langName(String lang) => lang.isEmpty ? '' : super.langName(lang);

  @override
  bool get showsNsfw => sl<PlaybackPrefs>().nsfwSources;
  @override
  String? repoName(String url) =>
      _bloc.state.repos.where((r) => r.url == url).firstOrNull?.displayName;

  static String _key(ProviderRegistryEntry e) =>
      ProviderRegistry.providerKey(e.originRepoUrl, e.name);

  List<InstalledSource> _sourcesOf(List<ProviderRegistryEntry> entries) {
    // Language and logo as the repo has them now. A removed repo has none.
    final offered = {
      for (final repo in _bloc.state.repos)
        for (final s in repo.sources)
          ProviderRegistry.providerKey(repo.url, s.id): s,
    };
    final logos = _bloc.state.manifestLogos;
    return [
      for (final e in entries)
        InstalledSource(
          sourceId: e.name,
          pkg: _key(e),
          name: e.displayName.isEmpty ? e.name : e.displayName,
          lang: offered[_key(e)]?.lang ?? '',
          version: e.version,
          nsfw: offered[_key(e)]?.nsfw ?? false,
          enabled: e.enabled,
          icon: logos[_key(e)] ?? (e.logoUrl.isEmpty ? null : e.logoUrl),
        ),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  @override
  List<InstalledSource> get sources => _sourcesOf(_bloc.state.installed);
  @override
  List<InstalledSource> get onDevice => _sourcesOf(_registry.getAllInstalled());
  @override
  bool owns(String pkg) => _bloc.state.installedKeys.contains(pkg);

  static List<RepoEntry> _entriesOf(ProviderRepo repo) => [
    for (final s in repo.sources)
      RepoEntry(
        pkg: ProviderRegistry.providerKey(repo.url, s.id),
        name: s.name,
        lang: s.lang,
        langs: const {''},
        version: s.version,
        nsfw: s.nsfw,
        icon: ProviderReposRegistry.resolveLogoUrl(repo, s) ?? '',
        raw: (repo, s),
      ),
  ];

  @override
  List<RepoEntry>? savedIndex(String url) => switch (_repos.get(url)) {
    final repo? => _entriesOf(repo),
    null => null,
  };
  @override
  Future<List<RepoEntry>> fetchIndex(String url) async =>
      _entriesOf(await _repos.fetchAndCache(url, claim: false));

  @override
  bool isNewer(RepoEntry entry, InstalledSource than) =>
      isProviderVersionNewer(entry.version, than.version);

  @override
  Future<bool> install(RepoEntry entry, {required bool claim}) async {
    final (repo, source) = entry.raw as (ProviderRepo, RepoSource);
    final had = owns(entry.pkg);
    try {
      await _registry.install(
        sourceId: source.id,
        fileUrl: _repos.resolveFileUrl(repo, source),
        logoUrl: entry.icon,
        repoUrl: repo.url,
        displayName: source.name,
        version: source.version,
        // Not the copy a previous install left behind.
        force: true,
        claim: claim,
      );
    } catch (_) {
      // The registry lists it before downloading it.
      if (!had) await _registry.uninstall(entry.pkg);
      rethrow;
    }
    return true;
  }

  @override
  Future<bool> release(String pkg) async => _unlocked();

  /// Says so when this profile's sources are the main profile's to change.
  bool _unlocked() {
    final locked =
        sl.isRegistered<ProfileSources>() && sl<ProfileSources>().isLocked;
    if (locked) showGlobalSnack(SourcesLockedException.message);
    return !locked;
  }

  // Off the device too when no other profile has it.
  @override
  Future<String?> delete(String pkg) async {
    await _registry.uninstall(pkg);
    return null;
  }

  @override
  Future<void> setEnabled(InstalledSource source, bool enabled) async {
    if (_unlocked()) await _registry.setEnabled(source.pkg, enabled);
  }

  @override
  Future<bool> hasSettings(InstalledSource source) async => true;
  @override
  Future<void> openSettings(BuildContext context, InstalledSource source) =>
      Navigator.of(context).push(
        SettingsContainerExpandRoute<void>(
          builder: (_) => SourceSettingsScreen(
            sourceId: source.sourceId,
            repoUrl: ProviderRegistry.repoUrlOf(source.pkg),
            displayName: source.name,
          ),
        ),
      );
}

class _ZAddRepoDialog extends StatefulWidget {
  const _ZAddRepoDialog({required this.bloc});

  final SourcesBloc bloc;

  @override
  State<_ZAddRepoDialog> createState() => _ZAddRepoDialogState();
}

class _ZAddRepoDialogState extends State<_ZAddRepoDialog> {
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
      setState(() => _error = context.l10n.enterManifestUrl);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final name = _nameCtrl.text.trim();
    // The bloc emits the "Added …" notice on success; on failure it returns
    // the message so we can render it inline and keep the dialog open.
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
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _nameCtrl,
              enabled: !_loading,
              cursorColor: AppColors.accent,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: context.l10n.customNameOptional,
                hintText: context.l10n.leaveBlankToUseTheRepoSOwnName,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlCtrl,
              enabled: !_loading,
              autofocus: true,
              keyboardType: TextInputType.url,
              cursorColor: AppColors.accent,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
              decoration: InputDecoration(
                labelText: context.l10n.manifestUrl,
                hintText: context.l10n.manifestUrlHint,
              ),
            ),
            const SizedBox(height: 10),
            Text(context.l10n.pasteRepoIndexJsonUrl, style: AppText.caption),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: AppText.caption.copyWith(color: AppColors.accent),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : () => Navigator.of(context).pop(),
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
      ],
    );
  }
}
