import '../../core/ui/floating_glass_header.dart';
import 'locked_sources_banner.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/global_messenger.dart';
import 'package:watch_app/core/hive/safe_box.dart';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:hive/hive.dart';

import '../../core/di/injector.dart';
import '../../core/hive/source_icon_store.dart';
import '../../core/ui/source_icon_tile.dart';
import '../../core/i18n/source_languages.dart';
import '../../core/prefs/source_lang_prefs.dart';
import '../../core/repository/source_actions.dart' as source_actions;
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mihon/mihon_manager.dart';
import '../../core/mihon/mihon_provider.dart';
import '../../core/mihon/mihon_update.dart';
import '../../core/state/active_source_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import 'source_language_sheet.dart';
import '../../core/ui/states.dart';
import 'mihon_repo_tab.dart'
    show kMihonReposBoxName, MihonAddRepoDialog, MihonRepoTab;
import 'sources_search_field.dart';
import 'sources_ui.dart';
import '../../core/ui/app_dialog.dart';
import '../../l10n/l10n.dart';

/// Dedicated Mihon (manga) ecosystem screen — Installed + Repositories in one
/// scroll. Structural twin of `AniyomiSourcesScreen`
/// (`lib/features/sources/aniyomi_sources_screen.dart`) — deliberately
/// duplicated rather than shared (spec Decision 3).
///
/// Unlike `AniyomiSourcesScreen`, this is phone-only. That screen carries a
/// full TV branch because it's reachable from both the phone and TV hub
/// views; the Mihon hub row (`ProvidersHubScreen`) is phone-only by spec, so
/// nothing ever routes here on TV and a TV branch would be dead code.
///
/// Mihon sources have NO enable/disable switch — a tap sets the source
/// active, matching the Aniyomi screen exactly.
class MihonSourcesScreen extends StatefulWidget {
  const MihonSourcesScreen({super.key});

  @override
  State<MihonSourcesScreen> createState() => _MihonSourcesScreenState();
}

class _MihonSourcesScreenState extends State<MihonSourcesScreen> {
  // ── Mihon repo state (moved-pattern twin of _AniyomiSourcesScreenState) ──
  List<String> _mihonRepoUrls = [];

  @override
  void initState() {
    super.initState();
    _loadMihonRepos();
  }

  Future<void> _loadMihonRepos() async {
    if (!Hive.isBoxOpen(kMihonReposBoxName)) {
      await openBoxSafely<String>(kMihonReposBoxName);
    }
    final box = Hive.box<String>(kMihonReposBoxName);
    if (mounted) setState(() => _mihonRepoUrls = _visibleRepos(box));
  }

  /// The repos the ACTIVE profile has added (the list in the box is shared).
  List<String> _visibleRepos(Box<String> box) =>
      sl.isRegistered<ProfileSources>()
      ? sl<ProfileSources>().ownedOf(ProfileSources.nsMihonRepo, box.values)
      : box.values.toList();

  Future<void> _addMihonRepo(String url) async {
    if (!Hive.isBoxOpen(kMihonReposBoxName)) {
      await openBoxSafely<String>(kMihonReposBoxName);
    }
    final box = Hive.box<String>(kMihonReposBoxName);
    final owners = sl.isRegistered<ProfileSources>()
        ? sl<ProfileSources>()
        : null;
    if (owners != null && owners.isLocked) {
      showGlobalSnack("This profile uses the main profile's sources.");
      return;
    }
    final existed = box.values.contains(url);
    if (existed &&
        (owners == null || owners.isVisible(ProfileSources.nsMihonRepo, url))) {
      return;
    }
    if (!existed) await box.add(url);
    await owners?.addOwner(
      ProfileSources.nsMihonRepo,
      url,
      alreadyOnDevice: existed,
    );
    if (mounted) setState(() => _mihonRepoUrls = _visibleRepos(box));
  }

  Future<void> _removeMihonRepo(String url) async {
    if (!Hive.isBoxOpen(kMihonReposBoxName)) return;
    final box = Hive.box<String>(kMihonReposBoxName);
    final key = box
        .toMap()
        .entries
        .where((e) => e.value == url)
        .map((e) => e.key)
        .firstOrNull;
    final owners = sl.isRegistered<ProfileSources>()
        ? sl<ProfileSources>()
        : null;
    if (owners != null && owners.isLocked) {
      showGlobalSnack("This profile uses the main profile's sources.");
      return;
    }
    // Only this profile's copy goes; the repo is dropped when nobody has it.
    final last =
        owners == null ||
        await owners.removeOwner(ProfileSources.nsMihonRepo, url);
    if (key != null && last) await box.delete(key);
    if (mounted) setState(() => _mihonRepoUrls = _visibleRepos(box));
  }

