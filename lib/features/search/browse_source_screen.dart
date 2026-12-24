import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/ui/app_dialog.dart';
import '../../core/ui/app_toast.dart';
import '../../core/di/injector.dart';
import '../../core/i18n/source_languages.dart';
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mangayomi/mangayomi_cloudflare.dart';
import '../../core/models/home_section.dart';
import '../../core/models/media_item.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/repository/source_actions.dart' as source_actions;
import '../../core/provider/cf_solve_needed.dart';
import '../../core/repository/source_domain_overrides.dart';
import '../../core/repository/source_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/content_row.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/states.dart';
import '../../core/ui/poster_card.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/ui/source_icon_tile.dart';
import '../../core/ui/source_switcher.dart'
    show categorizedSources, cloudStreamIconUrls, sourceRowName;
import '../../core/zmode/metadata_repository.dart';
import '../../core/zmode/source_matcher.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../core/zmode/zmode_prefs.dart';
import '../../l10n/l10n.dart';
import '../detail/detail_screen.dart';
import '../home/see_all_screen.dart';
import '../../core/aniyomi/aniyomi_filters.dart';
import '../../core/mihon/mihon_filters.dart';
import '../aniyomi/aniyomi_filter_sheet.dart';
import '../mihon/mihon_filter_sheet.dart';
import 'mangayomi_filter_sheet.dart';
import 'dart:convert';
import 'bloc/search_state.dart' show SearchEcosystem, ecosystemOf;
import 'cubit/browse_source_cubit.dart';

/// How long a tap waits on the catalogue before it just opens the source's own
/// page. Short on purpose: this sits between a tap and a screen, and a title
/// the catalogue does not know is the case that always pays it in full.
@visibleForTesting
const Duration kCanonicalLookupTimeout = Duration(milliseconds: 1500);

/// How long the lookup runs before the screen says anything about it. Most
/// lookups finish inside this, and a bar that flashes for 200ms reads worse
/// than no bar at all.
@visibleForTesting
const Duration kLinkingIndicatorDelay = Duration(milliseconds: 350);

/// The catalogue title behind a source's own [item], with that source pinned
/// for it, or null to open [item] exactly as before.
///
/// Shared by the source browser and Home's source catalogue so both open the
/// same title identity. The pin, timeout, and fallback live here.
Future<MediaItem?> canonicalTargetFor(MediaItem item) async {
  if (item.sourceId == stremioSourceId) return item;
  if (!ZModePrefs.enabled || !sl.isRegistered<MetadataRepository>()) {
    return null;
  }
  try {
    // Bounded: a tap must never sit waiting on a catalogue that isn't
    // answering. A timeout falls back like any other miss.
    final hit = await sl<MetadataRepository>()
        .canonicalFor(item)
        .timeout(kCanonicalLookupTimeout);
    final c = hit == null ? null : ZmodeIds.parseShow(hit.url);
    if (c == null) return null;
    // Pin the source the user is standing in, for THIS title only — otherwise
    // the canonical title would open on the kind's default source instead of
    // the one they were browsing.
    if (sl.isRegistered<SourceMatcher>()) {
      await sl<SourceMatcher>().pinForTitle(c, item);
    }
    return hit;
  } catch (_) {
    return null;
  }
}

/// One source's catalogue — today's Home, pinned to a chosen source.
///
/// Browsing a source is NOT selecting it: nothing here touches
/// ActiveSourceCubit, so the app's active source survives the visit.
class BrowseSourceScreen extends StatelessWidget {
  const BrowseSourceScreen({
    super.key,
    required this.sourceId,
    required this.title,
  });

  final String sourceId;
  final String title;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) =>
        BrowseSourceCubit(repo: sl<SourceRepository>(), sourceId: sourceId)
          ..load(),
    child: _BrowseSourceView(sourceId: sourceId, title: title),
  );
}

class _BrowseSourceView extends StatefulWidget {
  const _BrowseSourceView({required this.sourceId, required this.title});

  final String sourceId;
  final String title;

  @override
  State<_BrowseSourceView> createState() => _BrowseSourceViewState();
}

class _BrowseSourceViewState extends State<_BrowseSourceView> {
  // Search is view state, not screen state — whether the AppBar shows the
  // title or the field never needs to survive a rebuild of anything else.
  bool _searching = false;

