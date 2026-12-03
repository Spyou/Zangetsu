import '../schedule/schedule_screen.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../search/meta_filter_sheet.dart';
import 'phone_voice_search_sheet.dart';
import 'stremio_discover_sheet.dart';
import 'voice_search_artwork.dart';
import '../../core/ui/app_toast.dart';
import '../../core/zmode/zmode_module.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../core/zmode/metadata_filters.dart';
import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/mode/content_mode.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../../core/models/media_detail.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/playback/my_list.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/search_history.dart';
import '../../core/playback/search_prefs.dart';
import '../../core/playback/search_scope.dart';
import '../../core/playback/search_source_prefs.dart';
import '../../core/playback/source_health_store.dart' show SourceOutcome;
import '../../core/playback/title_prefs.dart';
import '../../core/playback/watch_history.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/repository/source_repository.dart';
import '../../core/stremio/stremio_provider.dart';
import '../../core/stremio/stremio_poster_shape.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/state/active_source_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/zmode/metadata_provider_prefs.dart';
import '../../core/zmode/metadata_repository.dart';
import '../../core/zmode/zmode_prefs.dart';
import '../../l10n/l10n.dart';
import '../../l10n/ui_strings.dart';
import '../../core/ui/media_info_sheet.dart';
import '../../core/ui/row_skeleton.dart';
import '../../core/ui/source_switcher.dart';
import '../../core/ui/poster_card.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/ui/reveal_item.dart';
import '../../core/ui/states.dart';
import '../../core/aniyomi/aniyomi_filters.dart';
import '../../core/mihon/mihon_filters.dart';
import '../aniyomi/aniyomi_filter_sheet.dart';
import '../mihon/mihon_filter_sheet.dart';
import '../auth/auth_screens.dart';
import '../detail/detail_screen.dart';
import '../player/episode_player_route.dart';
import '../player/player_screen.dart';
import '../sources/zangetsu_sources_screen.dart';
import 'search_screen_tv.dart';
import 'see_all_screen.dart';
import '../search/bloc/search_bloc.dart';
import '../search/bloc/search_event.dart';
import '../search/bloc/search_state.dart';
import '../search/search_target.dart';

/// Dedicated search screen pushed from the Home header search icon.
/// What a freshly opened Search starts filtered by.
///
/// [MetaFilters.adult] follows Settings → Privacy rather than starting false.
/// Nothing on this screen is persisted, so defaulting it off meant someone who
/// had deliberately turned 18+ on in Settings still had to tap NSFW again on
/// every single search — the switch they had already set said nothing at all.
///
/// The chip stays visible either way, so one search can still be narrowed back
/// down, and [MetadataRepository] re-checks the same Privacy switch on every
/// request — so this can only widen what is OFFERED, never what Settings has
/// already refused.
///
/// [provided] wins outright: arriving from a genre tile means that tile's
/// filters, not the screen's defaults.
MetaFilters initialSearchFilters(
  MetaFilters? provided,
  bool privacyAllowsAdult,
) => provided ?? MetaFilters(adult: privacyAllowsAdult);