  /// Shows the add-repo dialog and, on a chosen URL, persists it directly.
  Future<void> _showAddMihonRepoDialog(BuildContext context) async {
    final Set<String> alreadyAdded = {};
    if (Hive.isBoxOpen(kMihonReposBoxName)) {
      alreadyAdded.addAll(_visibleRepos(Hive.box<String>(kMihonReposBoxName)));
    }
    final url = await showDialog<String>(
      context: context,
      builder: (_) => MihonAddRepoDialog(alreadyAddedUrls: alreadyAdded),
    );
    if (url == null || url.isEmpty) return;
    await _addMihonRepo(url);
  }

  @override
  Widget build(BuildContext context) {
    return _MihonScreenPhoneView(
      repoUrls: _mihonRepoUrls,
      onAddRepo: () => _showAddMihonRepoDialog(context),
      onRemoveRepo: _removeMihonRepo,
    );
  }
}

// ---------------------------------------------------------------------------
// Phone view
// ---------------------------------------------------------------------------

class _MihonScreenPhoneView extends StatefulWidget {
  const _MihonScreenPhoneView({
    required this.repoUrls,
    required this.onAddRepo,
    required this.onRemoveRepo,
  });

  final List<String> repoUrls;
  final VoidCallback onAddRepo;
  final void Function(String url) onRemoveRepo;

  @override
  State<_MihonScreenPhoneView> createState() => _MihonScreenPhoneViewState();
}

