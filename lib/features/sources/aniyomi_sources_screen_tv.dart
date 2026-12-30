// Aniyomi sources — TV (D-pad) UI.
part of 'aniyomi_sources_screen.dart';

// ---------------------------------------------------------------------------
// TV view
// ---------------------------------------------------------------------------

class _AniScreenTvView extends StatefulWidget {
  const _AniScreenTvView({
    required this.repoUrls,
    required this.onAddRepo,
    required this.onRemoveRepo,
  });

  final List<String> repoUrls;
  final VoidCallback onAddRepo;
  final void Function(String url) onRemoveRepo;

  @override
  State<_AniScreenTvView> createState() => _AniScreenTvViewState();
}

class _AniScreenTvViewState extends State<_AniScreenTvView> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Aniyomi is Android-only (native extension host) — the old TV screen
    // gated this whole section behind Platform.isAndroid; preserve that here.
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
                      context.l10n.aniyomiIsnTAvailableOnThisDevice,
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
    return ListenableBuilder(
      listenable: sl<AniyomiManager>(),
      builder: (context, _) {
        final installed = sl<AniyomiManager>().all.length;
        return TvSourcesPage(
          icon: Icons.movie_filter_outlined,
          tint: const Color(0xFF4DD68C),
          title: context.l10n.aniyomi,
          subtitle: '$installed installed',
          search: _searchCtrl,
          onSearch: (q) => setState(() => _query = q),
          tabs: [
            TvSourcesTab(
              icon: Icons.download_done_rounded,
              label: context.l10n.installed,
              count: installed,
              help: 'Choose the source to use, and set it up',
              body: _AniScreenTvInstalledList(query: _query),
            ),
            TvSourcesTab(
              icon: Icons.cloud_outlined,
              label: context.l10n.repositories,
              count: widget.repoUrls.length,
              help: 'Install and update sources from your repositories',
              body: _AniScreenTvReposList(
                repoUrls: widget.repoUrls,
                onRemoveRepo: widget.onRemoveRepo,
                query: _query,
              ),
            ),
            TvSourcesTab(
              icon: Icons.language_rounded,
              label: context.l10n.languages,
              help: 'Show only the languages you want',
              body: TvSourceLanguages(prefs: sl<AnimeLangPrefs>()),
            ),
          ],
          actions: [
            TvSourcesAction(
              icon: Icons.add_rounded,
              label: context.l10n.addAniyomiRepo,
              help: context.l10n.pasteRepoBaseUrlAniyomiTv,
              onTap: widget.onAddRepo,
            ),
          ],
        );
      },
    );
  }
}

/// The Installed tab as ONE lazy list: source rows are built only as they
/// scroll into view. With a hundred or more extensions the old column built
/// every row (icon, gear, focus halo) on each change and every scroll step,
/// which made the page crawl on a TV.
class _AniScreenTvInstalledList extends StatelessWidget {
  const _AniScreenTvInstalledList({this.query = ''});

  /// Live search query — filters the rows by name and language.
  final String query;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: sl<AniyomiManager>(),
      builder: (context, _) {
        final sources = sl<AniyomiManager>().all
            .where(
              (p) => sourceSearchMatches(
                query,
                p.displayName,
                p is AniyomiProvider ? p.info.lang : null,
              ),
            )
            .toList();
        // Row positions by key, so a row keeps its state (settings gear)
        // when the rows above it change.
        final indexOf = <String, int>{
          for (var i = 0; i < sources.length; i++) sources[i].sourceId: i,
        };
        return BlocBuilder<ActiveSourceCubit, String>(
          builder: (context, activeId) => TvSourcesList(
            itemCount: sources.length,
            indexOf: (key) =>
                key is ValueKey<String> ? indexOf[key.value] : null,
            emptyIcon: Icons.extension_outlined,
            emptyMessage: query.trim().isEmpty
                ? context.l10n.noAniyomiSourcesInstalled
                : 'No installed sources match "${query.trim()}".',
            itemBuilder: (context, i) => _AniScreenTvSourceRow(
              key: ValueKey<String>(sources[i].sourceId),
              source: sources[i],
              activeId: activeId,
            ),
          ),
        );
      },
    );
  }
}