class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    this.initialQuery,
    this.showBack = true,
    this.focusSignal,
    this.forceSources = false,
    this.forceMode,
    this.fixedSourceId,
    this.initialFilters,
  });

  final String? initialQuery;

  /// When [false] the screen is embedded as a bottom-nav tab and the back
  /// arrow is hidden (also suppresses autofocus on launch).
  final bool showBack;

  /// Bumped by the shell each time the Search tab is selected, so the embedded
  /// tab can auto-focus its field without stealing focus while it sits idle in
  /// the IndexedStack. Null for the pushed (showBack) variant.
  final ValueListenable<int>? focusSignal;

  /// Forces [_SearchScreenState._scope] to [SearchScope.sources] regardless
  /// of [ZModePrefs.enabled]. Used by the sources destination (reached from
  /// Home's header icon) to search across every installed source even while
  /// Z Mode has Home/Search themselves on the metadata catalogue — the only
  /// way in there since Sources stopped being a mode. Every other call site
  /// leaves this off and is unaffected.
  final bool forceSources;

  /// Overrides the content mode used to narrow which sources an all-sources
  /// search fans out over (see `SearchBloc.forceMode`), instead of the app's
  /// global [ContentModeCubit] state. Used by [BrowseSourcesScreen] so search
  /// opened from its Streaming/Manga/Novel tabs searches that tab's sources,
  /// not whatever mode Home happens to be in. Null (every other call site)
  /// leaves behaviour unchanged.
  final ContentMode? forceMode;

  /// When set, Search stays on the selected Home Source Catalogue source and
  /// does not offer a switch to all sources.
  final String? fixedSourceId;

  /// Filters to open with, already applied. Set when this is pushed from a
  /// genre or tag chip on a detail page: the point of that tap is to land on
  /// the results, not on an empty filter sheet.
  final MetaFilters? initialFilters;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  // Derived, not user-chosen: Sources whenever the app itself is
  // source-driven (Z Mode off) or the caller forced it, Library otherwise.
  // Search no longer offers its own scope choice — it follows whatever Home
  // is browsing.
  SearchScope get _scope =>
      (widget.forceSources ||
          widget.fixedSourceId != null ||
          !ZModePrefs.enabled)
      ? SearchScope.sources
      : SearchScope.library;

  /// The bloc caches results and its source list, so a scope change has to
  /// build a NEW bloc rather than swap the repo underneath the old one. The
  /// ValueKey below is what makes BlocProvider dispose and recreate it —
  /// keyed on the pinned source too, so switching from source A to B
  /// rebuilds as well: same scope, different answers.
  CatalogueRepository _repoForScope(SearchScope scope) => switch (scope) {
    SearchScope.library => sl<MetadataRepository>(),
    SearchScope.sources => sl<SourceRepository>(),
  };

  /// TV only: the target picked on the search page (metadata provider,
  /// Stremio, all sources or one source), for this page only. Null follows
  /// Home: [_scope] and [SearchScreen.fixedSourceId].
  SearchTarget? _tvTarget;

  /// Typed text carried into the search rebuilt by a target switch.
  String? _carryQuery;

  /// Catalogue filters carried into the search rebuilt by a target switch.
  MetaFilters? _carryFilters;

  @override
  void didUpdateWidget(SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Home picked another catalogue: it decides again what Search runs on.
    if (oldWidget.fixedSourceId != widget.fixedSourceId) {
      _tvTarget = null;
      _carryQuery = null;
      _carryFilters = null;
    }
  }

  /// What the TV search runs on now, for its target chip; null when it
  /// cannot be named (no metadata provider registered).
  SearchTarget? _tvTargetFor(SearchScope scope, String? sourceId) {
    final picked = _tvTarget;
    if (picked != null) return picked;
    if (sourceId != null) return SearchTarget.source(sourceId);
    if (scope == SearchScope.sources) return const SearchTarget.allSources();
    final targets = tvSearchTargets();
    return targets.isNotEmpty && targets.first.isMetadata
        ? targets.first
        : null;
  }

  /// Switches the TV search to [target], carrying [draft] (searched on the
  /// new target when not empty) and the catalogue [filters] over.
  void _onTvTargetPicked(
    SearchTarget target,
    String draft,
    MetaFilters filters,
  ) {
    setState(() {
      _tvTarget = target;
      _carryQuery = draft.trim().isEmpty ? null : draft.trim();
      _carryFilters = filters.isEmpty ? null : filters;
    });
  }

  Widget _searchTree(
    SearchScope scope, {
    String? sourceId,
    PreferredProvider? prefer,
    String? initialQuery,
  }) {
    return BlocProvider(
      key: ValueKey((scope, sourceId, prefer)),
      create: (_) {
        final bloc = SearchBloc(
          repo: _repoForScope(scope),
          history: sl<SearchHistory>(),
          forceMode: widget.forceMode,
          fixedSourceId: sourceId,
          metadataPrefer: scope == SearchScope.library ? prefer : null,
          // The TV Sources page can turn catalogues on with the sources.
          searchCatalogues:
              sl<AppMode>().isTv &&
              scope == SearchScope.sources &&
              sourceId == null,
        );
        // SearchStarted only fetches the idle "Top picks" strip, which the
        // metadata search no longer shows — Home already carries Trending,
        // Popular and Recently released, and repeating them here cost a
        // request per visit and showed the wrong mode's picks anyway (it
        // was fetched once and cached for the life of the bloc). The TV
        // search page never shows the strip either, so TV skips the fetch.
        if (!sl<AppMode>().isTv &&
            scope != SearchScope.library &&
            sourceId != 'stremio') {
          bloc.add(const SearchStarted());
        }
        final q = initialQuery?.trim();
        // An initial query (e.g. "see all results" from Home) runs the
        // full search straight away rather than waiting for the user to
        // type.
        if (q != null && q.isNotEmpty) bloc.add(SearchRunRequested(q));
        return bloc;
      },
      // On Android TV, hand off to the D-pad-optimised layout. The
      // BlocProvider above is still the provider for both paths —
      // SearchScreenTv reads the same SearchBloc from context, so no
      // duplication of bloc creation.
      child: sl<AppMode>().isTv
          ? SearchScreenTv(
              initialQuery: initialQuery,
              history: sl<SearchHistory>(),
              scope: scope,
              forceMode: widget.forceMode,
              fixedSourceId: sourceId,
              fixedSourceName: sourceId == null
                  ? null
                  : sl<SourceRepository>().displayName(sourceId),
              metadataPrefer: prefer,
              target: _tvTargetFor(scope, sourceId),
              onTargetPicked: _onTvTargetPicked,
              initialFilters: _carryFilters,
            )
          : _SearchView(
              initialQuery: initialQuery,
              showBack: widget.showBack,
              focusSignal: widget.focusSignal,
              scope: scope,
              forceMode: widget.forceMode,
              fixedSourceId: widget.fixedSourceId,
              initialFilters: widget.initialFilters,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Phone: reactive to ZModePrefs.revision so a mode-bar pick (Sources vs a
    // content mode) rebuilds this with the right derived scope, recreating
    // the bloc via the ValueKey below — same pattern as HomeSourceSwitcherSlot.
    // TV: skip that listen. The rail toggle bumps the same notifier, and
    // rebuilding the offstage Search tab (results grid + bloc tree) while
    // Home is visible is a multi-second hitch. [SearchScreenTv] skips
    // stream-kind rebuilds unless the Search shell tab is active.
    if (sl<AppMode>().isTv) {
      // A pick that no longer applies (content mode or Anime <-> Movie/TV
      // changed, source removed) falls back to following Home.
      final picked = _tvTarget;
      if (picked != null &&
          !tvSearchTargets(
            includeAllSources: true,
            everyKind: true,
          ).contains(picked)) {
        _tvTarget = null;
        _carryQuery = null;
        _carryFilters = null;
      }
      final target = _tvTarget;
      final scope = target == null
          ? _scope
          : target.isMetadata
          ? SearchScope.library
          : SearchScope.sources;
      return _searchTree(
        scope,
        sourceId: target == null ? widget.fixedSourceId : target.sourceId,
        prefer: target?.provider,
        // After a pick only the carried text runs, never the route's own
        // starting query again.
        initialQuery: target != null ? _carryQuery : widget.initialQuery,
      );
    }
    return ValueListenableBuilder<int>(
      valueListenable: ZModePrefs.revision,
      builder: (context, _, _) => _searchTree(
        _scope,
        sourceId: widget.fixedSourceId,
        initialQuery: widget.initialQuery,
      ),
    );
  }
}

class _SearchView extends StatefulWidget {
  const _SearchView({
    this.initialQuery,
    required this.showBack,
    this.focusSignal,
    required this.scope,
    this.forceMode,
    this.fixedSourceId,
    this.initialFilters,
  });

  final String? initialQuery;
  final bool showBack;
  final ValueListenable<int>? focusSignal;
  final SearchScope scope;
  final ContentMode? forceMode;
  final String? fixedSourceId;
  final MetaFilters? initialFilters;

  @override
  State<_SearchView> createState() => _SearchViewState();
}

/// Max posters shown in a per-source section before it collapses to a "See all"
/// link. Picked to fill a few grid rows / a comfortable horizontal row without
/// the section dominating the screen.
const int _kSourcePreviewCap = 12;

/// Plain-English reason a source failed, from the outcome the repository
/// already classified (see `SourceRepository._outcomeFromError`).
String outcomeReason(AppLocalizations l10n, SourceOutcome outcome) =>
    sourceOutcomeLabel(l10n, outcome);

IconData _outcomeIcon(SourceOutcome outcome) => switch (outcome) {
  SourceOutcome.timeout => Icons.hourglass_empty_rounded,
  SourceOutcome.blocked => Icons.shield_outlined,
  _ => Icons.error_outline_rounded,
};

class _SearchViewState extends State<_SearchView>
    with TickerProviderStateMixin {
  bool get _stremioSearch => widget.fixedSourceId == 'stremio';
  StremioDiscoverSelection? _stremioDiscover;
  bool get _metadataStyle =>
      widget.scope == SearchScope.library || _stremioSearch;

  late final TextEditingController _controller;
  final _focusNode = FocusNode();

  static const _voiceChannel = MethodChannel('zangetsu/phone_voice_search');
  static final _voiceArtwork = VoiceSearchArtwork();

  /// Hidden until Android reports a recogniser, so non-Android and boxes
  /// without one keep their unchanged search bar.
  bool _voiceAvailable = false;
  bool _voiceListening = false;

  /// Invalidates a late recognition result on dispose or a newer request.
  int _voiceRequest = 0;

  /// The repository this view describes and acts on — `displayName`,
  /// `loadedSources`, `detail`, `episodes`, `sources` all need to agree with
  /// whatever [SearchBloc] is actually querying. In Sources scope that's
  /// [SourceRepository] directly, same as `_repoForScope` picks for the bloc
  /// — NOT the `CatalogueRepository` router, which can resolve a title to the
  /// metadata catalogue and label it with the metadata pseudo-source name
  /// instead of a real source's. Library scope keeps the router, unchanged.
  CatalogueRepository get _repo => widget.scope == SearchScope.sources
      ? sl<SourceRepository>()
      : sl<CatalogueRepository>();
  final _myList = sl<MyListStore>();
  final _history = sl<SearchHistory>();
  final _searchPrefs = sl<SearchPrefs>();

  /// Owns the ecosystem [TabBar]'s controller — see [_ecoTabControllerFor].
  TabController? _ecoTabController;
  List<SearchEcosystem> _ecoTabs = const [];

  /// [_repo.loadedSources] narrowed to the active content mode, or
  /// [_SearchView.forceMode] when set. Anime narrows too — it used to
  /// short-circuit to the unfiltered list, which meant manga (`mihon:`) and
  /// novel (`lnr:`) sources were searched and rendered while in anime mode.
  /// Keep this in step with `SearchBloc._modeSources` (same override), which
  /// drives the actual fan-out; this copy drives the ecosystem tabs and the
  /// pending skeletons, so a mismatch shows up as skeletons for sources that
  /// are never queried.
  List<({String id, String name})> get _modeSources {
    final fixedSourceId = context.read<SearchBloc>().pinnedSourceId;
    if (fixedSourceId != null) {
      return _repo.loadedSources
          .where((source) => source.id == fixedSourceId)
          .toList(growable: false);
    }
    final mode = widget.forceMode ?? sl<ContentModeCubit>().state;
    return filterSourcesForMode(
      {for (final s in _repo.loadedSources) s.id: s},
      mode,
      (s) => sourceTypeOf(s.id),
    ).values.toList();
  }

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery ?? '');
    widget.focusSignal?.addListener(_onFocusSignal);
    // Arrived from a genre or tag chip: run that filtered browse straight
    // away, not a frame later. context.read is safe here, it subscribes to
    // nothing.
    if (!(widget.initialFilters ?? const MetaFilters()).isEmpty) {
      _applyMetaFilters();
    }
    _checkVoice();
  }

  /// Focus the field when the Search tab is (re)selected so the keyboard is
  /// ready. Defers a frame so it runs after the IndexedStack reveals the tab.
  void _onFocusSignal() {
    if (!mounted || _voiceListening) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_voiceListening) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _voiceRequest++;
    widget.focusSignal?.removeListener(_onFocusSignal);
    _controller.dispose();
    _focusNode.dispose();
    _ecoTabController?.dispose();
    super.dispose();
  }

  Future<void> _checkVoice() async {
    try {
      final ok = await _voiceChannel.invokeMethod<bool>('isAvailable') ?? false;
      if (mounted && ok) setState(() => _voiceAvailable = true);
    } catch (_) {
      // No native handler / not Android → leave the mic hidden.
    }
  }

  /// The signed-in owner and active profile a result belongs to. Recognition
  /// opens a system dialog, and the screen can outlive a profile switch.
  String? _voiceContext() {
    if (!sl.isRegistered<ViewerProfileStore>()) return null;
    final profiles = sl<ViewerProfileStore>();
    return '${profiles.ownerKey}/${profiles.activeId}';
  }

  /// Opens the phone voice sheet; on a recognised phrase, fills the field
  /// and runs the normal search. Partial results are never submitted.
  Future<void> _startVoice() async {
    if (_voiceListening) return;
    final request = ++_voiceRequest;
    final contextKey = _voiceContext();
    setState(() => _voiceListening = true);
    _focusNode.canRequestFocus = false;
    _focusNode.unfocus();
    try {
      final text = await showPhoneVoiceSearchSheet(
        context,
        gifUrl: _voiceArtwork.next(),
      );
      final query = text?.trim() ?? '';
      if (!mounted || request != _voiceRequest || query.isEmpty) return;
      if (_voiceContext() != contextKey) return;
      _controller.value = TextEditingValue(
        text: query,
        selection: TextSelection.collapsed(offset: query.length),
      );
      context.read<SearchBloc>().add(SearchRunRequested(query));
    } catch (error) {
      if (!mounted ||
          request != _voiceRequest ||
          _voiceContext() != contextKey) {
        return;
      }
      if (ModalRoute.of(context)?.isCurrent == false) return;
      showAppToast(
        context,
        error is PlatformException && error.code == 'voice_no_match'
            ? context.l10n.voiceSearchNoMatch
            : context.l10n.voiceSearchFailed,
      );
    } finally {
      if (mounted && request == _voiceRequest) {
        _focusNode.unfocus();
        _focusNode.canRequestFocus = true;
        setState(() => _voiceListening = false);
      }
    }
  }

  // ── Query helpers ─────────────────────────────────────────────────────────
  /// Fills the field with [q] and runs the full search now (suggestion /
  /// recent / submit). Also dismisses the keyboard so results are unobstructed.
  void _runQuery(String q) {
    _controller.value = TextEditingValue(
      text: q,
      selection: TextSelection.collapsed(offset: q.length),
    );
    FocusScope.of(context).unfocus();
    context.read<SearchBloc>().add(SearchRunRequested(q));
  }

  void _clear() {
    _controller.clear();
    context.read<SearchBloc>().add(const SearchQueryChanged(''));
  }

  String _typeLabel(AppLocalizations l10n, ProviderType t) =>
      t == ProviderType.movie ? l10n.movieLabel : l10n.anime;

  Future<MediaDetail?> _detailOf(String url, String sourceId) async {
    try {
      return await _repo.detail(url, sourceId: sourceId);
    } catch (_) {
      return null;
    }
  }

  List<String> _tagsFor(MediaItem m) {
    // Quality is NOT here — it has its own top-right corner on the card.
    final t = <String>[];
    if ((m.dubCount ?? 0) > 0) t.add('DUB');
    if ((m.subCount ?? 0) > 0 && t.length < 2) t.add('SUB');
    // Stremio rows skip the MOVIE/SERIES type pills.
    if (_stremioSearch && m.sourceId == stremioSourceId) return t;
    if (t.isEmpty && m.type == ProviderType.movie) {
      t.add('MOVIE');
    }
    return t;
  }

  void _openDetail(MediaItem item) {
    Navigator.push(context, DetailScreen.route(item)).then((_) {
      if (mounted) setState(() {});
    });
  }

  /// Opens the full-grid view of ONE source's complete results for the current
  /// query. Reuses the home "See All" screen (with search-style poster tags) so
  /// tapping a result opens its Detail exactly like the search grid.
  void _openSourceSeeAll(SourceResultGroup g) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SeeAllScreen(
          title: g.sourceName,
          items: g.items,
          tagsFor: _tagsFor,
          onTap: _openDetail,
          onLongPress: _showInfo,
          // Search results are a fixed, already-fetched set — no pagination.
          onLoadMore: null,
        ),
      ),
    ).then((_) {
      if (mounted) setState(() {});
    });
  }

  /// Opens the Aniyomi per-source filter sheet for [sourceId].
  ///
  /// Fetches the filter schema, shows the sheet, and dispatches
  /// [SearchSourceFiltersApplied] with the selection JSON when the user taps
  /// Apply. A brief SnackBar informs the user when the source has no filters.
  Future<void> _openAniFilters(String sourceId) async {
    final stored = context
        .read<SearchBloc>()
        .state
        .aniFiltersBySource[sourceId];
    final List<AniyomiFilter> filters = (stored != null && stored.isNotEmpty)
        ? AniyomiFilters.parse(stored)
        // Source-specific filter schema — not a CatalogueRepository call.
        : await sl<SourceRepository>().aniFilters(sourceId);
    if (!mounted) return;
    if (filters.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.thisSourceHasNoFilters)),
      );
      return;
    }
    // Drop focus first. The search field autofocuses on open and keeps focus
    // behind the modal, so the keyboard can reappear over the sheet — which
    // shrinks it to a sliver and then dismisses it, losing the selection.
    FocusScope.of(context).unfocus();
    final result = await showAniyomiFilterSheet(context, filters);
    if (result == null || !mounted) return;
    context.read<SearchBloc>().add(
      SearchSourceFiltersApplied(
        sourceId,
        AniyomiFilters.toSelectionJson(result),
      ),
    );
  }

  /// What the metadata filter sheet last returned. View state: it belongs to
  /// this screen, not the bloc, because only this screen can open the sheet.
  ///
  late MetaFilters _metaFilters = initialSearchFilters(
    widget.initialFilters,
    sl.isRegistered<PlaybackPrefs>() &&
        sl<PlaybackPrefs>().adultMetadata &&
        (!sl.isRegistered<ViewerProfileStore>() ||
            sl<ViewerProfileStore>().adultMetadataAllowed),
  );

  /// What this search will actually look through.
  ///
  /// A bare "Search" left people typing a film name into a manga catalogue and
  /// blaming the app for the empty result — the mode lives in the dock's FAB,
  /// which is not where you look while typing.
  String _searchHint() {
    if (widget.scope == SearchScope.sources) return context.l10n.search2;
    return switch (browseKindFor(
      sl<ContentModeCubit>().state,
      ZModePrefs.streamKind,
    )) {
      ZKind.anime => context.l10n.searchAnime,
      ZKind.movie || ZKind.tv => context.l10n.searchMoviesTv,
      ZKind.manga => context.l10n.searchManga,
      ZKind.novel => context.l10n.searchNovels,
    };
  }

  /// The 18+ toggle. Visible only once Settings → Privacy allows it, and the
  /// repository re-checks that on every request, so turning Privacy off while
  /// this is on cannot leak results.
  Widget _adultToggle() {
    final on = _metaFilters.adult;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 10),
      child: GestureDetector(
        onTap: () {
          setState(() => _metaFilters = _metaFilters.copyWith(adult: !on));
          _applyMetaFilters();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: on
                ? AppColors.accent.withValues(alpha: 0.16)
                : AppColors.surface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: on ? AppColors.accent : Colors.transparent,
            ),
          ),
          child: Text(
            'NSFW',
            style: AppText.caption.copyWith(
              fontSize: 10.5,
              letterSpacing: 0.3,
              color: on ? AppColors.accent : AppColors.textSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  /// How many metadata filters are set, for the icon's badge. Sort is excluded
  /// unless moved off its default — every search has a sort, so counting it
  /// would badge an untouched screen.
  int get _metaFilterCount {
    final f = _metaFilters;
    return (f.genres.isNotEmpty ? 1 : 0) +
        (f.year != null ? 1 : 0) +
        (f.season != null ? 1 : 0) +
        (f.format != null ? 1 : 0) +
        (f.status != null ? 1 : 0) +
        (f.minScore != null ? 1 : 0) +
        (f.sort != MetaSort.popularity ? 1 : 0);
  }

  /// Re-runs with whatever is set. Same event the extension sheets fire, so an
  /// empty query with filters becomes a browse rather than a no-op.
  /// Push the current selection to the bloc.
  ///
  /// [browseDefaults] is what Apply passes. Without it a default-only
  /// selection serialises to nothing — `MetaFilters.isEmpty` counts
  /// sort-by-Popular as no filter at all — so the bloc read it as "clear" and
  /// the screen sat blank. Sorting by Popular IS a request; Apply now runs it
  /// and you get the paged Popular browse.
  ///
  /// Removing the last chip still clears, because a chip only exists for a
  /// non-default value and taking it away means you want it gone.
  void _applyMetaFilters({bool browseDefaults = false}) {
    final json = (_metaFilters.isEmpty && !browseDefaults)
        ? ''
        : _metaFilters.toJson();
    context.read<SearchBloc>().add(
      SearchSourceFiltersApplied(ZmodeIds.sourceId, json),
    );
  }

  /// The metadata catalogue's filters, opened from the same tune icon the
  /// Sources search uses. A provider that cannot filter says so rather than
  /// opening a sheet whose settings would be silently dropped.
  Future<void> _openMetaFilters() async {
    final kind = browseKindFor(
      sl<ContentModeCubit>().state,
      ZModePrefs.streamKind,
    );
    if (!sl<MetadataRepository>().supportsFilters) {
      final needed = (kind == ZKind.movie || kind == ZKind.tv)
          ? 'TMDB'
          : 'AniList';
      showAppToast(context, context.l10n.filtersNeedProvider(needed));
      return;
    }
    FocusScope.of(context).unfocus();
    final picked = await showMetaFilterSheet(context, kind, _metaFilters);
    if (picked == null || !mounted) return;
    setState(() => _metaFilters = picked);
    _applyMetaFilters(browseDefaults: true);
  }

  /// Mihon twin of [_openAniFilters] — same flow, [MihonFilter] types and
  /// `_repo.mihonFilters`/`showMihonFilterSheet` instead of the Aniyomi ones.
  Future<void> _openMihonFilters(String sourceId) async {
    final stored = context
        .read<SearchBloc>()
        .state
        .mihonFiltersBySource[sourceId];
    final List<MihonFilter> filters = (stored != null && stored.isNotEmpty)
        ? MihonFilters.parse(stored)
        // Source-specific filter schema — not a CatalogueRepository call.
        : await sl<SourceRepository>().mihonFilters(sourceId);
    if (!mounted) return;
    if (filters.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.thisSourceHasNoFilters)),
      );
      return;
    }
    // Drop focus first — see [_openAniFilters] for why.
    FocusScope.of(context).unfocus();
    final result = await showMihonFilterSheet(context, filters);
    if (result == null || !mounted) return;
    context.read<SearchBloc>().add(
      SearchSourceFiltersApplied(
        sourceId,
        MihonFilters.toSelectionJson(result),
      ),
    );
  }

  Future<void> _play(MediaItem item) async {
    final category =
        sl<TitlePrefsStore>().category(item.sourceId, item.url) ??
        sl<PlaybackPrefs>().defaultCategory;
    await Navigator.push(
      context,
      episodePlayerRoute(
        builder: (_) => PlayerScreen(
          sourceId: item.sourceId,
          episodesResolver: () =>
              _repo.episodes(item.url, sourceId: item.sourceId),
          resume: sl<ResumeStore>(),
          resolveSources: (u) =>
              _repo.sources(u, sourceId: item.sourceId, fast: true),
          history: sl<WatchHistory>(),
          showTitle: item.title,
          cover: item.cover,
          coverHeaders: item.coverHeaders,
          showUrl: item.url,
          downloadShowId: item.id,
          category: category,
          malId: item.malId,
          scrobbleTitle: item.type == ProviderType.anime ? item.title : null,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  void _showInfo(MediaItem item) {
    showMediaInfoSheet(
      context,
      title: item.title,
      englishTitle: item.englishTitle,
      cover: item.cover,
      headers: item.coverHeaders,
      typeLabel: _typeLabel(context.l10n, item.type),
      subCount: item.subCount,
      dubCount: item.dubCount,
      detail: _detailOf(item.url, item.sourceId),
      inMyList: _myList.contains(item),
      onPlay: () => _play(item),
      onOpenDetail: () => _openDetail(item),
      onToggleMyList: () async {
        if (!requireLogin(context, action: 'add to My List')) {
          return _myList.contains(item);
        }
        await _myList.toggle(item);
        if (mounted) setState(() {});
        return _myList.contains(item);
      },
    );
  }

  // ── Filters (sort + content type + audio + genre + sources) ────────────────
  /// Opens the single, merged filter sheet: sort, content type + audio
  /// (anime mode only), genre, plus the categorised "search in these sources"
  /// list behind its own sub-sheet. Apply re-runs the current query so toggles
  /// take effect immediately.
  Future<void> _openFilterSheet(BuildContext context) async {
    final bloc = context.read<SearchBloc>();
    if (_stremioSearch && sl.isRegistered<StremioProvider>()) {
      final result = await showModalBottomSheet<StremioDiscoverSheetResult>(
        context: context,
        backgroundColor: AppColors.surface,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (_) => StremioDiscoverSheet(
          manager: sl<StremioProvider>().manager,
          initial: _stremioDiscover,
        ),
      );
      if (!mounted || result == null) return;
      if (!result.searchFilters) {
        final selection = result.selection;
        if (selection == null) return;
        _controller.clear();
        _focusNode.unfocus();
        bloc.add(const SearchQueryChanged(''));
        setState(() => _stremioDiscover = selection);
        return;
      }
    }
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) =>
          BlocProvider.value(value: bloc, child: const _SearchFilterSheet()),
    );
    // Re-run so source toggles drop out / reappear (content-type filtering is
    // applied client-side and updates live via the bloc, but a fresh run also
    // picks up newly-enabled sources).
    if (bloc.state.query.trim().isNotEmpty) {
      bloc.add(const SearchSubmitted());
    }
  }

  @override
  Widget build(BuildContext context) {
    // sizeOf (not MediaQuery.of) so this rebuilds only when the screen size
    // actually changes, not on every viewInsets change (e.g. every keyboard
    // animation frame).
    final cellW = posterGridCellWidth(context);
    // Computed once per outer build, not once per BlocBuilder rebuild below
    // (each fires on every search state emission during a live fan-out).
    final modeSources = _modeSources;

    return Scaffold(
      backgroundColor: AppColors.bg,
      // bottom: false — the shell's floating dock overlays the content
      // (extendBody); a full SafeArea would clip results at the dock's edge.
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _searchBar(),
            SizedBox(height: _stremioSearch ? 6 : 12),
            // Source line — what's being searched, one line of text, tap to
            // open the source picker. Shown idle too, so scope is always known.
            // Library scope queries the metadata catalogue, not a source, so
            // this (and the picker it opens) is Sources-only.
            if (widget.scope == SearchScope.sources && !_stremioSearch)
              _sourceLine(),
            // Control row — ecosystem tabs (or a result count once scoped to a
            // single source) on the left, sort + filter actions on the right.
            _controlRow(modeSources),
            // What the catalogue is currently narrowed to, spelled out.
            // Arriving here from a genre or tag chip, the results are already
            // filtered before you have typed anything — without this the
            // screen just looks like a browse that picked those titles.
            if (widget.scope == SearchScope.library) _activeFilterChips(),
            // Per-source result pills — direct jump to one source's results.
            // Only meaningful once the scope is Sources.
            if (widget.scope == SearchScope.sources)
              BlocBuilder<SearchBloc, SearchState>(
                buildWhen: (previous, current) =>
                    previous.query != current.query,
                builder: (context, state) =>
                    _stremioSearch &&
                        _stremioDiscover != null &&
                        state.query.trim().isEmpty
                    ? const SizedBox.shrink()
                    : _sourcePillsRow(),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Divider(
                height: 1,
                thickness: 1,
                color: AppColors.hairline,
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: BlocBuilder<SearchBloc, SearchState>(
                builder: (context, state) {
                  // While typing (before a search runs), show the live
                  // suggestion list instead of the idle/results body.
                  if (state.status != SearchStatus.success &&
                      state.suggestions.isNotEmpty) {
                    return _suggestionList(state.suggestions);
                  }
                  switch (state.status) {
                    case SearchStatus.idle:
                      // A filters-only browse never leaves `idle` — the query
                      // box is empty, so the bloc does not consider it a
                      // search. Its own flag is what says results are coming.
                      if (state.filteredBrowseLoading) {
                        return const Padding(
                          padding: EdgeInsets.all(20),
                          child: SkeletonGrid(),
                        );
                      }
                      return _idleView(state);
                    case SearchStatus.loading:
                      return const Padding(
                        padding: EdgeInsets.all(20),
                        child: SkeletonGrid(),
                      );
                    case SearchStatus.error:
                      return _errorView(state);
                    case SearchStatus.success:
                      return _resultsBody(state, cellW, modeSources);
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Schedule shortcut ───────────────────────────────────────────────────────
  // Full-width hub-style card (same furniture as the Lists hub row), not the
  // old centered pill — it reads as a destination in the idle list.
  Widget _scheduleShortcut() => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Tooltip(
      message: context.l10n.schedule,
      child: Material(
        key: const ValueKey('search_schedule_action'),
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            _focusNode.unfocus();
            Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ScheduleScreen()),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.surface2,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.calendar_month_rounded,
                    color: AppColors.accent,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        context.l10n.schedule,
                        style: AppText.headline,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        context.l10n.scheduleHubDesc,
                        style: AppText.caption,
                      ),
                    ],
                  ),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _searchBar() {
    // The redesign is the METADATA search's own. Sources search keeps the bar
    // it had — it carries ecosystem tabs, source scope and per-source filters,
    // and restyling around those is a separate question.
    final meta = _metadataStyle;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.showBack ? (meta ? 8 : 4) : 16,
        12,
        16,
        0,
      ),
      child: Row(
        children: [
          if (widget.showBack)
            IconButton(
              // A plain back arrow, not the thin chevron — it reads as
              // navigation next to a rounded field rather than as chrome.
              icon: Icon(
                meta ? Icons.arrow_back_rounded : Icons.arrow_back_ios_new,
                color: Colors.white,
                size: meta ? 24 : 20,
              ),
              onPressed: () => Navigator.pop(context),
              tooltip: context.l10n.back,
            ),
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface2,
                // Fully rounded: the field is the one thing on this row that
                // invites typing, and a pill says so more plainly than a
                // slightly-rounded box shared with every other control.
                borderRadius: BorderRadius.circular(meta ? 26 : 12),
              ),
              child: Row(
                children: [
                  SizedBox(width: meta ? 14 : 8),
                  // Kept as a tap target — it runs the search the same as
                  // Enter. Without the IconButton's chrome it sits in the
                  // field rather than looking bolted to it.
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      FocusScope.of(context).unfocus();
                      context.read<SearchBloc>().add(
                        SearchRunRequested(_controller.text),
                      );
                    },
                    child: Padding(
                      padding: EdgeInsets.all(meta ? 0 : 8),
                      child: const Icon(
                        Icons.search_rounded,
                        size: 20,
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ),
                  SizedBox(width: meta ? 10 : 4),
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      autofocus: widget.showBack,
                      textInputAction: TextInputAction.search,
                      // Typing only updates suggestions — it never starts the
                      // heavy multi-source search.
                      onChanged: (text) => context.read<SearchBloc>().add(
                        SearchQueryChanged(text),
                      ),
                      // Enter / keyboard "search" runs the full search.
                      onSubmitted: (text) {
                        FocusScope.of(context).unfocus();
                        context.read<SearchBloc>().add(
                          SearchRunRequested(text),
                        );
                      },
                      style: AppText.body.copyWith(
                        color: AppColors.textPrimary,
                      ),
                      cursorColor: AppColors.accent,
                      decoration: InputDecoration(
                        hintText: _voiceListening
                            ? context.l10n.voiceSearchListening
                            : _searchHint(),
                        hintStyle: AppText.body,
                        border: InputBorder.none,
                        isDense: true,
                        // A little shorter than the Sources bar: the pill
                        // reads taller than a rounded box at the same height.
                        contentPadding: EdgeInsets.symmetric(
                          vertical: meta ? 11 : 14,
                        ),
                      ),
                    ),
                  ),
                  // Voice search: only when Android has a recogniser. Sits in
                  // the clear slot's row so the field and filters keep their
                  // width on narrow screens.
                  if (_voiceAvailable)
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _controller,
                      builder: (context, value, _) => IconButton(
                        key: const ValueKey('phone-search-voice'),
                        icon: Transform.translate(
                          offset: Offset(value.text.isEmpty ? 0 : 14, 0),
                          child: Icon(
                            Icons.mic_none_rounded,
                            size: 18,
                            color: _voiceListening
                                ? AppColors.accent
                                : AppColors.textTertiary,
                          ),
                        ),
                        tooltip: _voiceListening
                            ? context.l10n.voiceSearchListening
                            : context.l10n.voiceSearch,
                        onPressed: _voiceListening ? null : _startVoice,
                      ),
                    ),
                  // Clear button (only when there's text).
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _controller,
                    builder: (context, value, _) => value.text.isEmpty
                        ? const SizedBox.shrink()
                        : IconButton(
                            icon: Transform.translate(
                              offset: Offset(_voiceAvailable ? -2 : 0, 0),
                              child: const Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: AppColors.textTertiary,
                              ),
                            ),
                            tooltip: context.l10n.clear,
                            onPressed: _clear,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                          ),
                  ),
                  SizedBox(width: _voiceAvailable ? 0 : 8),
                ],
              ),
            ),
          ),
          // Filters, beside the field rather than buried in the row below —
          // it is the only other thing you reach for while searching. Metadata
          // scope only; Sources keeps its filters in the control row.
          if (meta) ...[
            const SizedBox(width: 10),
            DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface2,
                shape: BoxShape.circle,
              ),
              child: _filterAction(),
            ),
          ],
        ],
      ),
    );
  }

  // ── Source line (search scope) ─────────────────────────────────────────────
  /// Replaces the old scope pill + hint sentence: one line of text —
  /// "Searching" + the value — with the value in accent when scoped to a
  /// single source. The whole row opens the source picker sheet. Shown in
  /// idle state too, so the scope is always visible up front. Follows the
  /// active source live via [ActiveSourceCubit], same as the old pill did.
  Widget _sourceLine() {
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (p, c) =>
          p.currentSourceOnly != c.currentSourceOnly ||
          p.switchedSourceId != c.switchedSourceId,
      builder: (context, state) {
        final fixedSourceId = context.read<SearchBloc>().pinnedSourceId;
        final currentOnly = fixedSourceId != null || state.currentSourceOnly;
        return BlocBuilder<ActiveSourceCubit, String>(
          builder: (context, activeId) {
            final value = fixedSourceId != null
                ? _repo.displayName(fixedSourceId)
                : currentOnly
                ? _repo.displayName(activeId)
                : context.l10n.allSources;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: fixedSourceId == null
                  ? () => _openSourcePicker(context)
                  : () => _openPinnedSourcePicker(context),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                // Tighter above than below: the search field already carries
                // its own bottom gap, so an even 11/11 left the line sitting
                // lower than it looked like it should.
                padding: const EdgeInsets.only(top: 5, bottom: 11),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: AppColors.hairline)),
                ),
                child: Row(
                  children: [
                    Text(
                      context.l10n.searching,
                      style: AppText.caption.copyWith(fontSize: 12.5),
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.caption.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: currentOnly
                              ? AppColors.accent
                              : AppColors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 16,
                      color: AppColors.textTertiary,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Bottom sheet listing "All sources" then every source in the current mode
  /// — plain rows, no health/counts. Tapping a row scopes the search to it (or
  /// clears the scope for "All sources") and re-runs, reusing the exact same
  /// [SearchScopeChanged] event the old scope pill dispatched. Switching from
  /// one specific source to another (both already scoped) needs a second,
  /// already-existing event — [SearchScopeChanged] alone no-ops when the
  /// current-source-only flag doesn't change — so that case sets the new
  /// active source then dispatches [SearchSubmitted] to re-run against it.
  /// Bottom sheet for a pinned (Home Source Catalogue) search: the installed
  /// sources for the current mode, the one in use checked. Picking one
  /// switches this search page to it and re-runs the query; Home's catalogue
  /// and the active source are left alone.
  void _openPinnedSourcePicker(BuildContext context) {
    final bloc = context.read<SearchBloc>();
    final current = bloc.pinnedSourceId;
    final sources = bloc.switchableSources();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: AppColors.hairline,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(context.l10n.searchIn, style: AppText.headline),
                ),
              ),
              const SizedBox(height: 4),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: sources.length,
                  separatorBuilder: (_, _) =>
                      const Divider(height: 1, color: AppColors.hairline),
                  itemBuilder: (context, i) {
                    final s = sources[i];
                    return _sourcePickerRow(
                      label: s.name,
                      selected: s.id == current,
                      onTap: () {
                        Navigator.pop(ctx);
                        if (s.id == current) return;
                        bloc.add(SearchPinnedSourceChanged(s.id));
                        // Refill the idle "Top picks" strip from the new
                        // source, as a freshly opened search would.
                        if (widget.scope != SearchScope.library) {
                          bloc.add(const SearchStarted());
                        }
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSourcePicker(BuildContext context) {
    final bloc = context.read<SearchBloc>();
    final activeCubit = context.read<ActiveSourceCubit>();
    final currentOnly = bloc.state.currentSourceOnly;
    final activeId = activeCubit.state;
    // Active source pinned directly under "All sources" instead of wherever it
    // happens to fall alphabetically — it's the one row you're most likely to
    // want, and with a long source list it was otherwise a scroll away.
    final sources = [..._modeSources]
      ..sort((a, b) {
        if (a.id == activeId) return -1;
        if (b.id == activeId) return 1;
        return 0;
      });
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: AppColors.hairline,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(context.l10n.searchIn, style: AppText.headline),
                ),
              ),
              const SizedBox(height: 4),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: sources.length + 1,
                  separatorBuilder: (_, _) =>
                      const Divider(height: 1, color: AppColors.hairline),
                  itemBuilder: (context, i) {
                    if (i == 0) {
                      return _sourcePickerRow(
                        label: context.l10n.allSources,
                        selected: !currentOnly,
                        onTap: () {
                          Navigator.pop(ctx);
                          if (!currentOnly) return;
                          bloc.add(const SearchScopeChanged(false));
                        },
                      );
                    }
                    final s = sources[i - 1];
                    final selected = currentOnly && activeId == s.id;
                    return _sourcePickerRow(
                      label: s.name,
                      selected: selected,
                      // Point out the active source even when the scope is "All
                      // sources" — otherwise nothing on this sheet says which
                      // one "current source" actually means.
                      hint: activeId == s.id
                          ? context.l10n.activeSourceHint
                          : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        if (selected) return;
                        activeCubit.setSource(s.id);
                        // Already scoped (just to a DIFFERENT source): flipping
                        // currentSourceOnly to `true` again would no-op in the
                        // bloc, so re-run explicitly instead of re-toggling scope.
                        if (currentOnly) {
                          bloc.add(const SearchSubmitted());
                        } else {
                          bloc.add(const SearchScopeChanged(true));
                        }
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// [hint] labels the row without selecting it — used to point out the active
  /// source while the scope is "All sources", so it's clear what "current
  /// source" would switch to.
  Widget _sourcePickerRow({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    String? hint,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: AppText.body.copyWith(
                  color: selected ? AppColors.accent : AppColors.textPrimary,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (hint != null && !selected)
              Text(
                hint,
                style: AppText.caption.copyWith(color: AppColors.textTertiary),
              ),
            if (selected)
              Icon(Icons.check_rounded, size: 20, color: AppColors.accent),
          ],
        ),
      ),
    );
  }

  // ── Control row (ecosystem tabs / result count + sort + filter) ────────────
  /// Left: ecosystem tabs when searching all sources (unchanged strip), or a
  /// plain "N results" label once scoped to a single source (tabs are
  /// meaningless with one source). Right: sort + filter actions — relocated
  /// here from the search field so the field itself stays a plain text input.
  /// Unlike the old ecosystem-tabs band, this row never fully collapses: sort
  /// and filter must stay reachable in every state (idle included), exactly as
  /// they were when they lived inside the search bar.
  Widget _controlRow(List<({String id, String name})> modeSources) {
    // Stremio sources-scope search renders nothing here (count hidden,
    // actions hidden) — collapse the dead 30px instead of leaving a gap.
    if (_stremioSearch && widget.scope == SearchScope.sources) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
      child: SizedBox(
        height: _stremioSearch ? 30 : 40,
        child: Row(
          children: [
            // Adult is not a filter-sheet row: it is a mode you flip while
            // looking at results, so it sits in the open ahead of them rather
            // than tucked in beside the icons. Only when Privacy allows it.
            if (widget.scope == SearchScope.library &&
                sl<PlaybackPrefs>().adultMetadata &&
                (!sl.isRegistered<ViewerProfileStore>() ||
                    sl<ViewerProfileStore>().adultMetadataAllowed))
              _adultToggle(),
            Expanded(child: _controlRowLeft(modeSources)),
            // Per-source filter sheet — Library scope has no per-source
            // filters to apply, they'd be silently dropped.
            if (widget.scope == SearchScope.sources && !_stremioSearch) ...[
              _sourceFilterAction(),
              // Metadata scope moved this beside the search field; keeping it
              // here as well put the same tune icon on screen twice.
              _filterAction(),
            ],
          ],
        ),
      ),
    );
  }

  /// One removable chip per narrowing the catalogue is under, plus a Clear
  /// when there is more than one. Tapping a chip drops that one term and
  /// re-runs, so a filtered browse can be widened without opening the sheet.
  Widget _activeFilterChips() {
    final f = _metaFilters;
    final chips = <(String, MetaFilters)>[
      for (final g in f.genres)
        (g, f.copyWith(genres: [...f.genres]..remove(g))),
      for (final t in f.tags) (t, f.copyWith(tags: [...f.tags]..remove(t))),
      if (f.year != null) ('${f.year}', f.copyWith(clearYear: true)),
      if (f.season != null) (f.season!.name, f.copyWith(clearSeason: true)),
      if (f.format != null) (f.format!.name, f.copyWith(clearFormat: true)),
      if (f.status != null) (f.status!.name, f.copyWith(clearStatus: true)),
      if (f.minScore != null) ('${f.minScore}+', f.copyWith(clearScore: true)),
    ];
    if (chips.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
        children: [
          for (final (label, without) in chips)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: _ActiveFilterChip(
                label: label,
                onRemove: () {
                  setState(() => _metaFilters = without);
                  _applyMetaFilters();
                },
              ),
            ),
          if (chips.length > 1)
            Center(
              child: GestureDetector(
                onTap: () {
                  setState(() => _metaFilters = const MetaFilters());
                  _applyMetaFilters();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    context.l10n.clearAll,
                    style: AppText.caption.copyWith(color: AppColors.accent),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _controlRowLeft(List<({String id, String name})> modeSources) {
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (p, c) =>
          p.status != c.status ||
          p.currentSourceOnly != c.currentSourceOnly ||
          p.sourceFilter != c.sourceFilter ||
          p.ecosystem != c.ecosystem ||
          p.suggestions != c.suggestions ||
          p.groups != c.groups ||
          p.contentFilter != c.contentFilter ||
          p.audioFilter != c.audioFilter ||
          p.genreFilter != c.genreFilter ||
          p.statusFilter != c.statusFilter,
      builder: (context, state) {
        if (state.currentSourceOnly) {
          if (state.status != SearchStatus.success) {
            return const SizedBox.shrink();
          }
          // Stremio mode shows per-addon rows with their own counts; the
          // total line is noise.
          if (_stremioSearch) return const SizedBox.shrink();
          final n = state.totalCount;
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              '$n result${n == 1 ? '' : 's'}',
              style: AppText.caption.copyWith(fontSize: 12.5),
            ),
          );
        }
        final showingSuggestions =
            state.status != SearchStatus.success &&
            state.suggestions.isNotEmpty;
        if (showingSuggestions || state.status != SearchStatus.success) {
          return const SizedBox.shrink();
        }
        final tabs = ecosystemTabsFor(modeSources.map((s) => s.id));
        // Fewer than three means "All" plus at most one real ecosystem — the
        // two would show identical results, so the strip is pointless. Show
        // the result count instead of leaving the row blank next to a lone
        // filter icon, which reads as something failing to load. (Manga mode
        // hits this whenever every installed source is a Mihon one.)
        if (tabs.length < 3) {
          final n = state.totalCount;
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              '$n result${n == 1 ? '' : 's'}',
              style: AppText.caption.copyWith(fontSize: 12.5),
            ),
          );
        }
        return _ecosystemTabs(state, tabs);
      },
    );
  }

  /// Filters action — sort + content type + audio + genre + which sources to
  /// search, all in one sheet now. Shows a small accent count badge (instead
  /// of only a tint) for how many of those are non-default, so the icon
  /// carries the same signal the old separate sort icon's tint used to.
  Widget _filterAction() {
    // Library scope searches the metadata catalogue, so the tune icon must
    // open the CATALOGUE's filters. The Sources sheet next door is all about
    // sources — excluded sources, current-source-only, per-source audio — none
    // of which exist here, so opening it in this scope offered settings that
    // could not do anything.
    if (widget.scope == SearchScope.library) {
      return _iconWithBadge(
        icon: Icons.tune_rounded,
        tooltip: context.l10n.filters,
        count: _metaFilterCount,
        onPressed: _openMetaFilters,
      );
    }
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (p, c) =>
          p.sort != c.sort ||
          p.contentFilter != c.contentFilter ||
          p.audioFilter != c.audioFilter ||
          p.genreFilter != c.genreFilter ||
          p.statusFilter != c.statusFilter ||
          p.currentSourceOnly != c.currentSourceOnly ||
          (_stremioSearch && p.query != c.query),
      builder: (context, state) => ListenableBuilder(
        listenable: sl<SearchSourcePrefs>(),
        builder: (context, _) {
          // Source excludes only count as an active filter when actually
          // fanning out to all sources.
          final sourceExcluded =
              !state.currentSourceOnly &&
              sl<SearchSourcePrefs>().excluded.isNotEmpty;
          final browsing =
              _stremioSearch &&
              _stremioDiscover != null &&
              state.query.trim().isEmpty;
          final count =
              state.activeFilterCount +
              (sourceExcluded ? 1 : 0) +
              (browsing ? 1 : 0);
          return _iconWithBadge(
            icon: Icons.tune_rounded,
            tooltip: context.l10n.filters,
            count: count,
            onPressed: () => _openFilterSheet(context),
          );
        },
      ),
    );
  }

  /// A control-row icon button with a small accent count badge in the corner
  /// when [count] > 0 — used by [_filterAction] to surface how many
  /// sort/type/audio/genre/source selections are non-default at a glance,
  /// instead of a bare on/off tint.
  Widget _iconWithBadge({
    required IconData icon,
    required String tooltip,
    required int count,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: 36,
      height: 36,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          IconButton(
            icon: Icon(
              icon,
              size: 20,
              color: count > 0 ? AppColors.accent : AppColors.textTertiary,
            ),
            tooltip: tooltip,
            onPressed: onPressed,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          ),
          if (count > 0)
            Positioned(
              top: 3,
              right: 3,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  constraints: const BoxConstraints(minWidth: 14),
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.surface, width: 1.5),
                  ),
                  child: Text(
                    '$count',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Per-source filter routing for [sourceId] by [sourceFilterEcosystemOf] —
  /// the tap handler for the section-header tune icon (or null to hide it)
  /// plus whether a selection is already stored (drives the active tint).
  /// Shared by [_sourceFilterAction] and both source-section headers
  /// ([_sourceRow]/[_sourceGrid]) so the routing lives in exactly one place.
  ({VoidCallback? onFilter, bool active}) _sourceFilterFor(
    String sourceId,
    SearchState state,
  ) {
    return switch (sourceFilterEcosystemOf(sourceId)) {
      SourceFilterEcosystem.aniyomi => (
        onFilter: () => _openAniFilters(sourceId),
        active: state.aniFiltersBySource.containsKey(sourceId),
      ),
      SourceFilterEcosystem.mihon => (
        onFilter: () => _openMihonFilters(sourceId),
        active: state.mihonFiltersBySource.containsKey(sourceId),
      ),
      null => (onFilter: null, active: false),
    };
  }

  /// Per-source filter action (Aniyomi or Mihon). In single-source mode
  /// there's no per-source section header to host it (the old scope pill
  /// surfaced it beside itself for the same reason), so it lives here —
  /// shown only when scoped to a source with a per-source filter sheet; see
  /// [sourceFilterEcosystemOf].
  Widget _sourceFilterAction() {
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (p, c) =>
          p.currentSourceOnly != c.currentSourceOnly ||
          p.aniFiltersBySource != c.aniFiltersBySource ||
          p.mihonFiltersBySource != c.mihonFiltersBySource ||
          p.switchedSourceId != c.switchedSourceId,
      builder: (context, state) {
        if (!state.currentSourceOnly) return const SizedBox.shrink();
        final fixedSourceId = context.read<SearchBloc>().pinnedSourceId;
        if (fixedSourceId != null) {
          return _sourceFilterButton(fixedSourceId, state);
        }
        return BlocBuilder<ActiveSourceCubit, String>(
          builder: (context, activeId) {
            return _sourceFilterButton(activeId, state);
          },
        );
      },
    );
  }

  Widget _sourceFilterButton(String sourceId, SearchState state) {
    final filter = _sourceFilterFor(sourceId, state);
    if (filter.onFilter == null) return const SizedBox.shrink();
    return IconButton(
      onPressed: filter.onFilter,
      icon: Icon(
        Icons.tune_rounded,
        size: 20,
        color: filter.active ? AppColors.accent : AppColors.textTertiary,
      ),
      tooltip: context.l10n.sourceFilters,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    );
  }

  // ── Ecosystem tabs (All · Zangetsu · CloudStream · Aniyomi) ────────────────
  /// Real [TabBar]/[TabController] pair — same treatment as the History
  /// screen's tabs (`history_screen.dart:321`): sliding rounded accent
  /// underline + label-colour crossfade instead of a static border, so
  /// switching tabs actually animates. [isScrollable] + [TabAlignment.start]
  /// keep it left-anchored regardless of how many tabs are present. "All"
  /// (first, default) applies no filter — selecting a tab is a pure view
  /// filter over already-fetched groups; see [SearchEcosystemChanged].
  Widget _ecosystemTabs(SearchState state, List<SearchEcosystem> tabs) {
    final controller = _ecoTabControllerFor(tabs, state.ecosystem);
    return TabBar(
      controller: controller,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      padding: EdgeInsets.zero,
      labelPadding: const EdgeInsetsDirectional.only(end: 20),
      // Drop the default full-width hairline under the bar, same as History.
      dividerColor: Colors.transparent,
      dividerHeight: 0,
      indicatorSize: TabBarIndicatorSize.label,
      indicator: UnderlineTabIndicator(
        borderRadius: const BorderRadius.all(Radius.circular(2)),
        borderSide: BorderSide(width: 3, color: AppColors.accent),
        insets: const EdgeInsets.symmetric(horizontal: -6),
      ),
      labelColor: AppColors.accent,
      unselectedLabelColor: AppColors.textSecondary,
      // History uses 14.5 — sized down here since this row also hosts the
      // sort/filter icons and has less height to spend.
      labelStyle: TextStyle(
        fontFamily: AppText.fontFamily,
        fontFamilyFallback: AppText.fontFamilyFallback,
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
      unselectedLabelStyle: TextStyle(
        fontFamily: AppText.fontFamily,
        fontFamilyFallback: AppText.fontFamilyFallback,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      overlayColor: WidgetStateProperty.all(Colors.transparent),
      onTap: (i) =>
          context.read<SearchBloc>().add(SearchEcosystemChanged(tabs[i])),
      tabs: [for (final t in tabs) Tab(text: t.label)],
    );
  }

  /// Keeps [_ecoTabController] glued to the CURRENT tab set/selection so it
  /// can never throw from a length mismatch: [ecosystemTabsFor] is recomputed
  /// every relevant build (tabs appear/disappear as sources are
  /// installed/removed while the screen is open), so the controller is
  /// recreated whenever the tab list itself changes, and just re-indexed in
  /// place when only the selection changes (e.g. [SearchState.ecosystem]
  /// getting reset to "All" by a fresh search or a scope change). Falls back
  /// to index 0 ("All") if the previously-selected ecosystem isn't in the new
  /// tab set.
  TabController _ecoTabControllerFor(
    List<SearchEcosystem> tabs,
    SearchEcosystem selected,
  ) {
    final target = tabs.indexOf(selected);
    final index = target < 0 ? 0 : target;
    if (_ecoTabController == null || !listEquals(_ecoTabs, tabs)) {
      _ecoTabController?.dispose();
      _ecoTabs = tabs;
      _ecoTabController = TabController(
        length: tabs.length,
        vsync: this,
        initialIndex: index,
      );
    } else if (_ecoTabController!.index != index) {
      _ecoTabController!.index = index;
    }
    return _ecoTabController!;
  }

  // ── Per-source result pills (jump straight to one source) ──────────────────
  /// Recovered from the pre-redesign source-chip row (`_filterChips`/`_chip`,
  /// deleted when the grouped grid went 4-up) via `git show
  /// HEAD:lib/features/home/search_screen.dart`. Same selection logic
  /// byte-for-byte: [SearchState.sourceFilter] is a pure view filter over
  /// already-fetched [SearchState.groups] via [SearchSourceFilterChanged] —
  /// it never re-runs the search. [SearchState.sourceChipGroups] already
  /// narrows to the active ecosystem tab, so this row can't disagree with the
  /// tabs above it: switching ecosystems resets the pill selection back to
  /// "All" the same way the bloc already resets it on a fresh search or scope
  /// change (see `SearchBloc._onEcosystemChanged`).
  Widget _sourcePillsRow() {
    if (_stremioSearch && sl.isRegistered<StremioProvider>()) {
      final manager = sl<StremioProvider>().manager;
      return ListenableBuilder(
        listenable: manager,
        builder: (context, _) => BlocBuilder<SearchBloc, SearchState>(
          builder: (context, state) {
            final addons = manager.enabled
                .where(
                  (addon) =>
                      addon.catalogs.any((catalog) => catalog.isSearchable),
                )
                .toList();
            if (addons.isEmpty) return const SizedBox.shrink();
            return SizedBox(
              height: 42,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _chip(
                    label: 'All',
                    selected: state.sourceFilter == kAllSources,
                    onTap: () => context.read<SearchBloc>().add(
                      const SearchSourceFilterChanged(kAllSources),
                    ),
                  ),
                  for (final addon in addons)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 8),
                      child: _chip(
                        label: addon.name,
                        selected:
                            state.sourceFilter == 'stremio-addon:${addon.id}',
                        onTap: () => context.read<SearchBloc>().add(
                          SearchSourceFilterChanged(
                            'stremio-addon:${addon.id}',
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      );
    }
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (p, c) =>
          p.groups != c.groups ||
          p.sourceFilter != c.sourceFilter ||
          p.currentSourceOnly != c.currentSourceOnly ||
          p.contentFilter != c.contentFilter ||
          p.audioFilter != c.audioFilter ||
          p.genreFilter != c.genreFilter ||
          p.statusFilter != c.statusFilter ||
          p.ecosystem != c.ecosystem ||
          p.suggestions != c.suggestions ||
          p.status != c.status,
      builder: (context, state) {
        final showingSuggestions =
            state.status != SearchStatus.success &&
            state.suggestions.isNotEmpty;
        // Keep the row while a source pill is selected, so a selection that
        // filters down to nothing doesn't also hide the pills needed to undo
        // it. Base "enough sources to filter" on the sources that RETURNED
        // results, not the content-filtered view.
        final hasSelection = state.sourceFilter != kAllSources;
        // Computed once here instead of once for the length check and again
        // inside _filterChips.
        final chipGroups = state.sourceChipGroups;
        if (state.currentSourceOnly ||
            showingSuggestions ||
            state.status != SearchStatus.success ||
            (chipGroups.length < 2 && !hasSelection)) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: _filterChips(state, chipGroups),
        );
      },
    );
  }

  Widget _filterChips(SearchState state, List<SourceResultGroup> groups) {
    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          _chip(
            label: context.l10n.allCount(state.totalCount),
            selected: state.sourceFilter == kAllSources,
            onTap: () => context.read<SearchBloc>().add(
              const SearchSourceFilterChanged(kAllSources),
            ),
          ),
          for (final g in groups)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 8),
              child: _chip(
                label: context.l10n.sourceCountBadge(
                  g.sourceName,
                  state.countFor(g),
                ),
                selected: state.sourceFilter == g.sourceId,
                onTap: () => context.read<SearchBloc>().add(
                  SearchSourceFilterChanged(g.sourceId),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Minimal pill styling to match the redesign: quiet surface fill + hairline
  /// border at rest, a subtle accent TINT (not a solid fill) when selected.
  Widget _chip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Center(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.14)
                : AppColors.surface,
            border: Border.all(color: AppColors.hairline),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: AppText.caption.copyWith(
              fontSize: 12,
              color: selected ? AppColors.accent : AppColors.textSecondary,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  // ── Results body (grouped per source, layout-aware) ─────────────────────────
  Widget _resultsBody(
    SearchState state,
    double cellW,
    List<({String id, String name})> modeSources,
  ) {
    final groups = state.sortedVisibleGroups;

    // Sources still loading: those switched on for search that haven't
    // RESPONDED yet (not just those without a visible group — a source that
    // came back empty or errored still counts as done, via respondedSources;
    // see SearchBloc._runSearch). Without that check a source with zero
    // results kept its skeleton on screen forever, since `landed` alone can
    // never distinguish "hasn't answered" from "answered with nothing". Only
    // when viewing all sources — a selected source chip means the user has
    // narrowed to one, so other sources' skeletons would be noise.
    final landed = {for (final g in state.groups) g.sourceId};
    // Current-source-only mode queries a single source, so there are never
    // other sources still streaming in — no skeleton sections. On a specific
    // ecosystem tab, only that ecosystem's still-loading sources get skeletons
    // (the "All" tab keeps every pending source, i.e. current behaviour).
    //
    // Driven by state.queriedSources — what the bloc ACTUALLY searched — not by
    // the enabled-source list. Re-deriving it here was a guess, and it drifted:
    // a source dropped by the health check is never queried, so it never
    // responds, so its skeleton stayed on screen forever with no request in
    // flight to time out.
    final pending =
        (state.currentSourceOnly || state.sourceFilter != kAllSources)
        ? const <({String id, String name})>[]
        : modeSources
              .where(
                (s) =>
                    state.queriedSources.contains(s.id) &&
                    !landed.contains(s.id) &&
                    !state.respondedSources.contains(s.id) &&
                    (state.ecosystem == SearchEcosystem.all ||
                        ecosystemOf(s.id) == state.ecosystem),
              )
              .toList();
    final stillLoading = pending.isNotEmpty;

    // Sources that answered with a failure. Scoped exactly like `pending` —
    // a narrowed view shouldn't report on sources it isn't showing.
    final failed =
        (state.currentSourceOnly || state.sourceFilter != kAllSources)
        ? const <MapEntry<String, SourceOutcome>>[]
        : state.failedSources.entries
              .where(
                (e) =>
                    state.ecosystem == SearchEcosystem.all ||
                    ecosystemOf(e.key) == state.ecosystem,
              )
              .toList();

    if (groups.isEmpty && !stillLoading && failed.isEmpty) {
      return _noResults(state);
    }

    // A single-source view reads best as the dense flat grid rather than one
    // lonely section: either an explicit chip selection, or only one source
    // returned and nothing else is still streaming in.
    final singleSource =
        !_stremioSearch &&
        (state.sourceFilter != kAllSources ||
            (groups.length == 1 && !stillLoading));
    final layout = _searchPrefs.layout;

    // A single source always reads best as the full grid — a lone horizontal
    // row is cramped — regardless of the All-view layout setting. 3 columns
    // (grouped-by-source sections below are the denser 4-up grid).
    if (singleSource) {
      return _resultsGrid(state.visibleResults, cellW);
    }

    if (_stremioSearch) {
      final addons = <String, List<SourceResultGroup>>{};
      for (final group in groups) {
        addons.putIfAbsent(group.sourceId, () => []).add(group);
      }
      final showAddonName = state.sourceFilter == kAllSources;
      return ListView(
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          for (final addon in addons.values) ...[
            if (showAddonName)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Text(
                  addon.first.addonName ?? '',
                  style: AppText.headline,
                ),
              ),
            for (var i = 0; i < addon.length; i++) ...[
              _sourceRow(addon[i], cellW),
              if (i < addon.length - 1) const SizedBox(height: 12),
            ],
            const SizedBox(height: 20),
          ],
        ],
      );
    }

    final sections = <Widget>[
      for (final g in groups)
        if (_stremioSearch || layout == SearchLayout.horizontal)
          _sourceRow(g, cellW)
        else
          _sourceGrid(g, cellW),
      // Sources whose results haven't arrived yet.
      if (stillLoading)
        for (final s in pending) _skeletonSection(s.name, layout),
      // Sources that broke. Shown in place, with why, rather than just going
      // missing from the list with no explanation.
      for (final f in failed) _failedSection(f.key, f.value),
    ];

    return ListView(
      padding: EdgeInsets.only(
        top: 6,
        bottom: MediaQuery.paddingOf(context).bottom,
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        // Separator BETWEEN sections, never after the last one — a divider
        // hanging under the final section reads as a section that failed to
        // load rather than as the end of the list.
        for (var i = 0; i < sections.length; i++) ...[
          sections[i],
          if (i != sections.length - 1) _sectionGap(),
        ],
      ],
    );
  }

  /// Section header — source name (semibold) + a muted count next to it. When
  /// [onSeeAll] is provided a right-aligned muted "See all ›" link opens that
  /// source's full results (shown only when the section is capped).
  ///
  /// [onFilter] and [filterActive] are for Aniyomi (`ani:`) sources only.
  ///
  /// [pending] renders the "still searching" skeleton-header variant: the name
  /// muted and "searching…" where the count goes, instead of a real count.
  Widget _sectionHeader(
    String name,
    int count, {
    VoidCallback? onSeeAll,
    VoidCallback? onFilter,
    bool filterActive = false,
    bool pending = false,
    bool compact = false,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, compact ? 4 : 10),
      // Every header the same height whether or not it has the filter /
      // "See all" controls.
      //
      // Without this a header with neither collapses to the title's own line
      // height and the section divider above it lands right on the text.
      // CloudStream sources have no filters and most sections aren't capped, so
      // theirs were the bare ones; the manga sources looked fine only because
      // their filter IconButton (minHeight 36) happened to hold the row open.
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: compact ? 30 : 36),
        child: Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      style: AppText.body.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: pending
                            ? AppColors.textTertiary
                            : AppColors.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (pending || count > 0) ...[
                    const SizedBox(width: 8),
                    Text(
                      pending ? 'searching…' : '$count',
                      style: AppText.caption.copyWith(fontSize: 11.5),
                    ),
                  ],
                ],
              ),
            ),
            if (onFilter != null)
              IconButton(
                onPressed: onFilter,
                icon: Icon(
                  Icons.tune_rounded,
                  size: 20,
                  color: filterActive
                      ? AppColors.accent
                      : AppColors.textTertiary,
                ),
                tooltip: context.l10n.sourceFilters,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              ),
            if (onSeeAll != null)
              GestureDetector(
                onTap: onSeeAll,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        context.l10n.seeAll,
                        style: AppText.caption.copyWith(
                          color: AppColors.textTertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: AppColors.textTertiary,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Horizontal (CloudStream-style) poster row for one source. Capped to
  /// [_kSourcePreviewCap]; the header's "See all" opens the full grid.
  Widget _sourceRow(SourceResultGroup g, double cellW) {
    final itemW = _stremioSearch
        ? posterRowWidth(context)
        : (posterLayout(context) == PosterCardLayout.wide ? 184.0 : 124.0);
    final itemH = _stremioSearch
        ? posterRowHeight(context)
        : (posterLayout(context) == PosterCardLayout.wide ? 146.0 : 210.0);
    final overflows = g.items.length > _kSourcePreviewCap;
    final preview = overflows
        ? g.items.take(_kSourcePreviewCap).toList(growable: false)
        : g.items;
    final aspects = [
      for (final item in preview)
        stremioPosterAspect(
          item,
          landscape: posterLayout(context) == PosterCardLayout.wide,
        ),
    ];
    final widths = [
      for (final aspect in aspects)
        aspect == null
            ? itemW
            : (aspect > 1
                      ? 184.0
                      : aspect == 1
                      ? 144.0
                      : 116.0) *
                  posterCardScale(context),
    ];
    final heights = [
      for (var i = 0; i < preview.length; i++)
        aspects[i] == null
            ? itemH
            : posterCellHeight(
                widths[i],
                artAspectRatio: aspects[i],
                textScaler: MediaQuery.textScalerOf(context),
                titleInside: posterTitleInside(
                  context,
                  wide: aspects[i]! > 1,
                  item: preview[i],
                ),
              ),
    ];
    final filter = _sourceFilterFor(
      g.sourceId,
      context.read<SearchBloc>().state,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(
          g.sourceName,
          g.items.length,
          compact: _stremioSearch,
          onSeeAll: overflows ? () => _openSourceSeeAll(g) : null,
          onFilter: filter.onFilter,
          filterActive: filter.active,
        ),
        SizedBox(
          height: heights.isEmpty
              ? itemH
              : heights.fold<double>(0, (a, b) => a > b ? a : b),
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            // With a screen reader on, build every poster (not just the lazy
            // window) so TalkBack can reach each one and the row auto-scrolls to
            // it — otherwise swipe navigation stalls at the first few. Sighted
            // users keep the lazy 600px window unchanged.
            // `accessibleNavigationOf`, not `MediaQuery.of(...)`: the latter
            // subscribes to every aspect including viewInsets, so each row
            // rebuilt on every frame of the keyboard sliding in or out.
            cacheExtent: MediaQuery.accessibleNavigationOf(context)
                ? double.infinity
                : 600,
            itemCount: preview.length,
            itemBuilder: (context, i) {
              final item = preview[i];
              return Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: Container(
                  width: widths[i],
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    height: heights[i],
                    child: RepaintBoundary(
                      child: RevealItem(
                        index: i,
                        child: PosterCard(
                          title: item.title,
                          logoItem: item,
                          surface: CustomPosterSurface.search,
                          imageUrl: item.cover,
                          wideImageUrl: item.banner,
                          genres: item.genres,
                          isAdult: item.isAdult,
                          headers: item.coverHeaders,
                          tags: _tagsFor(item),
                          qualityBadge: item.quality,
                          scoreBadge: item.score,
                          dubBadge: item.dubBadge,
                          cellWidth: widths[i],
                          wideOverride: aspects[i] == null
                              ? null
                              : aspects[i]! > 1,
                          onTap: () => _openDetail(item),
                          onLongPress: () => _showInfo(item),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// Vertical grid for one source, under its header. Capped to
  /// [_kSourcePreviewCap]; the header's "See all" opens the full grid.
  Widget _sourceGrid(SourceResultGroup g, double cellW) {
    final overflows = g.items.length > _kSourcePreviewCap;
    final preview = overflows
        ? g.items.take(_kSourcePreviewCap).toList(growable: false)
        : g.items;
    final filter = _sourceFilterFor(
      g.sourceId,
      context.read<SearchBloc>().state,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(
          g.sourceName,
          g.items.length,
          onSeeAll: overflows ? () => _openSourceSeeAll(g) : null,
          onFilter: filter.onFilter,
          filterActive: filter.active,
        ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: posterGridColumns(context),
            childAspectRatio: posterGridAspect(context),
            crossAxisSpacing: 12,
            mainAxisSpacing: 16,
          ),
          itemCount: preview.length,
          itemBuilder: (context, i) {
            final item = preview[i];
            return RevealItem(
              index: i,
              child: PosterCard(
                title: item.title,
                logoItem: item,
                surface: CustomPosterSurface.search,
                imageUrl: item.cover,
                wideImageUrl: item.banner,
                genres: item.genres,
                isAdult: item.isAdult,
                headers: item.coverHeaders,
                tags: _tagsFor(item),
                qualityBadge: item.quality,
                scoreBadge: item.score,
                dubBadge: item.dubBadge,
                cellWidth: cellW,
                onTap: () => _openDetail(item),
                onLongPress: () => _showInfo(item),
              ),
            );
          },
        ),
      ],
    );
  }

  /// Space between two source sections.
  ///
  /// Two sources used to run together as one continuous mixed grid: the 18px
  /// gap was barely wider than the grid's own 16px row spacing, so there was no
  /// way to see where one source ended. The rule is what separates them.
  ///
  /// No bottom padding on purpose. [_sectionHeader] already brings its own
  /// space above the title — its Row is 36 tall because of the filter
  /// IconButton's minHeight, with the title vertically centred — so padding
  /// underneath here lands on top of that and pushes the rule visibly off
  /// centre (measured 32px above vs 73px below before this).
  Widget _sectionGap() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Divider(height: 1, thickness: 1, color: AppColors.hairline),
  );

  /// A source that failed this run: its name, why it failed, and a retry that
  /// re-queries just this source.
  Widget _failedSection(String sourceId, SourceOutcome outcome) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Icon(_outcomeIcon(outcome), size: 18, color: AppColors.textTertiary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sl<CatalogueRepository>().displayName(sourceId),
                  style: AppText.body.copyWith(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  outcomeReason(context.l10n, outcome),
                  style: AppText.caption,
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () =>
                context.read<SearchBloc>().add(SearchRetryRequested(sourceId)),
            child: Text(
              context.l10n.retry,
              style: AppText.button.copyWith(
                fontSize: 13,
                color: AppColors.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The whole search failed — nothing came back at all. Names what went wrong
  /// per source instead of the old blanket "try again".
  Widget _errorView(SearchState state) {
    final failed = state.failedSources.entries.toList();
    final repo = sl<CatalogueRepository>();
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              size: 52,
              color: AppColors.textTertiary,
            ),
            const SizedBox(height: 14),
            Text(
              // state.error is set for the cases that aren't a source failure
              // at all (nothing switched on to search).
              state.error ??
                  (failed.length == 1
                      ? context.l10n.thatSourceCouldNotBeReached
                      : context.l10n.noSourceCouldBeReached),
              textAlign: TextAlign.center,
              style: AppText.headline,
            ),
            if (failed.isNotEmpty) ...[
              const SizedBox(height: 10),
              // Capped: with a dozen sources switched on, a full list would push
              // the retry off screen.
              for (final f in failed.take(4))
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '${repo.displayName(f.key)} — '
                    '${outcomeReason(context.l10n, f.value).toLowerCase()}',
                    textAlign: TextAlign.center,
                    style: AppText.caption,
                  ),
                ),
              if (failed.length > 4)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    context.l10n.andNMore(failed.length - 4),
                    style: AppText.caption,
                  ),
                ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: () => context.read<SearchBloc>().add(
                  const SearchRetryRequested(),
                ),
                child: Text(
                  context.l10n.retry,
                  style: AppText.button.copyWith(color: AppColors.accent),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// A loading skeleton for a source section that hasn't returned yet — name
  /// muted, "searching…" where the count goes, grid matching [_sourceGrid].
  Widget _skeletonSection(String name, SearchLayout layout) {
    if (layout == SearchLayout.horizontal) {
      return const RowSkeleton();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(name, 0, pending: true),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: SkeletonGrid(),
        ),
      ],
    );
  }

  /// Cleaner no-results state with the searched query echoed back.
  Widget _noResults(SearchState state) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.search_off_rounded,
              size: 52,
              color: AppColors.textTertiary,
            ),
            const SizedBox(height: 14),
            Text(
              context.l10n.noResultsFor(state.query),
              textAlign: TextAlign.center,
              style: AppText.headline,
            ),
            const SizedBox(height: 6),
            Text(
              state.hasActiveFilter
                  ? context.l10n.tryClearingYourFiltersOrSearchDifferentTitle
                  : context.l10n.checkTheSpellingOrTryADifferentTitle,
              textAlign: TextAlign.center,
              style: AppText.caption,
            ),
            if (state.hasActiveFilter) ...[
              const SizedBox(height: 16),
              TextButton(
                onPressed: () {
                  final bloc = context.read<SearchBloc>();
                  bloc
                    ..add(
                      const SearchContentFilterChanged(SearchContentFilter.all),
                    )
                    ..add(const SearchAudioFilterChanged(SearchAudioFilter.any))
                    ..add(const SearchGenreFilterChanged(null));
                },
                child: Text(
                  context.l10n.clearFilters,
                  style: AppText.body.copyWith(color: AppColors.accent),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ── Flat results grid (single-source / vertical) ──────────────────────────
  Widget _resultsGrid(List<MediaItem> items, double cellW) {
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
        16,
        6,
        16,
        MediaQuery.paddingOf(context).bottom,
      ),
      cacheExtent: 800,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: posterGridColumns(context),
        childAspectRatio: posterGridAspect(context),
        crossAxisSpacing: 12,
        mainAxisSpacing: 16,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        return PosterCard(
          title: item.title,
          logoItem: item,
          surface: CustomPosterSurface.search,
          imageUrl: item.cover,
          wideImageUrl: item.banner,
          genres: item.genres,
          isAdult: item.isAdult,
          headers: item.coverHeaders,
          tags: _tagsFor(item),
          qualityBadge: item.quality,
          scoreBadge: item.score,
          dubBadge: item.dubBadge,
          cellWidth: cellW,
          onTap: () => _openDetail(item),
          onLongPress: () => _showInfo(item),
        );
      },
    );
  }

  /// Idle-screen section heading — the app's usual quiet label.
  // Not const: AppText's styles follow the user's font choice now.
  static TextStyle get _idleSectionTitle => AppText.overline;

  // ── Idle view: recent searches + trending ─────────────────────────────────
  Widget _idleView(SearchState state) {
    final discover = _stremioDiscover;
    if (_stremioSearch && discover != null && state.query.trim().isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: Text(
              [
                discover.addon.name,
                discover.catalog.name,
                if (discover.genre != null) discover.genre!,
              ].join(' · '),
              style: AppText.caption,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            child: _StremioDiscoverGrid(
              key: ValueKey(discover.key),
              selection: discover,
              provider: sl<StremioProvider>(),
              itemBuilder: (item) => PosterCard(
                title: item.title,
                logoItem: item,
                surface: CustomPosterSurface.search,
                imageUrl: item.cover,
                wideImageUrl: item.banner,
                genres: item.genres,
                isAdult: item.isAdult,
                headers: item.coverHeaders,
                tags: _tagsFor(item),
                qualityBadge: item.quality,
                scoreBadge: item.score,
                dubBadge: item.dubBadge,
                cellWidth: posterGridCellWidth(context),
                onTap: () => _openDetail(item),
                onLongPress: () => _showInfo(item),
              ),
            ),
          ),
        ],
      );
    }
    // Recent searches are hidden during a filtered browse — the screen is
    // showing filter results, not a search landing page, and the chips would
    // push them below the fold.
    final recent = state.hasFilteredBrowse
        ? const <String>[]
        : _history.recent();
    // A filters-only browse (source filters set with an empty search box)
    // replaces "Top picks" — those results ARE what the filters asked for.
    // Falls back to trending the moment the filters are cleared.
    final browsing = state.hasFilteredBrowse;
    // Filter results still render here — those ARE what the filters asked for,
    // not filler. Only the unasked-for picks strip is gone.
    final trending = browsing
        ? state.filteredBrowse
        : _metadataStyle
        ? const <MediaItem>[]
        : state.trending;

    if (recent.isEmpty && trending.isEmpty) {
      return ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          if (!browsing) _scheduleShortcut(),
          const SizedBox(height: 32),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.search_rounded,
                  size: 48,
                  color: AppColors.textTertiary,
                ),
                const SizedBox(height: 12),
                Text(
                  context.l10n.searchForSomethingToWatch,
                  textAlign: TextAlign.center,
                  style: AppText.body,
                ),
              ],
            ),
          ),
        ],
      );
    }

    final cellW = posterGridCellWidth(context);
    return NotificationListener<ScrollNotification>(
      // Infinite scroll for a filtered browse, the way Aniyomi keeps paging one.
      // The bloc ignores the event unless a browse is active and idle, so this
      // costs nothing on the normal idle screen.
      onNotification: (n) {
        if (browsing &&
            state.canLoadMoreFilteredBrowse &&
            n.metrics.axis == Axis.vertical &&
            n.metrics.pixels >= n.metrics.maxScrollExtent - 600) {
          context.read<SearchBloc>().add(const SearchFilteredBrowseMore());
        }
        return false;
      },
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          4,
          16,
          MediaQuery.paddingOf(context).bottom,
        ),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          if (recent.isNotEmpty) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    context.l10n.recentSearches,
                    style: _idleSectionTitle,
                  ),
                ),
                GestureDetector(
                  onTap: () async {
                    await _history.clear();
                    if (mounted) setState(() {});
                  },
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 4,
                    ),
                    child: Text(
                      _metadataStyle
                          ? context.l10n.clearAll
                          : context.l10n.clear,
                      style: AppText.caption.copyWith(color: AppColors.accent),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [for (final q in recent) _recentChip(q)],
            ),
            const SizedBox(height: 20),
            const Divider(
              key: ValueKey('recent_search_divider'),
              height: 1,
              thickness: 1,
              color: AppColors.hairline,
            ),
            const SizedBox(height: 12),
          ],
          if (!browsing) _scheduleShortcut(),
          if (trending.isNotEmpty) ...[
            if (browsing)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.filteredSource(
                        _repo.displayName(state.filteredBrowseSourceId),
                      ),
                      style: AppText.overline,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  GestureDetector(
                    onTap: () => context.read<SearchBloc>().add(
                      SearchSourceFiltersApplied(
                        state.filteredBrowseSourceId,
                        '',
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Text(
                        context.l10n.clear,
                        style: TextStyle(
                          color: AppColors.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              )
            else
              Text(context.l10n.topPicks, style: _idleSectionTitle),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: posterGridColumns(context),
                childAspectRatio: posterGridAspect(context),
                crossAxisSpacing: 12,
                mainAxisSpacing: 16,
              ),
              itemCount: trending.length,
              itemBuilder: (context, i) {
                final item = trending[i];
                // The result grids already fade their cards in; this one was
                // the odd grid out, so a filtered browse appeared without the
                // animation the rest of the app uses.
                return RevealItem(
                  index: i,
                  child: PosterCard(
                    title: item.title,
                    logoItem: item,
                    surface: CustomPosterSurface.search,
                    imageUrl: item.cover,
                    wideImageUrl: item.banner,
                    genres: item.genres,
                    isAdult: item.isAdult,
                    headers: item.coverHeaders,
                    tags: _tagsFor(item),
                    qualityBadge: item.quality,
                    scoreBadge: item.score,
                    dubBadge: item.dubBadge,
                    cellWidth: cellW,
                    onTap: () => _openDetail(item),
                    onLongPress: () => _showInfo(item),
                  ),
                );
              },
            ),
            if (browsing && state.filteredBrowseLoadingMore)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  // ── Type-ahead suggestion list (history + live titles) ────────────────────
  Widget _suggestionList(List<String> suggestions) {
    final history = _history.recent().map((e) => e.toLowerCase()).toSet();
    return ListView.builder(
      padding: EdgeInsets.only(
        top: 4,
        bottom: MediaQuery.paddingOf(context).bottom,
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: suggestions.length,
      itemBuilder: (context, i) {
        final s = suggestions[i];
        final fromHistory = history.contains(s.toLowerCase());
        return _suggestionRow(s, fromHistory: fromHistory);
      },
    );
  }

  Widget _suggestionRow(String q, {required bool fromHistory}) {
    return InkWell(
      onTap: () => _runQuery(q),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        child: Row(
          children: [
            Icon(
              fromHistory ? Icons.history_rounded : Icons.search_rounded,
              size: 18,
              color: AppColors.textTertiary,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                q,
                style: AppText.body.copyWith(color: AppColors.textPrimary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // Tap to fill the field without running yet (CloudStream-style).
            GestureDetector(
              onTap: () {
                _controller.value = TextEditingValue(
                  text: q,
                  selection: TextSelection.collapsed(offset: q.length),
                );
                context.read<SearchBloc>().add(SearchQueryChanged(q));
              },
              child: const Padding(
                padding: EdgeInsets.all(4),
                child: Icon(
                  Icons.north_west_rounded,
                  size: 16,
                  color: AppColors.textTertiary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _recentChip(String q) {
    return GestureDetector(
      onTap: () => _runQuery(q),
      child: Container(
        padding: _metadataStyle
            ? const EdgeInsets.fromLTRB(12, 7, 6, 7)
            : const EdgeInsets.fromLTRB(12, 7, 12, 7),
        decoration: BoxDecoration(
          color: AppColors.surface2,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.history_rounded,
              size: 15,
              color: AppColors.textTertiary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                q,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.body.copyWith(
                  fontSize: 13,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            // Drop one term without clearing the lot. The store has always
            // had `remove`; nothing on screen ever called it, so a single bad
            // search stuck until you wiped the whole history.
            if (_metadataStyle)
              GestureDetector(
                onTap: () async {
                  await _history.remove(q);
                  if (mounted) setState(() {});
                },
                behavior: HitTestBehavior.opaque,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The filter sheet's "search in these sources" category list. Anime mode's
/// three categories (in this exact order) are the original hardcoded
/// literal, untouched; a reading mode gets its own single category (Manga or
/// Novel) instead of Anime/Movies & Series/NSFW, which are always empty for
/// it anyway. Mirrors `_SourcePickerSheetState._grouped()`'s categories in
/// source_switcher.dart. A top-level function (not inlined in
/// [_SearchFilterSheet]) so it's unit-testable without a real [SearchBloc].
List<
  ({
    String title,
    List<({String id, String label, String? repo, String? icon})> rows,
  })
>
searchFilterSections(
  SourceBuckets buckets,
  ContentMode mode,
  AppLocalizations l10n,
) {
  final readingBucket = mode == ContentMode.manga
      ? buckets.manga
      : buckets.novel;
  return [
    if (!mode.isReading && buckets.anime.isNotEmpty)
      (title: l10n.anime, rows: buckets.anime),
    if (!mode.isReading && buckets.movies.isNotEmpty)
      (title: l10n.moviesSeries, rows: buckets.movies),
    if (!mode.isReading && buckets.nsfw.isNotEmpty)
      (title: l10n.nsfw, rows: buckets.nsfw),
    if (mode.isReading && readingBucket.isNotEmpty)
      (title: contentModeLabel(l10n, mode), rows: readingBucket),
  ];
}

/// Whether the filter sheet's Type and Audio groups apply in [mode]. Both are
/// anime-only concepts — [SearchContentFilter] only distinguishes anime vs
/// movie (nothing manga/novel results ever are), and [SearchAudioFilter] keys
/// off [MediaItem.subCount]/[dubCount], which reading sources never set.
/// Showing either group outside anime mode used to let every option filter
/// out 100% of results. A top-level function (same pattern as
/// [searchFilterSections]) so it's unit-testable without pumping the sheet.
bool searchTypeAudioGroupsVisible(ContentMode mode) => !mode.isReading;

/// Which ecosystem's per-source filter sheet [sourceId] opens — Aniyomi for
/// `ani:` ids, Mihon for `mihon:` ids, or null for everything else (no
/// per-source filter button shown). Drives the filter icon on the
/// single-source control row ([_SearchViewState._sourceFilterAction]) and both
/// source-section headers. A top-level function (same pattern as
/// [searchFilterSections]) so it's unit-testable without pumping the sheet.
enum SourceFilterEcosystem { aniyomi, mihon }

SourceFilterEcosystem? sourceFilterEcosystemOf(String sourceId) {
  if (sourceId.startsWith('ani:')) return SourceFilterEcosystem.aniyomi;
  if (sourceId.startsWith('mihon:')) return SourceFilterEcosystem.mihon;
  return null;
}

/// The filter sheet's "no sources" state. Anime mode's wording (a bare,
/// button-less line) is unchanged; a reading mode gets a reading-specific
/// message and an install CTA — same wording/route as the source picker's
/// install CTA and Home's [HomeLoadedEmptyView].
class SearchSourcesEmptyView extends StatelessWidget {
  const SearchSourcesEmptyView({
    super.key,
    required this.mode,
    required this.onInstallSources,
  });

  final ContentMode mode;
  final VoidCallback onInstallSources;

  @override
  Widget build(BuildContext context) {
    if (!mode.isReading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Center(
          child: Text(context.l10n.noSourcesInstalled, style: AppText.body),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: EmptyState(
        icon: Icons.source_outlined,
        message: context.l10n.noModeSourcesYet(
          contentModeLabel(context.l10n, mode),
        ),
        actionLabel: context.l10n.browseRepositories,
        onAction: onInstallSources,
      ),
    );
  }
}

/// The merged filter sheet: Sort · Type (anime only) · Audio (anime only) ·
/// Genre, plus a single "Search in sources" row that opens the categorised
/// source list as its own sub-sheet ([_openSourcesSheet]). Every group here
/// filters/sorts real data — see [SearchState] — and every selection applies
/// live via the bloc, so the footer's primary button always reads the
/// CURRENT result count rather than something computed after closing.
class _SearchFilterSheet extends StatelessWidget {
  const _SearchFilterSheet();

  /// Resets every group in this sheet back to its default, including
  /// [SearchSort] — sort now lives in the same sheet as the narrowing
  /// filters, so one Reset covers both.
  void _reset(BuildContext context, List<String> allIds) {
    final state = context.read<SearchBloc>().state;
    if (!state.currentSourceOnly) {
      sl<SearchSourcePrefs>().setManyIncluded(allIds, true);
    }
    context.read<SearchBloc>()
      ..add(const SearchSortChanged(SearchSort.bestMatch))
      ..add(const SearchContentFilterChanged(SearchContentFilter.all))
      ..add(const SearchAudioFilterChanged(SearchAudioFilter.any))
      ..add(const SearchGenreFilterChanged(null))
      ..add(const SearchStatusFilterChanged(SearchStatusFilter.any));
  }

  bool _canReset(SearchState state, SearchSourcePrefs prefs) =>
      state.hasActiveFilter ||
      state.sort != SearchSort.bestMatch ||
      (!state.currentSourceOnly && prefs.excluded.isNotEmpty);

  @override
  Widget build(BuildContext context) {
    // bloc/widget tests don't always register ContentModeCubit — fall back to
    // anime, which shows every group (the pre-mode-awareness behaviour).
    final mode = sl.isRegistered<ContentModeCubit>()
        ? sl<ContentModeCubit>().state
        : ContentMode.anime;
    final buckets = filterBucketsForMode(categorizedSources(), mode);
    final prefs = sl<SearchSourcePrefs>();
    final sections = searchFilterSections(buckets, mode, context.l10n);
    final allIds = [for (final s in sections) ...s.rows.map((r) => r.id)];
    final showTypeAudio = searchTypeAudioGroupsVisible(mode);

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.fromLTRB(0, 12, 0, 12),
              decoration: BoxDecoration(
                color: AppColors.hairline,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            _header(context, allIds, prefs),
            Flexible(
              child: ListenableBuilder(
                listenable: prefs,
                builder: (context, _) => ListView(
                  padding: const EdgeInsets.only(bottom: 8),
                  children: [
                    _sortSelector(context),
                    if (showTypeAudio) _contentTypeSelector(context),
                    // Audio needs BOTH anime mode and results that actually
                    // report sub/dub counts — movie sources never set them, so
                    // without the second test the group shows and either choice
                    // empties the list. Same rule Genre and Status already use.
                    if (showTypeAudio &&
                        context.watch<SearchBloc>().state.hasAnyAudio)
                      _audioSelector(context),
                    _genreSelector(context),
                    _statusSelector(context),
                    if (!context.read<SearchBloc>().state.currentSourceOnly)
                      _sourcesSummaryRow(context, sections, prefs, mode),
                  ],
                ),
              ),
            ),
            _footer(context, allIds, prefs),
          ],
        ),
      ),
    );
  }

  /// "Filters" + a live count badge + Reset (hidden while there's nothing to
  /// reset).
  Widget _header(
    BuildContext context,
    List<String> allIds,
    SearchSourcePrefs prefs,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: Row(
        children: [
          Text(context.l10n.filters, style: AppText.headline),
          const SizedBox(width: 8),
          BlocBuilder<SearchBloc, SearchState>(
            buildWhen: (p, c) =>
                p.sort != c.sort ||
                p.contentFilter != c.contentFilter ||
                p.audioFilter != c.audioFilter ||
                p.genreFilter != c.genreFilter ||
                p.statusFilter != c.statusFilter,
            builder: (context, state) {
              final count = state.activeFilterCount;
              if (count == 0) return const SizedBox.shrink();
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$count',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              );
            },
          ),
          const Spacer(),
          BlocBuilder<SearchBloc, SearchState>(
            buildWhen: (p, c) =>
                p.contentFilter != c.contentFilter ||
                p.audioFilter != c.audioFilter ||
                p.genreFilter != c.genreFilter ||
                p.statusFilter != c.statusFilter ||
                p.sort != c.sort ||
                p.currentSourceOnly != c.currentSourceOnly,
            builder: (context, state) {
              if (!_canReset(state, prefs)) return const SizedBox.shrink();
              return TextButton(
                onPressed: () => _reset(context, allIds),
                child: Text(
                  context.l10n.reset,
                  style: AppText.body.copyWith(color: AppColors.accent),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  /// Reset (ghost, hidden while there's nothing to reset) + the primary
  /// action, which states the outcome ("Show N results") rather than just
  /// "Done" — N is [SearchState.totalCount], the SAME live, already-fetched
  /// count the "N results"/pill labels use elsewhere on this screen, so it
  /// updates the instant a pill is tapped without any re-search.
  Widget _footer(
    BuildContext context,
    List<String> allIds,
    SearchSourcePrefs prefs,
  ) {
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (p, c) =>
          p.contentFilter != c.contentFilter ||
          p.audioFilter != c.audioFilter ||
          p.genreFilter != c.genreFilter ||
          p.statusFilter != c.statusFilter ||
          p.sort != c.sort ||
          p.groups != c.groups ||
          p.ecosystem != c.ecosystem ||
          p.currentSourceOnly != c.currentSourceOnly,
      builder: (context, state) {
        final canReset = _canReset(state, prefs);
        final n = state.totalCount;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
            child: Row(
              children: [
                if (canReset) ...[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _reset(context, allIds),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.hairline),
                        foregroundColor: AppColors.textSecondary,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(context.l10n.reset),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(context.l10n.filterShowResults(n)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// A small uppercase section label used above each filter group.
  Widget _filterLabel(String text) {
    return Text(
      text,
      style: AppText.caption.copyWith(
        color: AppColors.textTertiary,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.5,
      ),
    );
  }

  /// A selectable pill (chip) used across the filter selectors. Unselected:
  /// quiet surface fill. Selected: a soft accent TINT (not a solid fill) with
  /// a matching subtle accent border, so the active pill reads as "on" without
  /// shouting.
  Widget _pill({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? AppColors.accentSoft : AppColors.surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.4)
                : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: AppText.caption.copyWith(
            color: selected ? AppColors.accent : AppColors.textSecondary,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  /// Sort selector, merged in from the old standalone sort sheet. Applies
  /// immediately, same as every other pill here.
  Widget _sortSelector(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _filterLabel(context.l10n.sortUpper),
          const SizedBox(height: 10),
          BlocBuilder<SearchBloc, SearchState>(
            buildWhen: (p, c) => p.sort != c.sort,
            builder: (context, state) => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in SearchSort.values)
                  _pill(
                    label: s.label,
                    selected: state.sort == s,
                    onTap: () =>
                        context.read<SearchBloc>().add(SearchSortChanged(s)),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  /// The content-type segmented selector, wired to the bloc so the results
  /// filter updates the moment a chip is tapped. Anime mode only — see
  /// [searchTypeAudioGroupsVisible].
  Widget _contentTypeSelector(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _filterLabel(context.l10n.typeUpper),
          const SizedBox(height: 10),
          BlocBuilder<SearchBloc, SearchState>(
            buildWhen: (p, c) => p.contentFilter != c.contentFilter,
            builder: (context, state) => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final f in SearchContentFilter.values)
                  _pill(
                    label: f.label,
                    selected: state.contentFilter == f,
                    onTap: () => context.read<SearchBloc>().add(
                      SearchContentFilterChanged(f),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  /// Audio (Subbed/Dubbed) selector — real data, see
  /// [MediaItem.subCount]/[dubCount]. Anime mode only.
  Widget _audioSelector(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _filterLabel(context.l10n.audioUpper),
          const SizedBox(height: 10),
          BlocBuilder<SearchBloc, SearchState>(
            buildWhen: (p, c) => p.audioFilter != c.audioFilter,
            builder: (context, state) => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final f in SearchAudioFilter.values)
                  _pill(
                    label: f.label,
                    selected: state.audioFilter == f,
                    onTap: () => context.read<SearchBloc>().add(
                      SearchAudioFilterChanged(f),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  /// Genre selector, pills derived from the actual result set
  /// ([SearchState.availableGenres]) rather than a fixed list — a genre only
  /// appears here if some result can actually match it. "Any" clears it.
  /// Hidden entirely when there's nothing to offer AND no filter is active;
  /// kept visible (with just "Any") while a filter is active so a stale
  /// selection is always reachable to clear.
  Widget _genreSelector(BuildContext context) {
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (p, c) =>
          p.genreFilter != c.genreFilter || p.groups != c.groups,
      builder: (context, state) {
        final available = state.availableGenres;
        if (available.isEmpty && state.genreFilter == null) {
          return const SizedBox.shrink();
        }
        final selectedLower = state.genreFilter?.trim().toLowerCase();
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _filterLabel(context.l10n.genreUpper),
                  const SizedBox(width: 6),
                  Text(
                    '· from your results',
                    style: AppText.caption.copyWith(
                      color: AppColors.textTertiary,
                      fontWeight: FontWeight.w400,
                      letterSpacing: 0,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _pill(
                    label: context.l10n.any,
                    selected: state.genreFilter == null,
                    onTap: () => context.read<SearchBloc>().add(
                      const SearchGenreFilterChanged(null),
                    ),
                  ),
                  for (final g in available)
                    _pill(
                      label: g,
                      selected: g.toLowerCase() == selectedLower,
                      onTap: () {
                        final next = g.toLowerCase() == selectedLower
                            ? null
                            : g;
                        context.read<SearchBloc>().add(
                          SearchGenreFilterChanged(next),
                        );
                      },
                    ),
                ],
              ),
              if (state.genreFilter != null && state.hasItemsWithoutGenre) ...[
                const SizedBox(height: 6),
                Text(
                  "some sources don't provide genres",
                  style: AppText.caption.copyWith(
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
              const SizedBox(height: 6),
            ],
          ),
        );
      },
    );
  }

  /// Status (Ongoing/Completed) selector — real data, see [MediaItem.status]
  /// (carried from Mihon/Aniyomi, same as [MediaDetail.status]). Not mode-
  /// gated like Type/Audio — both manga (Mihon) and anime (Aniyomi) sources
  /// report it — instead it self-hides via [SearchState.hasAnyStatus], same
  /// spirit as the genre selector self-hiding when there's nothing to offer;
  /// kept visible while a filter is active so a stale selection stays
  /// reachable to clear.
  Widget _statusSelector(BuildContext context) {
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (p, c) =>
          p.statusFilter != c.statusFilter || p.groups != c.groups,
      builder: (context, state) {
        if (!state.hasAnyStatus &&
            state.statusFilter == SearchStatusFilter.any) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _filterLabel(context.l10n.status2),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final f in SearchStatusFilter.values)
                    _pill(
                      label: f.label,
                      selected: state.statusFilter == f,
                      onTap: () => context.read<SearchBloc>().add(
                        SearchStatusFilterChanged(f),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
            ],
          ),
        );
      },
    );
  }

  /// A single tappable row summarising the "search in these sources" list —
  /// "Search in sources · N of M ›" — that opens the exact same categorised
  /// switches as a sub-sheet ([_openSourcesSheet]), so the main sheet stays
  /// short instead of listing every source inline.
  Widget _sourcesSummaryRow(
    BuildContext context,
    List<
      ({
        String title,
        List<({String id, String label, String? repo, String? icon})> rows,
      })
    >
    sections,
    SearchSourcePrefs prefs,
    ContentMode mode,
  ) {
    final allIds = [for (final s in sections) ...s.rows.map((r) => r.id)];
    final onCount = allIds.where(prefs.isIncluded).length;
    return InkWell(
      onTap: () => _openSourcesSheet(context, sections, prefs, mode),
      child: Container(
        margin: const EdgeInsets.fromLTRB(20, 18, 20, 0),
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: AppColors.hairline)),
        ),
        child: Row(
          children: [
            Text(
              context.l10n.searchInSources,
              style: AppText.body.copyWith(
                fontSize: 13.5,
                color: AppColors.textPrimary,
              ),
            ),
            const Spacer(),
            Text(
              '$onCount of ${allIds.length}',
              style: AppText.caption.copyWith(color: AppColors.textTertiary),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: AppColors.textTertiary,
            ),
          ],
        ),
      ),
    );
  }

  /// The "search in these sources" sub-sheet — same categorised
  /// switches/"turn all on/off" behaviour as before, just moved off the main
  /// sheet. [filterSheetContext] is the MAIN sheet's context, kept so the
  /// empty-state's install CTA can close both sheets and push
  /// [ZangetsuSourcesScreen], same as it always has.
  void _openSourcesSheet(
    BuildContext filterSheetContext,
    List<
      ({
        String title,
        List<({String id, String label, String? repo, String? icon})> rows,
      })
    >
    sections,
    SearchSourcePrefs prefs,
    ContentMode mode,
  ) {
    showModalBottomSheet<void>(
      context: filterSheetContext,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (subCtx) => ListenableBuilder(
        listenable: prefs,
        builder: (subCtx, _) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(subCtx).size.height * 0.8,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.fromLTRB(0, 12, 0, 12),
                  decoration: BoxDecoration(
                    color: AppColors.hairline,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      subCtx.l10n.searchInSources,
                      style: AppText.headline,
                    ),
                  ),
                ),
                Flexible(
                  child: sections.isEmpty
                      ? SearchSourcesEmptyView(
                          mode: mode,
                          onInstallSources: () {
                            Navigator.of(subCtx).pop();
                            Navigator.of(filterSheetContext).pop();
                            Navigator.of(filterSheetContext).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const ZangetsuSourcesScreen(
                                  openToRepos: true,
                                ),
                              ),
                            );
                          },
                        )
                      : ListView(
                          padding: const EdgeInsets.only(bottom: 8),
                          children: [
                            for (final sec in sections) ...[
                              _categoryHeader(
                                subCtx,
                                prefs,
                                sec.title,
                                sec.rows,
                              ),
                              for (final r in sec.rows) _sourceRow(prefs, r),
                            ],
                          ],
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(subCtx),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.accent,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(subCtx.l10n.done),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _categoryHeader(
    BuildContext context,
    SearchSourcePrefs prefs,
    String title,
    List<({String id, String label, String? repo, String? icon})> rows,
  ) {
    final ids = rows.map((r) => r.id).toList();
    final onCount = ids.where(prefs.isIncluded).length;
    final allOn = onCount == ids.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${title.toUpperCase()}  ·  $onCount/${ids.length}',
              style: AppText.caption.copyWith(
                color: AppColors.textTertiary,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ),
          TextButton(
            onPressed: () => prefs.setManyIncluded(ids, !allOn),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: Text(
              allOn ? context.l10n.turnAllOff : context.l10n.turnAllOn,
              style: AppText.caption.copyWith(color: AppColors.accent),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sourceRow(
    SearchSourcePrefs prefs,
    ({String id, String label, String? repo, String? icon}) r,
  ) {
    final on = prefs.isIncluded(r.id);
    return InkWell(
      onTap: () => prefs.setIncluded(r.id, !on),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 6, 12, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                r.label,
                style: AppText.body.copyWith(
                  color: on ? AppColors.textPrimary : AppColors.textSecondary,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Switch.adaptive(
              value: on,
              activeThumbColor: AppColors.accent,
              onChanged: (v) => prefs.setIncluded(r.id, v),
            ),
          ],
        ),
      ),
    );
  }
}

/// An active catalogue filter, with an × that removes just that one.
class _ActiveFilterChip extends StatelessWidget {
  const _ActiveFilterChip({required this.label, required this.onRemove});

  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: GestureDetector(
        onTap: onRemove,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
          decoration: BoxDecoration(
            color: AppColors.accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: AppText.caption.copyWith(
                  color: AppColors.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.close_rounded, size: 14, color: AppColors.accent),
            ],
          ),
        ),
      ),
    );
  }
}

class _StremioDiscoverGrid extends StatefulWidget {
  const _StremioDiscoverGrid({
    super.key,
    required this.selection,
    required this.provider,
    required this.itemBuilder,
  });

  final StremioDiscoverSelection selection;
  final StremioProvider provider;
  final Widget Function(MediaItem item) itemBuilder;

  @override
  State<_StremioDiscoverGrid> createState() => _StremioDiscoverGridState();
}

class _StremioDiscoverGridState extends State<_StremioDiscoverGrid> {
  final List<MediaItem> _items = [];
  var _page = 0;
  var _loading = false;
  var _hasMore = true;
  var _failed = false;
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.provider.manager.addListener(_addonChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.provider.manager.removeListener(_addonChanged);
    super.dispose();
  }

  void _addonChanged() {
    final current = widget.provider.manager.byId(widget.selection.addon.id);
    if (current != null &&
        current.enabled &&
        current.revision == widget.selection.addon.revision) {
      return;
    }
    _generation++;
    setState(() {
      _items.clear();
      _page = 0;
      _loading = false;
      _hasMore = true;
      _failed = true;
    });
  }

  Future<void> _load() async {
    if (_loading || !_hasMore) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    final selection = widget.selection;
    final generation = ++_generation;
    try {
      final page = await widget.provider
          .browseCatalog(
            installationId: selection.addon.id,
            type: selection.catalog.type,
            catalogId: selection.catalog.id,
            genre: selection.genre,
            page: _page + 1,
          )
          .timeout(const Duration(seconds: 15));
      if (!mounted || generation != _generation) return;
      final known = _items.map((item) => item.id).toSet();
      final fresh = page.where((item) => known.add(item.id)).toList();
      setState(() {
        _items.addAll(fresh);
        _page++;
        _hasMore = selection.catalog.isPaged && fresh.isNotEmpty;
      });
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _failed = true);
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _items.isEmpty) {
      return const Padding(padding: EdgeInsets.all(20), child: SkeletonGrid());
    }
    if (_failed && _items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Could not load this catalogue', style: AppText.body),
            TextButton(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(child: Text('No titles found', style: AppText.body));
    }
    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: (event) {
            if (!_failed &&
                _hasMore &&
                !_loading &&
                event.metrics.axis == Axis.vertical &&
                event.metrics.extentAfter < 600) {
              unawaited(_load());
            }
            return false;
          },
          child: GridView.builder(
            padding: EdgeInsets.fromLTRB(
              16,
              6,
              16,
              MediaQuery.paddingOf(context).bottom + 36,
            ),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: posterGridColumns(context),
              childAspectRatio: posterGridAspect(context),
              crossAxisSpacing: 12,
              mainAxisSpacing: 16,
            ),
            itemCount: _items.length,
            itemBuilder: (context, index) => widget.itemBuilder(_items[index]),
          ),
        ),
        if (_loading || _failed)
          Positioned(
            bottom: 8,
            left: 0,
            right: 0,
            child: Center(
              child: _failed
                  ? TextButton(
                      onPressed: _load,
                      child: const Text('Retry loading more'),
                    )
                  : const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
            ),
          ),
      ],
    );
  }
}