  /// A tapped title is being matched to the catalogue. Set the moment the tap
  /// lands, so a second tap can't stack a second detail screen.
  bool _opening = false;

  /// Show the progress bar. Set only once the lookup outlives
  /// [kLinkingIndicatorDelay].
  bool _linking = false;
  late final _controller = TextEditingController();
  final _focusNode = FocusNode();

  /// Moves the identity header; the bar takes over its name once it is gone.
  final _headerScroll = ScrollController();

  // Identity header content — computed once, it never changes for the life
  // of this screen. [_displayName] is the source's clean name (unlike
  // [widget.title], which can carry an ecosystem prefix baked into the
  // picker's label). [_ecosystem]/[_kind] reuse the app's existing id-prefix
  // resolvers (same ones the Search ecosystem tabs and the source picker's
  // mode filter use) rather than inventing a new classification; [_language]
  // is null whenever the ecosystem doesn't report one (CloudStream/plain JS/
  // LNReader today) — omitted rather than shown as "unknown".
  late final String _displayName = sl<SourceRepository>().displayName(
    widget.sourceId,
  );
  late final SearchEcosystem _eco = ecosystemOf(widget.sourceId);
  late final String _ecosystem = _eco.label;

  /// Only the extension ecosystems publish a filter schema. CloudStream and
  /// Zangetsu sources have no such concept, so they get no filter button
  /// rather than one that opens an empty sheet.
  bool get _canFilter =>
      _eco == SearchEcosystem.aniyomi ||
      _eco == SearchEcosystem.mihon ||
      _eco == SearchEcosystem.mangayomi;
  late final String? _language = sl<SourceRepository>().languageFor(
    widget.sourceId,
  );

  // Overflow-menu availability. [_baseUrl] is sync (a plain field lookup),
  // so Cloudflare/open-in-browser gate immediately; source-settings needs a
  // platform-channel round trip, so it stays a Future the menu awaits.
  // Not `late final`: setting a domain override changes what this answers,
  // and the menu has to reflect that without reopening the screen.
  String get _baseUrl => sl<SourceRepository>().baseUrlFor(widget.sourceId);

  /// The header icon, resolved exactly like the browse list resolves its
  /// own tiles — repo/manifest logo first, CloudStream catalog next, site
  /// favicon last. Same picture in both places (never letter here, logo
  /// there), and null when nothing names one, which keeps the letter tile.
  String? get _sourceIconUrl {
    final id = widget.sourceId;
    try {
      final b = categorizedSources();
      for (final group in [b.anime, b.movies, b.nsfw, b.manga, b.novel]) {
        for (final r in group) {
          if (r.id == id && (r.icon?.isNotEmpty ?? false)) return r.icon;
        }
      }
    } catch (_) {}
    try {
      final cs = cloudStreamIconUrls()[id];
      if (cs?.isNotEmpty ?? false) return cs;
    } catch (_) {}
    return _sourceLogoUrl;
  }

  /// The site's own icon for the identity header (`<origin>/favicon.ico`).
  /// Null when the source has no website — the header then keeps its
  /// initial-letter tile, exactly as before. A site without a favicon falls
  /// back the same way (the image's error widget is the letter tile).
  String? get _sourceLogoUrl {
    final base = _baseUrl.trim();
    if (base.isEmpty) return null;
    final uri = Uri.tryParse(base);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    return '${uri.scheme}://${uri.host}/favicon.ico';
  }

