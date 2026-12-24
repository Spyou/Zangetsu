// Mangayomi sources — phone UI.
part of 'mangayomi_sources_screen.dart';

class _MangayomiPhoneScreen extends StatefulWidget {
  const _MangayomiPhoneScreen();

  @override
  State<_MangayomiPhoneScreen> createState() => _MangayomiPhoneScreenState();
}

class _MangayomiPhoneScreenState extends State<_MangayomiPhoneScreen> {
  final _manager = sl<MangayomiManager>();
  final _kind = _MangayomiKind();

  @override
  void dispose() {
    _kind.type.dispose();
    super.dispose();
  }

  /// Every type has its own link, so that is asked first.
  Future<void> _addRepo() async {
    final type = await showModalBottomSheet<MangayomiContentType>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                context.l10n.srcAddMangayomiRepo,
                style: AppText.headline,
              ),
            ),
            for (final (type, icon) in const [
              (MangayomiContentType.video, Icons.play_circle_outline_rounded),
              (MangayomiContentType.manga, Icons.menu_book_rounded),
              (MangayomiContentType.novel, Icons.auto_stories_rounded),
            ])
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                leading: Icon(icon, color: AppColors.textSecondary),
                title: Text(_typeLabel(context.l10n, _typeName(type))),
                onTap: () => Navigator.pop(context, type),
              ),
          ],
        ),
      ),
    );
    if (type == null || !mounted) return;
    final added = await showDialog<int>(
      context: context,
      builder: (_) => _MangayomiAddRepoDialog(type: type),
    );
    if (added == null || !mounted) return;
    _kind.type.value = _typeName(type);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.srcSourcesAdded(added))),
    );
  }

  Future<void> _removeRepo(String url) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _manager.removeRepository(Uri.parse(url));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _manager,
    builder: (context, _) => RepoSourcesView(
      kind: _kind,
      repoUrls: [for (final url in _manager.repositories) '$url'],
      onAddRepo: _addRepo,
      onRemoveRepo: _removeRepo,
    ),
  );
}

class _MangayomiKind extends RepoSourcesKind {
  MangayomiManager get _manager => sl<MangayomiManager>();

  @override
  String title(AppLocalizations l10n) => 'Mangayomi';
  @override
  String addRepo(AppLocalizations l10n) => l10n.srcAddMangayomiRepo;
  @override
  String noneInstalled(AppLocalizations l10n) => l10n.noSourcesInstalledYet;
  @override
  String noRepos(AppLocalizations l10n) =>
      l10n.srcNoMangayomiRepos(addRepo(l10n));

  @override
  String typeLabel(AppLocalizations l10n, String type) =>
      _typeLabel(l10n, type);

  @override
  List<String> get types => const ['Streaming', 'Manga', 'Novel'];

  @override
  Listenable get changes => _manager;
  @override
  LanguageChoice? get languages => apkLanguages(
    sl.isRegistered<MangayomiLangPrefs>() ? sl<MangayomiLangPrefs>() : null,
  );