class _AniScreenTvSourceRow extends StatefulWidget {
  const _AniScreenTvSourceRow({
    super.key,
    required this.source,
    required this.activeId,
    this.hasSettingsOverride,
  });

  final BaseProvider source;
  final String activeId;

  /// Test-only: whether the source reports settings, which normally comes from
  /// a platform channel no widget test can answer. Kept from main — this
  /// rewrite dropped it, and with it the only test of the row's D-pad focus.
  final bool? hasSettingsOverride;

  @override
  State<_AniScreenTvSourceRow> createState() => _AniScreenTvSourceRowState();
}

class _AniScreenTvSourceRowState extends State<_AniScreenTvSourceRow> {
  bool _hasSettings = false;

  @override
  void initState() {
    super.initState();
    _checkSettings();
  }

  @override
  void didUpdateWidget(_AniScreenTvSourceRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.sourceId != widget.source.sourceId) {
      _hasSettings = false;
      _checkSettings();
    }
  }

  Future<void> _checkSettings() async {
    final override = widget.hasSettingsOverride;
    if (override != null) {
      if (mounted) setState(() => _hasSettings = override);
      return;
    }
    final src = widget.source;
    if (src is! AniyomiProvider) return;
    final has = await AniyomiExtensionService().hasSourceSettings(src.info.id);
    if (mounted) setState(() => _hasSettings = has);
  }

  Future<void> _openSettings() async {
    final src = widget.source;
    if (src is! AniyomiProvider) return;
    await AniyomiExtensionService().openSourceSettings(src.info.id);
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final name = source.displayName;
    final active = source.sourceId == widget.activeId;
    final lang = source is AniyomiProvider ? source.info.lang : '';
    // The gear sits beside the row, never inside it: D-pad moves pick the next
    // control by position, so one nested in the row could not be reached.
    return TvSourceRow(
      name: name,
      detail: lang.isEmpty ? null : 'aniyomi • $lang',
      iconUrl: source is AniyomiProvider
          ? SourceIconStore.urlFor(source.info.pkg)
          : null,
      value: active ? 'In use' : null,
      valueAccent: true,
      help: active
          ? 'This is the source you are using now'
          : 'OK to use this source',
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
        if (_hasSettings)
          TvSourceButton(
            icon: Icons.tune_rounded,
            semanticLabel: '$name, settings',
            help: 'Settings for $name',
            onTap: _openSettings,
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Repositories
// ---------------------------------------------------------------------------

/// Fetch state of one repo's extension index.
class _AniRepoFetch {
  /// The index once fetched; null while loading or after an error.
  List<AniyomiRepoEntry>? entries;

  /// True until the fetch finishes, either way.
  bool fetching = true;

  /// The fetch error, if it failed.
  String? error;
}

/// One line of the lazy Repositories list: a repo's header card, or one of
/// its extension rows.
sealed class _AniRepoLine {
  const _AniRepoLine();
}

/// A repo header card: name, status / extension count, fold and remove.
class _AniRepoHeaderLine extends _AniRepoLine {
  const _AniRepoHeaderLine({
    required this.url,
    required this.fetching,
    required this.failed,
    required this.count,
    required this.expanded,
    required this.first,
  });

  /// Repo url the header stands for.
  final String url;

  /// True while the repo's index is still loading.
  final bool fetching;

  /// True when the repo's index failed to load.
  final bool failed;

  /// Number of extensions shown for the repo (after search and languages).
  final int count;

  /// Whether the repo is folded open (the arrow's direction).
  final bool expanded;

  /// True for the topmost repo, which needs no gap above it.
  final bool first;
}

/// An extension row of a repo.
class _AniRepoEntryLine extends _AniRepoLine {
  const _AniRepoEntryLine(this.url, this.entry);

  /// Repo url the extension comes from.
  final String url;

  /// The extension.
  final AniyomiRepoEntry entry;
}

/// The Repositories tab as ONE lazy list: repo headers and extension rows
/// are built only as they scroll into view. Every repo's index is fetched
/// here once, instead of in a widget per repo that built all of its rows at
/// once — with a hundred or more extensions that made the page crawl on a TV.
class _AniScreenTvReposList extends StatefulWidget {
  const _AniScreenTvReposList({
    required this.repoUrls,
    required this.onRemoveRepo,
    this.query = '',
  });

  /// Repo urls in the order they are shown.
  final List<String> repoUrls;

  /// Removes a repo (after the user confirms).
  final void Function(String url) onRemoveRepo;

  /// Live search query — filters the fetched entries; a non-empty query also
  /// forces every repo open and hides a repo entirely when nothing matches.
  final String query;

  @override
  State<_AniScreenTvReposList> createState() => _AniScreenTvReposListState();
}

/// Owns every repo's fetch, the folded repos and the installed set.
class _AniScreenTvReposListState extends State<_AniScreenTvReposList> {
  /// Index fetch state per repo url.
  final Map<String, _AniRepoFetch> _fetches = {};

  /// Repo urls of the repos folded shut.
  final Set<String> _collapsed = {};

  /// Packages installed for the active profile, read once for all repos.
  final Set<String> _installedPkgs = {};

  final AnimeLangPrefs? _langPrefs = sl.isRegistered<AnimeLangPrefs>()
      ? sl<AnimeLangPrefs>()
      : null;

  @override
  void initState() {
    super.initState();
    _langPrefs?.addListener(_onLangsChanged);
    _loadInstalled();
    _syncFetches();
  }

  @override
  void didUpdateWidget(_AniScreenTvReposList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repoUrls != widget.repoUrls) _syncFetches();
  }

  @override
  void dispose() {
    _langPrefs?.removeListener(_onLangsChanged);
    super.dispose();
  }

  /// Re-filters the rows when the enabled languages change.
  void _onLangsChanged() {
    if (mounted) setState(() {});
  }

  /// Starts fetching repos that were added and forgets removed ones.
  void _syncFetches() {
    final urls = widget.repoUrls.toSet();
    _fetches.removeWhere((url, _) => !urls.contains(url));
    _collapsed.removeWhere((url) => !urls.contains(url));
    for (final url in widget.repoUrls) {
      if (_fetches.containsKey(url)) continue;
      final fetch = _AniRepoFetch();
      _fetches[url] = fetch;
      _fetch(url, fetch);
    }
  }

  /// Reads the active profile's installed packages once, for all repos.
  void _loadInstalled() {
    try {
      if (Hive.isBoxOpen(AniyomiExtensionService.installedBoxName)) {
        _installedPkgs.addAll(
          Hive.box<dynamic>(
            AniyomiExtensionService.installedBoxName,
          ).keys.cast<String>().where(_ownsPkg),
        );
      }
    } catch (_) {}
  }

  /// Installed for the ACTIVE profile (the APK itself is shared).
  bool _ownsPkg(String pkg) =>
      !sl.isRegistered<AniyomiManager>() || sl<AniyomiManager>().owns(pkg);

  /// Whether [pkg] is installed for the active profile.
  bool _isInstalled(String pkg) {
    if (_installedPkgs.contains(pkg)) return true;
    try {
      if (Hive.isBoxOpen(AniyomiExtensionService.installedBoxName)) {
        return Hive.box<dynamic>(
              AniyomiExtensionService.installedBoxName,
            ).containsKey(pkg) &&
            _ownsPkg(pkg);
      }
    } catch (_) {}
    return false;
  }

  /// Loads [url]'s index into [fetch]; dropped if the repo was removed (or
  /// removed and re-added) meanwhile.
  Future<void> _fetch(String url, _AniRepoFetch fetch) async {
    try {
      final entries = await AniyomiRepo.fetchIndex(url);
      if (mounted && identical(_fetches[url], fetch)) {
        setState(() {
          fetch.entries = entries;
          fetch.fetching = false;
        });
      }
    } catch (e) {
      if (mounted && identical(_fetches[url], fetch)) {
        setState(() {
          fetch.error = e.toString();
          fetch.fetching = false;
        });
      }
    }
  }

  /// Short name of a repo: `owner/repo` from its url, else its host.
  String _repoDisplayName(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final segs = uri.pathSegments;
    if (segs.length >= 2) return '${segs[0]}/${segs[1]}';
    return uri.host;
  }

  /// Asks, then removes the repo at [url].
  Future<void> _removeRepo(BuildContext context, String url) async {
    final ok = await _aniScreenTvConfirm(
      context,
      title: context.l10n.removeRepo,
      body:
          'Already-installed extensions stay installed. You can re-add the repo later.',
      confirmLabel: context.l10n.removeDownloadTooltip,
    );
    if (!ok) return;
    widget.onRemoveRepo(url);
  }

  /// The lines in order: each repo's header, then (when open) its extensions
  /// filtered by the search and the enabled languages. The language set is
  /// worked out once here, not once per repo.
  List<_AniRepoLine> _lines() {
    final searching = widget.query.trim().isNotEmpty;
    final enabled = _langPrefs == null
        ? null
        : (_langPrefs.enabled ?? defaultSourceLangs());
    final lines = <_AniRepoLine>[];
    for (final url in widget.repoUrls) {
      final fetch = _fetches[url];
      if (fetch == null) continue;
      final entries = [
        for (final e in fetch.entries ?? const <AniyomiRepoEntry>[])
          if (sourceSearchMatches(widget.query, e.name, e.lang) &&
              (enabled == null || sourceLangVisible(e.lang, enabled)))
            e,
      ];
      final failed = fetch.error != null;
      // While searching, a fully-loaded repo with zero matches disappears.
      if (searching && !fetch.fetching && !failed && entries.isEmpty) {
        continue;
      }
      final expanded = !_collapsed.contains(url);
      final showRows =
          (expanded || searching) && !fetch.fetching && entries.isNotEmpty;
      lines.add(
        _AniRepoHeaderLine(
          url: url,
          fetching: fetch.fetching,
          failed: failed,
          count: entries.length,
          expanded: expanded,
          first: lines.isEmpty,
        ),
      );
      if (!showRows) continue;
      lines.addAll(entries.map((e) => _AniRepoEntryLine(url, e)));
    }
    return lines;
  }

  /// Stable key of a line, so a row keeps its state (install spinner) when
  /// the lines above it change.
  String _keyOf(_AniRepoLine line) => switch (line) {
    final _AniRepoHeaderLine h => 'h\u0000${h.url}',
    final _AniRepoEntryLine e => 'e\u0000${e.url}\u0000${e.entry.pkg}',
  };

  @override
  Widget build(BuildContext context) {
    final lines = _lines();
    final indexOf = <String, int>{
      for (var i = 0; i < lines.length; i++) _keyOf(lines[i]): i,
    };
    return TvSourcesList(
      itemCount: lines.length,
      indexOf: (key) => key is ValueKey<String> ? indexOf[key.value] : null,
      emptyIcon: Icons.extension_outlined,
      emptyMessage: widget.repoUrls.isEmpty
          ? context.l10n.noAniyomiReposAddedYetNPressAddAniyomiRepoToAddOne
          : context.l10n.noExtensionsMatchQuery(widget.query.trim()),
      itemBuilder: (context, i) {
        final line = lines[i];
        final key = ValueKey<String>(_keyOf(line));
        return switch (line) {
          final _AniRepoHeaderLine h => KeyedSubtree(
            key: key,
            child: _header(context, h),
          ),
          final _AniRepoEntryLine e => _AniScreenTvExtensionRow(
            key: key,
            entry: e.entry,
            installed: _isInstalled(e.entry.pkg),
            onInstalled: () => setState(() => _installedPkgs.add(e.entry.pkg)),
            onUninstalled: () =>
                setState(() => _installedPkgs.remove(e.entry.pkg)),
          ),
        };
      },
    );
  }

  /// A repo's header: OK folds or opens it, the bin removes it.
  Widget _header(BuildContext context, _AniRepoHeaderLine h) {
    final name = _repoDisplayName(h.url);
    return TvSourceGroup(
      title: name,
      detail: h.fetching
          ? context.l10n.loading
          : h.failed
          ? context.l10n.error
          : '${h.count} extension${h.count == 1 ? '' : 's'}',
      open: h.expanded,
      first: h.first,
      semanticLabel:
          '$name, '
          '${h.fetching
              ? 'loading'
              : h.failed
              ? 'error'
              : '${h.count} extensions'}',
      onToggle: () => setState(() {
        if (!_collapsed.remove(h.url)) _collapsed.add(h.url);
      }),
      actions: [
        TvSourceButton(
          icon: Icons.delete_outline_rounded,
          semanticLabel: '$name, remove repo',
          help: context.l10n.removeRepo,
          onTap: () => _removeRepo(context, h.url),
        ),
      ],
    );
  }
}

class _AniScreenTvExtensionRow extends StatefulWidget {
  const _AniScreenTvExtensionRow({
    super.key,
    required this.entry,
    required this.installed,
    required this.onInstalled,
    required this.onUninstalled,
  });

  final AniyomiRepoEntry entry;
  final bool installed;
  final VoidCallback onInstalled;
  final VoidCallback onUninstalled;

  @override
  State<_AniScreenTvExtensionRow> createState() =>
      _AniScreenTvExtensionRowState();
}

class _AniScreenTvExtensionRowState extends State<_AniScreenTvExtensionRow> {
  bool _busy = false;

  Future<void> _install() async {
    final l10n = context.l10n;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final mgr = sl<AniyomiManager>();
      await AniyomiExtensionService().installFromRepo(
        widget.entry,
        manager: mgr,
      );
      widget.onInstalled();
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(l10n.installedName(widget.entry.name))),
        );
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.installFailed('$e'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uninstall() async {
    final l10n = context.l10n;
    final ok = await _aniScreenTvConfirm(
      context,
      title: context.l10n.uninstallNameQuestion(widget.entry.name),
      body: context.l10n.thisRemovesTheExtensionFromYourInstalledSources,
      confirmLabel: context.l10n.uninstall,
    );
    if (!ok) return;
    if (!mounted) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      // Another profile may still have it: then only this profile's copy goes.
      if (!await sl<AniyomiManager>().releaseExtension(widget.entry.pkg)) {
        widget.onUninstalled();
        return;
      }
      if (Hive.isBoxOpen(AniyomiExtensionService.installedBoxName)) {
        await Hive.box<dynamic>(
          AniyomiExtensionService.installedBoxName,
        ).delete(widget.entry.pkg);
      }
      sl<AniyomiManager>().removeWhere(
        (p) => p is AniyomiProvider && p.info.pkg == widget.entry.pkg,
      );
      widget.onUninstalled();
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(l10n.uninstalledName(widget.entry.name))),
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
    final entry = widget.entry;
    final installed = widget.installed;
    return TvSourceRow(
      name: entry.name,
      detail: entry.lang,
      iconUrl: entry.iconUrl,
      nsfw: entry.nsfw,
      busy: _busy,
      value: installed ? context.l10n.installed : context.l10n.install,
      valueAccent: !installed,
      help: installed
          ? 'OK to uninstall ${entry.name}'
          : 'OK to install ${entry.name}',
      semanticLabel: '${entry.name}, ${installed ? 'uninstall' : 'install'}',
      onTap: installed ? _uninstall : _install,
    );
  }
}

Future<bool> _aniScreenTvConfirm(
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
// Lifted verbatim from sources_screen_tv.dart:2759-2842 — Add-Aniyomi-repo
// dialog (TV variant).
// ---------------------------------------------------------------------------

class _AniScreenTvAddRepoDialog extends StatefulWidget {
  const _AniScreenTvAddRepoDialog();

  @override
  State<_AniScreenTvAddRepoDialog> createState() =>
      _AniScreenTvAddRepoDialogState();
}

class _AniScreenTvAddRepoDialogState extends State<_AniScreenTvAddRepoDialog> {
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
      title: Text(context.l10n.addAniyomiRepo, style: AppText.headline),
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
                labelText: context.l10n.repoBaseUrl,
                hintText: context.l10n.repoBaseUrlHint,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              context.l10n.pasteRepoBaseUrlAniyomiTv,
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

/// Test-only handle to the private TV installed-source row. Kept from main.
@visibleForTesting
Widget debugAniTvSourceRow({
  required BaseProvider source,
  required String activeId,
  bool hasSettings = true,
}) => _AniScreenTvSourceRow(
  source: source,
  activeId: activeId,
  hasSettingsOverride: hasSettings,
);