  bool get _canSolveCloudflare => _baseUrl.isNotEmpty;
  bool get _canOpenInBrowser => _baseUrl.isNotEmpty;
  // Not _baseUrl.isNotEmpty: webViewUrlFor trims, so a whitespace-only base
  // url would offer an item that opens nothing.
  bool get _canSignIn => source_actions.webViewUrlFor(widget.sourceId) != null;
  late final Future<bool> _hasSettings = source_actions.hasSourceSettings(
    widget.sourceId,
  );
  late final bool _canResetData = source_actions.canResetSourceData(
    widget.sourceId,
  );

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    _headerScroll.dispose();
    super.dispose();
  }

  /// Open a tapped title.
  ///
  /// A show opened from here used to become its own separate show: progress is
  /// keyed by source id + show url, so watching a title here and watching the
  /// same title from Home left two rows in Continue Watching at two different
  /// episodes, and only the Home one ever reached a tracker. Ask the catalogue
  /// which title this is and open THAT, with this source remembered for it.
  ///
  /// Every fallback lands on the old behaviour: catalogue mode off, no
  /// confident match, a catalogue that is slow or down, or a title the
  /// catalogue has simply never heard of all open the source's own item
  /// exactly as before — a source-only title stays fully watchable.
  Future<void> _openDetail(BuildContext context, MediaItem item) async {
    if (_opening) return; // a tap is already resolving
    _opening = true;
    final nav = Navigator.of(context);
    // A bar, not a barrier: the lookup is short and the screen stays usable —
    // scroll, tap Back, open the overflow. Covering it was what made a tap on
    // a title the catalogue doesn't know feel like the app had frozen.
    final show = Timer(kLinkingIndicatorDelay, () {
      if (mounted) setState(() => _linking = true);
    });
    try {
      final canonical = await canonicalTargetFor(item);
      if (!mounted) return;
      nav.push(DetailScreen.route(canonical ?? item));
    } finally {
      show.cancel();
      _opening = false;
      if (mounted && _linking) setState(() => _linking = false);
    }
  }

  void _openSeeAll(BuildContext context, HomeSection section) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SeeAllScreen(
            title: section.title,
            items: section.items,
            onTap: (i) => _openDetail(context, i),
            onLoadMore: section.more == null
                ? null
                : (page) =>
                      sl<SourceRepository>().browseMore(section.more!, page),
          ),
        ),
      );

  void _startSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  void _stopSearch(BuildContext context) {
    _controller.clear();
    context.read<BrowseSourceCubit>().clearSearch();
    setState(() => _searching = false);
  }

  /// Resolves the solve target fresh (see [SourceRepository.cfSolveTargetFor])
  /// right before opening the solve WebView, instead of the cached [_baseUrl]
  /// — a CloudStream plugin can rewrite its own `mainUrl` after resolving its
  /// live domain, so the value captured when this screen was built can be
  /// stale by the time the user taps this. A no-op (not a broken open) when
  /// nothing usable can be found — [_canSolveCloudflare] already keeps the
  /// menu entry hidden in the ordinary case there's truly nothing at all.
  Future<void> _solveCloudflare() async {
    final target = await sl<SourceRepository>().cfSolveTargetFor(
      widget.sourceId,
    );
    if (target == null || target.isEmpty) return;
    if (widget.sourceId.startsWith('mg:')) {
      await MangayomiCloudflare.solve(target);
    } else {
      await MihonExtensionService.solveCloudflare(target);
    }
    if (widget.sourceId.startsWith('mg:') && mounted) {
      final cubit = context.read<BrowseSourceCubit>();
      final state = cubit.state;
      if (state.searchFailed && state.query.isNotEmpty) {
        await cubit.search(state.query);
      } else if (state.searchFailed && state.filtersJson.isNotEmpty) {
        await cubit.applyFilters(state.filtersJson);
      } else {
        await cubit.load();
      }
    }
  }

  Widget _mangayomiCloudflareState(BuildContext context) {
    return EmptyState(
      icon: Icons.shield_outlined,
      message: 'This Mangayomi source is protected by Cloudflare.',
      actionLabel: context.l10n.solveCloudflare,
      onAction: _solveCloudflare,
    );
  }

  /// Let the user point this source's site actions at a domain of their own.
  ///
  /// An extension that has stopped being updated keeps reporting a domain
  /// that has since died, and nothing app-side can derive the live one from
  /// it. This does NOT redirect the extension's own fetching (see
  /// [SourceDomainOverrides]) — it fixes the two things the app does own:
  /// "open in browser" and the Cloudflare solve.
  Future<void> _editDomain() async {
    final store = sl<SourceDomainOverrides>();
    final controller = TextEditingController(
      text: store.get(widget.sourceId) ?? _baseUrl,
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.sourceDomain),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            hintText: dialogContext.l10n.sourceDomainHint,
          ),
          onSubmitted: (_) => Navigator.of(dialogContext).pop(true),
        ),
        actions: [
          // Reset clears the override; it does not blank the site, it hands
          // the source back to whatever domain the extension reports.
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.l10n.reset),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(null),
            child: Text(dialogContext.l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.l10n.save),
          ),
        ],
      ),
    );
    controller.dispose();
    if (saved == null) return; // cancelled
    if (saved) {
      await store.set(widget.sourceId, controller.text);
    } else {
      await store.clear(widget.sourceId);
    }
    if (mounted) setState(() {}); // the menu's gating reads _baseUrl
  }

  /// Open the source's own site in the system browser — same launcher +
  /// failure snackbar as Detail's Web button, just pointed at the source's
  /// base url instead of one title's url (this screen has no item in hand).
  Future<void> _openInBrowser() async {
    final ok = await launchUrl(
      Uri.parse(_baseUrl),
      mode: LaunchMode.externalApplication,
    );
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.couldNotOpenSourceSite)),
        );
    }
  }

  /// Confirms, then clears THIS source's own saved state (settings + its
  /// site's cookies) via [source_actions.resetSourceData]. Destructive to
  /// that source alone — never touches the active source, another source,
  /// or anything app-side (My List, history, downloads).
  Future<void> _confirmResetData() async {
    final ok = await AppDialog.confirm(
      context,
      title: context.l10n.reset,
      message: context.l10n.resetSourceDataConfirm(_displayName),
      confirmLabel: context.l10n.reset,
      destructive: true,
    );
    if (ok != true) return;
    await source_actions.resetSourceData(widget.sourceId);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(context.l10n.done)));
  }

  /// Opens the source's own filter sheet and browses with the result.
  ///
  /// Split per ecosystem rather than unified behind a common type: the two
  /// filter models are separate by design, and the same split is what the
  /// search screen does.
  Future<void> _openFilters(String stored) => _eco == SearchEcosystem.mihon
      ? _openMihonFilters(stored)
      : _eco == SearchEcosystem.mangayomi
      ? _openMangayomiFilters(stored)
      : _openAniFilters(stored);

  Future<void> _openMangayomiFilters(String stored) async {
    final filters = stored.isNotEmpty
        ? (jsonDecode(stored) as List)
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList()
        : await sl<SourceRepository>().mangayomiFilters(widget.sourceId);
    if (!mounted || !_warnIfEmpty(filters)) return;
    final result = await showMangayomiFilterSheet(context, filters);
    if (result == null || !mounted) return;
    await context.read<BrowseSourceCubit>().applyFilters(jsonEncode(result));
  }

  /// [stored] is the selection already applied, so reopening the sheet shows
  /// the last choice instead of resetting to defaults.
  Future<void> _openAniFilters(String stored) async {
    final filters = stored.isNotEmpty
        ? AniyomiFilters.parse(stored)
        // Source-specific filter schema — not a CatalogueRepository call.
        : await sl<SourceRepository>().aniFilters(widget.sourceId);
    if (!mounted || !_warnIfEmpty(filters)) return;
    final result = await showAniyomiFilterSheet(context, filters);
    if (result == null || !mounted) return;
    await context.read<BrowseSourceCubit>().applyFilters(
      AniyomiFilters.toSelectionJson(result),
    );
  }

  /// Mihon twin of [_openAniFilters].
  Future<void> _openMihonFilters(String stored) async {
    final filters = stored.isNotEmpty
        ? MihonFilters.parse(stored)
        : await sl<SourceRepository>().mihonFilters(widget.sourceId);
    if (!mounted || !_warnIfEmpty(filters)) return;
    final result = await showMihonFilterSheet(context, filters);
    if (result == null || !mounted) return;
    await context.read<BrowseSourceCubit>().applyFilters(
      MihonFilters.toSelectionJson(result),
    );
  }

  /// False when there is nothing to show, having said so.
  bool _warnIfEmpty(List<Object?> filters) {
    if (filters.isNotEmpty) return true;
    showAppToast(context, context.l10n.thisSourceHasNoFilters);
    return false;
  }

  double get _headerOffset =>
      _headerScroll.hasClients ? _headerScroll.offset : 0;

  /// Empty while the header below still shows the name.
  Widget _barTitle() => ListenableBuilder(
    listenable: _headerScroll,
    builder: (context, child) => AnimatedOpacity(
      opacity: _headerOffset > 56 ? 1 : 0,
      duration: const Duration(milliseconds: 150),
      child: child,
    ),
    child: Text(
      sourceRowName(widget.title),
      style: AppText.barTitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: floatingGlassPageAppBar(
        AppBar(
          backgroundColor: AppColors.bg,
          title: _searching
              ? TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  style: AppText.body.copyWith(color: AppColors.textPrimary),
                  cursorColor: AppColors.accent,
                  decoration: InputDecoration(
                    hintText: context.l10n.search2,
                    hintStyle: AppText.body,
                    border: InputBorder.none,
                  ),
                  onSubmitted: (q) =>
                      context.read<BrowseSourceCubit>().search(q),
                )
              : _barTitle(),
          actions: [
            if (_canFilter && !_searching)
              BlocBuilder<BrowseSourceCubit, BrowseSourceState>(
                buildWhen: (a, b) => a.filtersJson != b.filtersJson,
                builder: (context, state) {
                  final on = state.filtersJson.isNotEmpty;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: Icon(
                          on
                              ? Icons.filter_list_rounded
                              : Icons.filter_list_outlined,
                          color: on ? AppColors.accent : null,
                        ),
                        tooltip: context.l10n.sourceFilters,
                        onPressed: () => _openFilters(state.filtersJson),
                      ),
                      // The sheet's Reset only restores default VALUES, and those
                      // still serialise to a selection, so it can't be the way
                      // back to the unfiltered catalogue. Without this there
                      // isn't one.
                      if (on)
                        IconButton(
                          icon: const Icon(Icons.filter_list_off_rounded),
                          tooltip: context.l10n.clearFilters,
                          onPressed: () => context
                              .read<BrowseSourceCubit>()
                              .applyFilters(''),
                        ),
                    ],
                  );
                },
              ),
            IconButton(
              icon: Icon(_searching ? Icons.close_rounded : Icons.search),
              tooltip: _searching
                  ? context.l10n.clear
                  : context.l10n.searchThisSource,
              onPressed: _searching ? () => _stopSearch(context) : _startSearch,
            ),
            _SourceOverflowMenu(
              hasSettings: _hasSettings,
              canSolveCloudflare: _canSolveCloudflare,
              canOpenInBrowser: _canOpenInBrowser,
              canSignIn: _canSignIn,
              canResetData: _canResetData,
              onSettings: () => source_actions.openSourceSettings(
                context,
                widget.sourceId,
                _displayName,
              ),
              onSolveCloudflare: _solveCloudflare,
              onOpenInBrowser: _openInBrowser,
              onSignIn: () => source_actions.openSourceWebView(widget.sourceId),
              onEditDomain: _editDomain,
              onResetData: _confirmResetData,
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          SizedBox(
            height: 2,
            child: _linking
                ? const LinearProgressIndicator(minHeight: 2)
                : null,
          ),
          Expanded(child: _body(context)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: NestedScrollView(
            controller: _headerScroll,
            headerSliverBuilder: (_, _) => [
              if (!_searching)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: _SourceIdentityHeader(
                      name: _displayName,
                      detail: [
                        _ecosystem,
                        if (_language case final l?
                            when l.toLowerCase() != 'all')
                          sourceLangLabel(l),
                      ].join(', '),
                      icon: _sourceIconUrl,
                      heroTag: 'source-icon:${widget.sourceId}',
                    ),
                  ),
                ),
            ],
            body: BlocBuilder<BrowseSourceCubit, BrowseSourceState>(
              builder: (context, state) {
                if (state.isSearchActive) {
                  return _searchBody(context, state);
                }
                if (state.loading) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (state.failed || state.sections.isEmpty) {
                  // A source that answers with nothing used to be a dead end:
                  // the reason is usually a Cloudflare challenge or a blip, and
                  // both are fixable from right here rather than from the
                  // overflow menu the user has no reason to open.
                  final blocked = CfSolveNeeded.sourceFlagged(widget.sourceId);
                  if (blocked && widget.sourceId.startsWith('mg:')) {
                    return _mangayomiCloudflareState(context);
                  }
                  return EmptyState(
                    icon: blocked
                        ? Icons.shield_outlined
                        : Icons.cloud_off_rounded,
                    message: state.failed
                        ? context.l10n.somethingWentWrong
                        : context.l10n.noTitlesInThisList,
                    actionLabel: blocked
                        ? context.l10n.solveCloudflare
                        : context.l10n.retry,
                    onAction: blocked
                        ? _solveCloudflare
                        : () => context.read<BrowseSourceCubit>().load(),
                  );
                }
                return ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: state.sections.length,
                  itemBuilder: (_, i) {
                    final section = state.sections[i];
                    final items = section.items;
                    return ContentRow(
                      title: section.title,
                      itemWidth: posterRowWidth(context),
                      itemHeight: posterRowHeight(context),
                      itemCount: items.length,
                      onSeeAll: () => _openSeeAll(context, section),
                      itemBuilder: (c, j) => PosterCard(
                        title: items[j].title,
                        logoItem: items[j],
                        surface: CustomPosterSurface.collections,
                        imageUrl: items[j].cover,
                        headers: items[j].coverHeaders,
                        cellWidth: posterRowWidth(c),
                        wideImageUrl: items[j].banner,
                        genres: items[j].genres,
                        isAdult: items[j].isAdult,
                        qualityBadge: items[j].quality,
                        scoreBadge: items[j].score,
                        dubBadge: items[j].dubBadge,
                        onTap: () => _openDetail(context, items[j]),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
        // Posters fade out under the bar instead of being cut off by it.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: ListenableBuilder(
            listenable: _headerScroll,
            builder: (_, _) => FloatingGlassTopScrim(
              scrollProgress: (_headerOffset / 48).clamp(0.0, 1.0),
              height: 18,
              featherOnly: true,
              color: AppColors.bg,
            ),
          ),
        ),
      ],
    );
  }

  /// Search spinner / failure / empty / results grid — mirrors the
  /// single-source flat grid in `search_screen.dart`'s `_resultsGrid`.
  Widget _searchBody(BuildContext context, BrowseSourceState state) {
    if (state.searching) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.searchFailed) {
      if (widget.sourceId.startsWith('mg:') &&
          CfSolveNeeded.sourceFlagged(widget.sourceId)) {
        return _mangayomiCloudflareState(context);
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            context.l10n.somethingWentWrong,
            style: AppText.caption,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final results = state.searchResults ?? const [];
    if (results.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            context.l10n.noTitlesInThisList,
            style: AppText.caption,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final cubit = context.read<BrowseSourceCubit>();
    return NotificationListener<ScrollNotification>(
      // Keep paging as you scroll, the way the extensions' own browse does.
      // Fires a screen early so the next page is usually there before you
      // reach the bottom; the cubit ignores the call while one is in flight
      // or once the source stops returning anything new.
      onNotification: (n) {
        if (n.metrics.pixels >=
            n.metrics.maxScrollExtent - n.metrics.viewportDimension) {
          cubit.loadMore();
        }
        return false;
      },
      child: GridView.builder(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: posterGridColumns(context),
          childAspectRatio: posterGridAspect(context),
          crossAxisSpacing: 12,
          mainAxisSpacing: 16,
        ),
        // One trailing cell for the spinner while the next page is coming.
        itemCount: results.length + (state.loadingMore ? 1 : 0),
        itemBuilder: (_, i) {
          if (i >= results.length) {
            return Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.accent,
                ),
              ),
            );
          }
          final item = results[i];
          return PosterCard(
            title: item.title,
            logoItem: item,
            surface: CustomPosterSurface.collections,
            imageUrl: item.cover,
            wideImageUrl: item.banner,
            genres: item.genres,
            isAdult: item.isAdult,
            headers: item.coverHeaders,
            qualityBadge: item.quality,
            scoreBadge: item.score,
            dubBadge: item.dubBadge,
            cellWidth: posterGridCellWidth(context),
            onTap: () => _openDetail(context, item),
          );
        },
      ),
    );
  }
}