  static List<InstalledSource> _sourcesOf(
    List<InstalledMangayomiSource> installed,
  ) => [
    for (final InstalledMangayomiSource(:source) in installed)
      InstalledSource(
        sourceId: source.key,
        pkg: source.key,
        name: source.name,
        lang: source.language,
        version: source.version,
        nsfw: source.isNsfw,
        icon: source.iconUrl?.toString(),
        type: _typeName(source.contentType),
      ),
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  @override
  List<InstalledSource> get sources => _sourcesOf(_manager.installed);
  @override
  List<InstalledSource> get onDevice => _sourcesOf(_manager.allInstalled);
  @override
  bool owns(String pkg) => _manager.owns(pkg);
  @override
  String? originOf(String pkg) =>
      _manager.sourceFor(pkg)?.repository.toString();

  static List<RepoEntry> _entriesOf(List<MangayomiSource> sources) => [
    for (final s in sources)
      RepoEntry(
        pkg: s.key,
        name: s.name,
        lang: s.language,
        langs: {sourceLangBase(s.language)},
        version: s.version,
        nsfw: s.isNsfw,
        icon: s.iconUrl?.toString() ?? '',
        type: _typeName(s.contentType),
        raw: s,
      ),
  ];

  @override
  List<RepoEntry>? savedIndex(String url) {
    final saved = _manager.catalogueFor(Uri.parse(url));
    return saved.isEmpty ? null : _entriesOf(saved);
  }

  @override
  Future<List<RepoEntry>> fetchIndex(String url) async =>
      _entriesOf(await _manager.refreshRepository(Uri.parse(url)));

  @override
  bool isNewer(RepoEntry entry, InstalledSource than) =>
      mangayomiVersionIsNewer(entry.version, than.version);

  // The manager downloads before it replaces anything, so a failed update
  // leaves the old version.
  @override
  Future<bool> install(RepoEntry entry, {required bool claim}) async {
    await _manager.install(entry.raw as MangayomiSource);
    return true;
  }

  @override
  Future<bool> release(String pkg) async => true;

  // Takes it off this profile, and off the device when it was the last.
  @override
  Future<String?> delete(String pkg) async {
    try {
      await _manager.uninstall(pkg);
      return null;
    } catch (e) {
      return '$e';
    }
  }

  // Asking each source means running it, so the page says when it has none.
  @override
  Future<bool> hasSettings(InstalledSource source) async => true;
  @override
  Future<void> openSettings(BuildContext context, InstalledSource source) =>
      _openMangayomiSettings(context, source.sourceId, source.name);
}

/// Asks for the link of a [type] repo and adds it. Pops with how many sources
/// it has.
class _MangayomiAddRepoDialog extends StatefulWidget {
  const _MangayomiAddRepoDialog({required this.type});

  final MangayomiContentType type;

  @override
  State<_MangayomiAddRepoDialog> createState() =>
      _MangayomiAddRepoDialogState();
}

class _MangayomiAddRepoDialogState extends State<_MangayomiAddRepoDialog> {
  final _url = TextEditingController();
  bool _busy = false;
  String? _error;

  /// The list's file name; manga repos also use plain `index.json`.
  String get _file => switch (widget.type) {
    MangayomiContentType.video => 'anime_index.json',
    MangayomiContentType.manga => 'manga_index.json',
    MangayomiContentType.novel => 'novel_index.json',
  };

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  String? _problem(Uri? url) {
    final l10n = context.l10n;
    if (url == null || url.scheme != 'https' || url.host.isEmpty) {
      return l10n.srcUseHttps;
    }
    final manga = widget.type == MangayomiContentType.manga;
    final file = url.pathSegments.lastOrNull;
    if (file != _file && !(manga && file == 'index.json')) {
      return manga
          ? l10n.srcLinkEndEither(_file, 'index.json')
          : l10n.srcLinkEnd(_file);
    }
    if (sl<MangayomiManager>().repositories.contains(url)) {
      return l10n.srcHaveRepo;
    }
    return null;
  }

  Future<void> _submit() async {
    final url = Uri.tryParse(_url.text.trim());
    final problem = _problem(url);
    setState(() {
      _error = problem;
      _busy = problem == null;
    });
    if (problem != null) return;
    try {
      final sources = await sl<MangayomiManager>().addRepository(url!);
      if (mounted) Navigator.pop(context, sources.length);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = context.l10n.srcAddRepoFailed('$e');
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: AppColors.surface,
    title: Text(
      context.l10n.srcAddTypeRepo(
        _typeLabel(context.l10n, _typeName(widget.type)),
      ),
      style: AppText.headline,
    ),
    content: TextField(
      controller: _url,
      enabled: !_busy,
      autofocus: true,
      keyboardType: TextInputType.url,
      cursorColor: AppColors.accent,
      style: AppText.body.copyWith(color: AppColors.textPrimary),
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(
        labelText: context.l10n.srcRepoLink,
        hintText: 'https://…/$_file',
        hintStyle: AppText.body.copyWith(color: AppColors.textTertiary),
        helperText: context.l10n.srcPasteLinkEnd(_file),
        helperMaxLines: 2,
        errorText: _error,
        errorMaxLines: 4,
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.accent,
          foregroundColor: Colors.white,
        ),
        onPressed: _busy ? null : _submit,
        child: _busy
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(context.l10n.navTabsAdd),
      ),
    ],
  );
}
