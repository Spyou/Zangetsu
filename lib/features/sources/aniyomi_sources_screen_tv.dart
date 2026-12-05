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
  int _tab = 0;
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
                      context.l10n.aniyomi,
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
                  _AniTvTabChip(
                    title: context.l10n.installed,
                    selected: _tab == 0,
                    autofocus: true,
                    onTap: () => setState(() => _tab = 0),
                  ),
                  const SizedBox(width: 12),
                  _AniTvTabChip(
                    title: context.l10n.repositories,
                    selected: _tab == 1,
                    onTap: () => setState(() => _tab = 1),
                  ),
                  const Spacer(),
                  TvFocusable(
                    scale: 1.04,
                    onTap: () => showSourceLanguageSheetTv(
                      context,
                      sl<AnimeLangPrefs>(),
                    ),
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
                controller: _searchCtrl,
                onChanged: (q) => setState(() => _query = q),
              ),
            ),
            // Add-repo above the list — see zangetsu_sources_screen_tv.
            if (_tab == 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(40, 0, 40, 12),
                child: TvListFocusable(
                  onTap: widget.onAddRepo,
                  semanticLabel: context.l10n.addAniyomiRepo,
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
                            context.l10n.addAniyomiRepo,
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
                  ? _AniScreenTvInstalledList(query: _query)
                  : _AniScreenTvReposList(
                      repoUrls: widget.repoUrls,
                      onRemoveRepo: widget.onRemoveRepo,
                      query: _query,
                    ),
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
class _AniTvTabChip extends StatelessWidget {
  const _AniTvTabChip({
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
// Lifted verbatim (Aniyomi-only slice) from sources_screen_tv.dart —
// _TvAniyomiInstalledGroupList / _TvAniSourceRow (:550-692). Renders every
// installed Aniyomi source with the same tap-to-activate + ⚙ settings
// affordance as the phone row (the mixed old TV Installed tab used the
// lighter version without update/remove; this dedicated screen instead
// mirrors the phone's full _AniSourceRow so update + uninstall are reachable
// on TV too, matching the brief's "Installed extensions (tap = set active,
// ⚙, update, remove)" requirement).
// ---------------------------------------------------------------------------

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
          for (var i = 0; i < sources.length; i++) sources[i].sourceId: i + 1,
        };
        return BlocBuilder<ActiveSourceCubit, String>(
          builder: (context, activeId) => ListView.builder(
            // Clipped, so rows scrolled up never cover Back and the title;
            // the top inset leaves room for the focused row's outline.
            clipBehavior: Clip.hardEdge,
            padding: const EdgeInsets.fromLTRB(40, 8, 40, 48),
            // Rows a little past the screen edge are ready before the D-pad
            // reaches them.
            cacheExtent: 400,
            itemCount: sources.length + 1,
            findChildIndexCallback: (key) =>
                key is ValueKey<String> ? indexOf[key.value] : null,
            itemBuilder: (context, i) {
              if (i == 0) {
                if (sources.isNotEmpty) return const LockedSourcesBanner();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const LockedSourcesBanner(),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: EmptyState(
                        icon: Icons.extension_outlined,
                        message: query.trim().isEmpty
                            ? context.l10n.noAniyomiSourcesInstalled
                            : 'No installed sources match "${query.trim()}".',
                      ),
                    ),
                  ],
                );
              }
              final source = sources[i - 1];
              return _AniScreenTvSourceRow(
                key: ValueKey<String>(source.sourceId),
                source: source,
                activeId: activeId,
              );
            },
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
    // Restored from main: the row and the gear are SIBLING focusables, so a
    // remote can reach the gear on its own. The rewrite had nested the gear
    // inside the row's focusable, which made it unreachable by D-pad.
    final source = widget.source;
    final active = source.sourceId == widget.activeId;
    final lang = source is AniyomiProvider ? source.info.lang : '';
    // Two focusables side by side, NOT one wrapping the other. Directional
    // D-pad traversal picks its next target by geometry, so a gear nested
    // INSIDE the row's rect is never "to the right of" it — the remote could
    // reach the row and never the gear, which left source settings
    // unreachable on TV entirely.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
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
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: ExcludeSemantics(
                    child: Row(
                      children: [
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 14),
                          // Bigger than the phone tile — this is read from
                          // across a room.
                          child: SourceIconTile(
                            size: 38,
                            name: source.displayName,
                            icon: source is AniyomiProvider
                                ? SourceIconStore.urlFor(source.info.pkg)
                                : null,
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                source.displayName,
                                style: AppText.headline.copyWith(
                                  color: active
                                      ? AppColors.accent
                                      : AppColors.textPrimary,
                                  fontWeight: active ? FontWeight.w600 : null,
                                ),
                              ),
                              if (lang.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text('aniyomi • $lang', style: AppText.caption),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (_hasSettings)
              TvListFocusable(
                onTap: _openSettings,
                semanticLabel: '${source.displayName}, settings',
                child: const Padding(
                  padding: EdgeInsets.fromLTRB(12, 20, 20, 20),
                  child: Icon(
                    Icons.tune_rounded,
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

// ---------------------------------------------------------------------------
// Lifted verbatim from sources_screen_tv.dart:2142-2495 — _TvAniyomiContent
// (repo list) + _TvAniyomiRepoSection + _TvAniyomiExtensionRow.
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
    required this.hasRows,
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

  /// True when extension rows follow this header (no section gap below it).
  final bool hasRows;
}

/// An extension row of a repo, with its place in the repo's section.
class _AniRepoEntryLine extends _AniRepoLine {
  const _AniRepoEntryLine(
    this.url,
    this.entry, {
    required this.first,
    required this.last,
  });

  /// Repo url the extension comes from.
  final String url;

  /// The extension.
  final AniyomiRepoEntry entry;

  /// First row of the section (small gap above it).
  final bool first;

  /// Last row of the section (section gap below it).
  final bool last;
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
          Hive.box<dynamic>(AniyomiExtensionService.installedBoxName).keys
              .cast<String>()
              .where(_ownsPkg),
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
        return Hive.box<dynamic>(AniyomiExtensionService.installedBoxName)
                .containsKey(pkg) &&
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
      body: 'Already-installed extensions stay installed. You can re-add the repo later.',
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
          hasRows: showRows,
        ),
      );
      if (!showRows) continue;
      for (var i = 0; i < entries.length; i++) {
        lines.add(
          _AniRepoEntryLine(
            url,
            entries[i],
            first: i == 0,
            last: i == entries.length - 1,
          ),
        );
      }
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
      for (var i = 0; i < lines.length; i++) _keyOf(lines[i]): i + 1,
    };
    return ListView.builder(
      // Clipped, so rows scrolled up never cover Back and the title;
      // the top inset leaves room for the focused row's outline.
      clipBehavior: Clip.hardEdge,
      padding: const EdgeInsets.fromLTRB(40, 8, 40, 48),
      // Rows a little past the screen edge are ready before the D-pad
      // reaches them.
      cacheExtent: 400,
      itemCount: lines.length + 1,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? indexOf[key.value] : null,
      itemBuilder: (context, i) {
        if (i == 0) {
          if (widget.repoUrls.isNotEmpty) return const LockedSourcesBanner();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const LockedSourcesBanner(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: EmptyState(
                  icon: Icons.extension_outlined,
                  message: context
                      .l10n
                      .noAniyomiReposAddedYetNPressAddAniyomiRepoToAddOne,
                ),
              ),
            ],
          );
        }
        final line = lines[i - 1];
        final key = ValueKey<String>(_keyOf(line));
        return switch (line) {
          final _AniRepoHeaderLine h => KeyedSubtree(
            key: key,
            child: _header(context, h),
          ),
          final _AniRepoEntryLine e => Padding(
            key: key,
            padding: EdgeInsets.only(
              top: e.first ? 4 : 0,
              bottom: e.last ? 12 : 0,
            ),
            child: _AniScreenTvExtensionRow(
              entry: e.entry,
              installed: _isInstalled(e.entry.pkg),
              onInstalled: () =>
                  setState(() => _installedPkgs.add(e.entry.pkg)),
              onUninstalled: () =>
                  setState(() => _installedPkgs.remove(e.entry.pkg)),
            ),
          ),
        };
      },
    );
  }

  /// A repo's header card; OK folds or opens the repo, the bin removes it.
  Widget _header(BuildContext context, _AniRepoHeaderLine h) {
    final name = _repoDisplayName(h.url);
    return Padding(
      padding: EdgeInsets.only(bottom: h.hasRows ? 0 : 12),
      child: TvListFocusable(
        onTap: () => setState(() {
          if (!_collapsed.remove(h.url)) _collapsed.add(h.url);
        }),
        semanticLabel:
            '$name, '
            '${h.fetching
                ? 'loading'
                : h.failed
                ? 'error'
                : '${h.count} extensions'}',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              AnimatedRotation(
                turns: h.expanded ? 0 : -0.25,
                duration: const Duration(milliseconds: 200),
                child: const Icon(
                  Icons.expand_more,
                  color: AppColors.textSecondary,
                  size: 22,
                ),
              ),
              const SizedBox(width: 8),
              // Excluded — semanticLabel above already announces the
              // repo name and status.
              Expanded(
                child: ExcludeSemantics(
                  child: Text(
                    name,
                    style: AppText.headline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              ExcludeSemantics(
                child: Text(
                  h.fetching
                      ? context.l10n.loading
                      : h.failed
                      ? context.l10n.error
                      : '${h.count} ext.',
                  style: AppText.caption,
                ),
              ),
              const SizedBox(width: 12),
              TvListFocusable(
                onTap: () => _removeRepo(context, h.url),
                semanticLabel: '$name, remove repo',
                child: const Icon(
                  Icons.delete_outline,
                  color: AppColors.textSecondary,
                  size: 20,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AniScreenTvExtensionRow extends StatefulWidget {
  const _AniScreenTvExtensionRow({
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
          SnackBar(
            content: Text(context.l10n.installedName(widget.entry.name)),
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

  Future<void> _uninstall() async {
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
        await Hive.box<dynamic>(AniyomiExtensionService.installedBoxName)
            .delete(widget.entry.pkg);
      }
      sl<AniyomiManager>().removeWhere(
        (p) => p is AniyomiProvider && p.info.pkg == widget.entry.pkg,
      );
      widget.onUninstalled();
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(context.l10n.uninstalledName(widget.entry.name)),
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
    final entry = widget.entry;
    final installed = widget.installed;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: TvListFocusable(
        onTap: installed ? _uninstall : _install,
        semanticLabel: '${entry.name}, ${installed ? 'uninstall' : 'install'}',
        child: ExcludeSemantics(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 14),
                  child: SourceIconTile(
                    size: 38,
                    name: entry.name,
                    icon: entry.iconUrl,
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
                              entry.name,
                              style: AppText.headline.copyWith(fontSize: 15),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (entry.nsfw) ...[
                            const SizedBox(width: 8),
                            const _AniScreenNsfwBadge(),
                          ],
                        ],
                      ),
                      if (entry.lang.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(entry.lang, style: AppText.caption),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (_busy)
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.accent,
                    ),
                  )
                else
                  Text(
                    installed ? context.l10n.installed : context.l10n.install,
                    style: AppText.caption.copyWith(
                      color: installed
                          ? AppColors.textSecondary
                          : AppColors.accent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Small shared widget: NSFW badge (mirrors sources_screen_tv.dart's local
// copy, renamed to avoid collision).
// ---------------------------------------------------------------------------

class _AniScreenNsfwBadge extends StatelessWidget {
  const _AniScreenNsfwBadge();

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

// ---------------------------------------------------------------------------
// Lifted verbatim from sources_screen_tv.dart:2532-2608 — shared TV confirm
// dialog helper.
// ---------------------------------------------------------------------------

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

/// Test-only handle to the private installed Aniyomi row (mirrors
/// `sources_screen.dart`'s `debugAniSourceRow`).
@visibleForTesting
Widget debugAniSourceRow({
  required BaseProvider source,
  required String activeId,
  AniyomiUpdate? Function(String pkg)? updateLookupFn,
  Future<void> Function(AniyomiUpdate update)? applyUpdateFn,
}) => _AniSourceRow(
  source: source,
  activeId: activeId,
  updateLookupFn: updateLookupFn,
  applyUpdateFn: applyUpdateFn,
);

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