/// The search icon's neighbour: source settings, solve Cloudflare, open in
/// browser, sign in, reset source data — each entry present only when it
/// will actually do something, no overflow button at all when none apply.
/// No new plumbing: settings reuses [source_actions.hasSourceSettings]/
/// [source_actions.openSourceSettings] (same check the wrong-title sheet's
/// per-row actions use), Cloudflare reuses [MihonExtensionService.solveCloudflare],
/// the browser opener mirrors Detail's Web button, sign-in reuses
/// [source_actions.openSourceWebView], and reset reuses
/// [source_actions.canResetSourceData]/[source_actions.resetSourceData].
/// Never touches the active source — every callback is the caller's, and
/// none of them call ActiveSourceCubit.
class _SourceOverflowMenu extends StatelessWidget {
  const _SourceOverflowMenu({
    required this.hasSettings,
    required this.canSolveCloudflare,
    required this.canOpenInBrowser,
    required this.canSignIn,
    required this.canResetData,
    required this.onSettings,
    required this.onSolveCloudflare,
    required this.onOpenInBrowser,
    required this.onSignIn,
    required this.onEditDomain,
    required this.onResetData,
  });

  final Future<bool> hasSettings;
  final bool canSolveCloudflare;
  final bool canOpenInBrowser;
  final bool canSignIn;
  final bool canResetData;
  final VoidCallback onSettings;
  final VoidCallback onSolveCloudflare;
  final VoidCallback onOpenInBrowser;
  final VoidCallback onSignIn;
  final VoidCallback onEditDomain;
  final VoidCallback onResetData;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: hasSettings,
      builder: (context, snapshot) {
        final settingsReady = snapshot.data ?? false;
        return PopupMenuButton<VoidCallback>(
          icon: const Icon(Icons.more_vert_rounded),
          color: AppColors.surface2,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          onSelected: (action) => action(),
          itemBuilder: (context) => [
            if (settingsReady)
              _item(
                Icons.settings_outlined,
                context.l10n.sourceSettings,
                onSettings,
              ),
            if (canSolveCloudflare)
              _item(
                Icons.shield_outlined,
                context.l10n.solveCloudflare,
                onSolveCloudflare,
              ),
            // Above the external browser on purpose: this one opens the site
            // in the app's OWN webview, so cookies earned by signing in land
            // in the jar the source's requests actually use. A sign-in done in
            // Chrome gives the app nothing.
            if (canSignIn)
              _item(Icons.login_rounded, context.l10n.signInToSource, onSignIn),
            if (canOpenInBrowser)
              _item(
                Icons.open_in_new_rounded,
                context.l10n.openSourceSite,
                onOpenInBrowser,
              ),
            // Always offered: it exists precisely for the case where the
            // reported domain is wrong, so it cannot gate on that domain.
            _item(Icons.link_rounded, context.l10n.sourceDomain, onEditDomain),
            if (canResetData)
              _item(
                Icons.restart_alt_rounded,
                context.l10n.reset,
                onResetData,
                color: Theme.of(context).colorScheme.error,
              ),
          ],
        );
      },
    );
  }

  PopupMenuItem<VoidCallback> _item(
    IconData icon,
    String label,
    VoidCallback action, {
    Color? color,
  }) => PopupMenuItem<VoidCallback>(
    value: action,
    child: Row(
      children: [
        Icon(icon, size: 20, color: color ?? AppColors.textSecondary),
        const SizedBox(width: 14),
        Flexible(
          child: Text(
            label,
            style: color == null ? null : TextStyle(color: color),
          ),
        ),
      ],
    ),
  );
}

/// Logo, name and one quiet line saying where the source comes from, above
/// the rows, so a source's own catalogue reads as its own place.
class _SourceIdentityHeader extends StatelessWidget {
  const _SourceIdentityHeader({
    required this.name,
    required this.detail,
    this.icon,
    required this.heroTag,
  });

  final String name;
  final String detail;

  /// Logo url resolved like the browse list's tiles. Null → letter tile.
  final String? icon;

  /// Shared-element tag with the browse list's tile.
  final String heroTag;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Hero(
        tag: heroTag,
        child: SourceIconTile(name: name, icon: icon, size: 60, round: true),
      ),
      const SizedBox(width: 15),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              name,
              style: AppText.headline.copyWith(
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text(
              detail,
              style: AppText.caption.copyWith(
                fontSize: 14,
                color: AppColors.textSecondary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    ],
  );
}