class _MihonScreenPhoneViewState extends State<_MihonScreenPhoneView> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: AppColors.bg,
        appBar: floatingGlassPageAppBar(
          AppBar(
            title: Text(context.l10n.mihon, style: AppText.barTitle),
            actions: [
              if (useMobileGlassHeader)
                FloatingGlassClusterAction(
                  icon: Icons.add_rounded,
                  tooltip: context.l10n.addMihonRepo,
                  onPressed: widget.onAddRepo,
                ),
              IconButton(
                tooltip: context.l10n.languages,
                icon: const Icon(Icons.language_rounded),
                onPressed: () => showSourceLanguageSheet(
                  context,
                  sl<MangaLangPrefs>(),
                  // Offer what's installed, not just the built-in list —
                  // otherwise a language this screen hides has no row to
                  // turn it back on.
                  present: presentLangCodes(
                    sl<MihonManager>().all,
                    (p) => p.info.lang,
                  ),
                ),
              ),
            ],
            bottom: sourcesTabBar([
              context.l10n.installed,
              context.l10n.repositories,
              'Updates',
            ]),
          ),
        ),
        floatingActionButton: useMobileGlassHeader
            ? null
            : sourcesFab(
                onPressed: widget.onAddRepo,
                label: context.l10n.addMihonRepo,
              ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: SourcesSearchField(
                controller: _searchCtrl,
                onChanged: (q) => setState(() => _query = q),
              ),
            ),
            const LockedSourcesBanner(),
            Expanded(
              child: TabBarView(
                children: [
                  ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                    children: [_MihonInstalledGroup(query: _query)],
                  ),
                  // MihonRepoTab brings its own scrollable ListView.builder +
                  // padding; wrapping it in another ListView gives the inner
                  // list unbounded height and it renders blank, so mount it
                  // directly (same reasoning as AniyomiRepoTab's host).
                  MihonRepoTab(
                    repoUrls: widget.repoUrls,
                    onRemoveRepo: widget.onRemoveRepo,
                    query: _query,
                  ),
                  _MihonUpdatesTab(repoUrls: widget.repoUrls),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Updates tab: installed extensions with a newer version in their repo.
class _MihonUpdatesTab extends StatelessWidget {
  const _MihonUpdatesTab({required this.repoUrls});
  final List<String> repoUrls;

  @override
  Widget build(BuildContext context) {
    final mgr = sl<MihonManager>();
    return ListenableBuilder(
      listenable: mgr,
      builder: (context, _) => SourceUpdatesTab(
        items: [
          for (final url in repoUrls)
            for (final u in mgr.updatesFor(url))
              SourceUpdateItem(
                id: '$url|${u.pkg}',
                name: u.name,
                detail: 'Update to v${u.availableVersion}',
                apply: () async {
                  final done = await MihonExtensionService().installFromRepo(
                    u.entry,
                    manager: mgr,
                  );
                  if (done.isEmpty) throw Exception('install failed');
                  mgr.clearUpdatesForPkg(u.pkg);
                },
              ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Installed tab — Mihon group + source row. Structural twin of
// aniyomi_sources_screen.dart's _AniyomiInstalledGroup / _AniSourceRow.
// ---------------------------------------------------------------------------

class _MihonInstalledGroup extends StatefulWidget {
  const _MihonInstalledGroup({this.query = ''});

  final String query;

  @override
  State<_MihonInstalledGroup> createState() => _MihonInstalledGroupState();
}

class _MihonInstalledGroupState extends State<_MihonInstalledGroup> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final langPrefs = sl.isRegistered<MangaLangPrefs>()
        ? sl<MangaLangPrefs>()
        : null;
    return ListenableBuilder(
      // The language prefs too, not just the manager: the globe in this
      // screen's app bar edits them, and without listening the list it edits
      // sat unchanged until something else happened to rebuild it.
      listenable: Listenable.merge([sl<MihonManager>(), langPrefs]),
      builder: (context, _) {
        final query = widget.query;
        var sources = sl<MihonManager>().all
            .where(
              (p) => sourceSearchMatches(query, p.displayName, p.info.lang),
            )
            .toList();
        // Respect the language filter here as well. It used to apply only in
        // the picker and the browse list, so choosing English still left this
        // screen showing MangaDex's 61 languages — with the button that sets
        // the filter right at the top of it.
        final langs = langPrefs?.enabled ?? defaultSourceLangs();
        sources = visibleInstalledSources(
          sources,
          langs,
          pkgOf: (p) => p.pkg,
          langOf: (p) => p.info.lang,
        );
        // Group by extension package so a multi-language extension (MangaDex is a
        // SourceFactory that yields one source PER LANGUAGE) collapses to ONE row
        // instead of ~40 — matching Mihon's Extensions list. Which languages you
        // actually browse is chosen in the source picker, not in this management
        // list. Insertion order preserved (MihonManager.all is a LinkedHashMap).
        final byPkg = <String, List<MihonProvider>>{};
        for (final s in sources) {
          (byPkg[s.pkg] ??= <MihonProvider>[]).add(s);
        }
        final groups = byPkg.values.toList();
        if (sources.isEmpty) {
          return EmptyState(
            icon: Icons.menu_book_outlined,
            message: query.trim().isEmpty
                ? context.l10n.noMihonSourcesInstalled
                : 'No installed sources match "${query.trim()}".',
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
                child: Row(
                  children: [
                    AnimatedRotation(
                      turns: _expanded ? 0 : -0.25,
                      duration: const Duration(milliseconds: 200),
                      child: const Icon(
                        Icons.expand_more,
                        color: AppColors.textTertiary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        'MIHON',
                        style: AppText.overline.copyWith(
                          color: AppColors.textTertiary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${groups.length}',
                      style: AppText.overline.copyWith(
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              // A live search forces the group open so matches are visible.
              child: !(_expanded || query.trim().isNotEmpty)
                  ? const SizedBox(width: double.infinity)
                  : BlocBuilder<ActiveSourceCubit, String>(
                      builder: (context, activeId) => Container(
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Column(
                          children: [
                            for (var i = 0; i < groups.length; i++) ...[
                              if (i > 0)
                                const Divider(
                                  height: 0.5,
                                  thickness: 0.5,
                                  color: AppColors.hairline,
                                ),
                              // One source → the normal row (unchanged). A
                              // multi-language extension → one collapsible group.
                              if (groups[i].length == 1)
                                _MihonSourceRow(
                                  source: groups[i].first,
                                  activeId: activeId,
                                )
                              else
                                _MihonExtensionGroup(
                                  sources: groups[i],
                                  activeId: activeId,
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 18),
          ],
        );
      },
    );
  }
}

/// A multi-language Mihon extension (e.g. MangaDex) shown as ONE collapsible
/// row — its per-language sources are revealed on tap. Mirrors Mihon's
/// Extensions list; which language you actually browse is chosen in the source
/// picker. Each revealed row is the same [_MihonSourceRow] as a single-language
/// source, so activate / settings / uninstall behave identically (uninstall
/// removes the whole extension — all its languages).
class _MihonExtensionGroup extends StatefulWidget {
  const _MihonExtensionGroup({required this.sources, required this.activeId});

  final List<MihonProvider> sources;
  final String activeId;

  @override
  State<_MihonExtensionGroup> createState() => _MihonExtensionGroupState();
}

class _MihonExtensionGroupState extends State<_MihonExtensionGroup> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    // Sources of one extension share a display name; sort the revealed rows by
    // language so the expanded list reads predictably.
    final rows = [...widget.sources]
      ..sort((a, b) => a.info.lang.compareTo(b.info.lang));
    final name = rows.first.displayName;
    // Highlight the extension while any of its languages is the active source.
    final active = rows.any((s) => s.sourceId == widget.activeId);
    return Column(
      children: [
        InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                // Every language of a multi-language extension is one
                // package, so the whole group shares one icon.
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 12),
                  child: SourceIconTile(
                    name: name,
                    icon: SourceIconStore.urlFor(rows.first.pkg),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        name,
                        style: AppText.headline.copyWith(
                          color: active
                              ? AppColors.accent
                              : AppColors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        context.l10n.languageCount(rows.length),
                        style: AppText.caption,
                      ),
                    ],
                  ),
                ),
                AnimatedRotation(
                  turns: _expanded ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: const Icon(
                    Icons.expand_more,
                    color: AppColors.textTertiary,
                    size: 22,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: !_expanded
              ? const SizedBox(width: double.infinity)
              : ColoredBox(
                  // Slightly recessed so the revealed per-language rows read as
                  // nested under the extension.
                  color: AppColors.bg,
                  child: Column(
                    children: [
                      for (final s in rows) ...[
                        const Divider(
                          height: 0.5,
                          thickness: 0.5,
                          color: AppColors.hairline,
                        ),
                        _MihonSourceRow(source: s, activeId: widget.activeId),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

/// Single Mihon source row in the Installed tab. Tapping makes it the active
/// source. No enable/disable switch — Mihon sources are always active.
///
/// [source] is typed [MihonProvider] directly rather than the generic
/// `BaseProvider` the Aniyomi twin uses: [MihonManager] already stores
/// `Map<String, MihonProvider>` (not the mixed-provider map `AniyomiManager`
/// stores), so there's no `is AniyomiProvider` narrowing to replicate here.
class _MihonSourceRow extends StatefulWidget {
  const _MihonSourceRow({
    required this.source,
    required this.activeId,
    this.updateLookupFn,
    this.applyUpdateFn,
  });

  final MihonProvider source;
  final String activeId;

  /// Test seam: overrides the live `MihonManager.updateFor` lookup. When
  /// non-null the button also skips the `AnimatedBuilder` so widget tests
  /// stay deterministic.
  final MihonUpdate? Function(String pkg)? updateLookupFn;

  /// Test seam: overrides the real install-from-repo apply flow.
  final Future<void> Function(MihonUpdate update)? applyUpdateFn;

  @override
  State<_MihonSourceRow> createState() => _MihonSourceRowState();
}

class _MihonSourceRowState extends State<_MihonSourceRow> {
  bool _hasSettings = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _checkSettings();
  }

  @override
  void didUpdateWidget(_MihonSourceRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The element may be recycled for a different source when the list is
    // filtered/reordered (e.g. search) — re-query so the gear reflects the
    // source now shown rather than a stale cached result.
    if (oldWidget.source.sourceId != widget.source.sourceId) {
      _hasSettings = false;
      _checkSettings();
    }
  }

  Future<void> _checkSettings() async {
    final has = await MihonExtensionService().hasSourceSettings(
      widget.source.info.id,
    );
    if (mounted) setState(() => _hasSettings = has);
  }

  Future<void> _openSettings() async {
    await source_actions.openSourceSettings(
      context,
      'mihon:${widget.source.info.id}',
      widget.source.info.name,
    );
  }

  /// Shows a confirm dialog then uninstalls the source.
  Future<void> _confirmUninstall(BuildContext context) async {
    final name = widget.source.displayName;
    final ok = await AppDialog.confirm(
      context,
      title: context.l10n.uninstallNameQuestion(name),
      message: context.l10n.thisRemovesTheSourceFromYourInstalledList,
      confirmLabel: context.l10n.uninstall,
      destructive: true,
    );
    if (ok != true) return;

    final pkg = widget.source.pkg;
    // Another profile may still have it: then only this profile's copy goes.
    if (!await sl<MihonManager>().releaseExtension(pkg)) return;

    // Removes the box entry and the APK (see MihonExtensionService.uninstall
    // for why the order matters). Returns a reason instead of swallowing it —
    // the APK outliving the uninstall is what made sources reappear after a
    // restart, silently.
    final failure = await MihonExtensionService.uninstall(pkg);

    sl<MihonManager>().removeWhere((p) => p.pkg == pkg);

    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context)..clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          failure == null
              ? context.l10n.uninstalledName(name)
              : context.l10n.uninstallFailed(failure),
        ),
      ),
    );
  }

  Future<void> _applyUpdate(MihonUpdate update) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final apply = widget.applyUpdateFn ?? _defaultApplyUpdate;
      await apply(update);
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.updatedName(update.name))),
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

  Future<void> _defaultApplyUpdate(MihonUpdate update) async {
    // installFromRepo never throws — it returns an empty list on failure —
    // so a failed download must be surfaced here rather than silently
    // reported as a success that clears the update badge.
    final providers = await MihonExtensionService().installFromRepo(
      update.entry,
      manager: sl<MihonManager>(),
      claim: false,
    );
    if (providers.isEmpty) throw Exception('Update failed to install');
    sl<MihonManager>().clearUpdatesForPkg(update.pkg);
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final active = source.sourceId == widget.activeId;
    final lang = source.info.lang;
    final nameColor = active ? AppColors.accent : AppColors.textPrimary;
    final lookup =
        widget.updateLookupFn ??
        (String pkg) => sl<MihonManager>().updateFor(pkg);

    Widget updateButton() {
      final update = lookup(source.pkg);
      if (update == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        // Capped width + an ellipsis, because this row also carries a
        // settings, a sign-in and a delete button: the button's full label
        // used to win the width fight outright and the source NAME was what
        // got squeezed away. NOT a Flexible — that defaults to flex:1, so it
        // claimed half the row's free space and, with no update to show, left
        // it empty and dragged the trailing buttons into the middle.
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 148),
          child: FilledButton(
            onPressed: _busy ? null : () => _applyUpdate(update),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.accent,
              foregroundColor: Colors.white,
              elevation: 0,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              shape: const StadiumBorder(),
            ),
            child: Text(
              context.l10n.updateArrowVersion('${update.availableVersion}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      );
    }

    return InkWell(
      onTap: () {
        context.read<ActiveSourceCubit>().setSource(source.sourceId);
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(context.l10n.activeSourceColon(source.displayName)),
            ),
          );
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 6, 8),
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: SourceIconTile(
                name: source.displayName,
                icon: SourceIconStore.urlFor(source.pkg),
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
                    lang.isNotEmpty ? 'mihon • $lang' : 'mihon',
                    style: AppText.caption,
                  ),
                ],
              ),
            ),
            if (widget.updateLookupFn != null)
              updateButton()
            else
              AnimatedBuilder(
                animation: sl<MihonManager>(),
                builder: (_, _) => updateButton(),
              ),
            if (_hasSettings)
              IconButton(
                tooltip: context.l10n.sourceSettings,
                icon: const Icon(Icons.tune_rounded, size: 20),
                color: AppColors.textSecondary,
                onPressed: _openSettings,
                // Default IconButtons are 48x48 for a 20px glyph. Three of
                // them ate the width the source NAME needed once the row
                // grew an icon tile; 36 still clears the 36dp touch floor.
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 36,
                  height: 36,
                ),
              ),
            if (source_actions.webViewUrlFor(source.sourceId) != null)
              IconButton(
                tooltip: context.l10n.signInToSource,
                icon: const Icon(Icons.login_rounded, size: 20),
                color: AppColors.textSecondary,
                onPressed: () =>
                    source_actions.openSourceWebView(source.sourceId),
                // Default IconButtons are 48x48 for a 20px glyph. Three of
                // them ate the width the source NAME needed once the row
                // grew an icon tile; 36 still clears the 36dp touch floor.
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 36,
                  height: 36,
                ),
              ),
            IconButton(
              tooltip: context.l10n.uninstall,
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
              color: AppColors.textSecondary,
              onPressed: () => _confirmUninstall(context),
              // Default IconButtons are 48x48 for a 20px glyph. Three of
              // them ate the width the source NAME needed once the row
              // grew an icon tile; 36 still clears the 36dp touch floor.
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
            ),
          ],
        ),
      ),
    );
  }
}

/// Test-only handle to the private installed Mihon row (mirrors
/// `aniyomi_sources_screen.dart`'s `debugAniSourceRow`).
@visibleForTesting
Widget debugMihonSourceRow({
  required MihonProvider source,
  required String activeId,
  MihonUpdate? Function(String pkg)? updateLookupFn,
  Future<void> Function(MihonUpdate update)? applyUpdateFn,
}) => _MihonSourceRow(
  source: source,
  activeId: activeId,
  updateLookupFn: updateLookupFn,
  applyUpdateFn: applyUpdateFn,
);
