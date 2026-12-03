import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/di/injector.dart';
import '../../core/mode/content_mode.dart';
import '../../core/models/media_item.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/playback/search_history.dart';
import '../../core/playback/search_scope.dart';
import '../../core/playback/search_prefs.dart';
import '../../core/playback/search_source_prefs.dart';
import '../../core/state/active_source_cubit.dart';
import '../../core/repository/source_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../core/tv/tv_marquee_text.dart';
import '../../core/tv/tv_poster_tile.dart';
import '../../core/ui/poster_card.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/tv/tv_shell_tab_scope.dart';
import '../../core/tv/tv_text_field.dart';
import '../../core/ui/dock_visibility.dart';
import '../../core/ui/states.dart';
import '../../core/zmode/metadata_filters.dart';
import '../../core/zmode/metadata_repository.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../core/zmode/zmode_prefs.dart';
import '../companion/tv_search_source_bridge.dart';
import '../search/search_target.dart';
import '../../core/zmode/metadata_provider_prefs.dart';
import '../detail/detail_screen.dart';
import 'genres_screen_tv.dart';
import 'tv_search/tv_glass_pill.dart';
import 'tv_search/tv_sources_page.dart';
import 'tv_search_input_screen.dart';
import '../search/bloc/search_bloc.dart';
import '../search/bloc/search_event.dart';
import '../search/bloc/search_state.dart';
import '../search/meta_filter_dialog_tv.dart';
import '../search/meta_filter_options.dart';
import '../search/search_meta_filter_helpers.dart';

/// TV Search: D-pad-navigable layout backed by the same [SearchBloc] provided
/// by the parent [SearchScreen].
///
/// Classic keeps the original field and system keyboard. New renders the
/// compact keyboard, controls and results directly in this destination, so
/// Back returns to Home without an intermediate Classic screen.
///
/// Results render as a 6-column focusable poster grid using [TvPosterTile].
/// OK on a card opens Detail via the same [DetailScreen.route] the phone uses.
class SearchScreenTv extends StatefulWidget {
  const SearchScreenTv({
    super.key,
    this.initialQuery,
    this.history,
    required this.scope,
    this.forceMode,
    this.fixedSourceId,
    this.fixedSourceName,
    this.metadataPrefer,
    this.target,
    this.onTargetPicked,
    this.initialFilters,
  });

  final String? initialQuery;

  /// Recent search terms. Production [SearchScreen] passes the injector
  /// singleton; tests pass a stub (or omit it) so they don't need GetIt.
  final SearchHistory? history;

  /// Library (metadata) vs sources (installed extensions).
  final SearchScope scope;

  /// Tab-scoped source search from browse-sources; null on the main Search tab.
  final ContentMode? forceMode;

  /// Pins this screen to Home's selected Source Catalogue source.
  final String? fixedSourceId;
  final String? fixedSourceName;

  /// Metadata provider picked for this search; null runs on the saved one.
  final PreferredProvider? metadataPrefer;

  /// What this search runs on, shown on the target chip; null hides the
  /// chip (no target can be named).
  final SearchTarget? target;

  /// Asks the parent to rebuild the search for another target, with the
  /// text typed so far.
  final void Function(SearchTarget target, String draft, MetaFilters filters)?
  onTargetPicked;

  /// Catalogue filters already applied when the page opens (carried over a
  /// target switch).
  final MetaFilters? initialFilters;

  @override
  State<SearchScreenTv> createState() => _SearchScreenTvState();
}

class _SearchScreenTvState extends State<SearchScreenTv> {
  /// 6 columns fills a 1920-wide TV at ~140 dp card width with comfortable gaps.

  bool get _isLibrary => widget.scope == SearchScope.library;
  bool get _newSearch =>
      sl.isRegistered<SearchPrefs>() &&
      sl<SearchPrefs>().tvSearchStyle == 'new';
  SearchPrefs? _stylePrefs;

  MetaFilters _metaFilters = const MetaFilters();

  /// Native voice-search bridge (system RecognizerIntent; no plugin, no mic
  /// permission — the system dialog does the recording).
  static const _voiceChannel = MethodChannel('zangetsu/voice_search');

  /// Only show the mic when the device actually has a speech recognizer.
  /// Stays false on any error and on non-Android, so the mic simply never
  /// appears there — the screen is unchanged.
  bool _voiceAvailable = false;

  late final TextEditingController _controller;

  /// True while this screen told the shell to stand down on Back (active
  /// query). Cleared when we return to idle or dispose, so Home's double-back
  /// and Settings' own intercept are not left stuck.
  bool _ownsIntercept = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery ?? '');
    final carried = widget.initialFilters;
    if (carried != null && carried.isNotEmpty) {
      _metaFilters = carried;
      // Classic metadata search takes them through its bloc; New style
      // reads _metaFilters for its recommendations directly.
      if (_isLibrary) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_newSearch) applyMetaFilters(context, carried);
        });
      }
    }
    _controller.addListener(_onFieldText);
    if (sl.isRegistered<SearchPrefs>()) {
      _stylePrefs = sl<SearchPrefs>();
      _stylePrefs!.addListener(_onStyleChanged);
    }
    ZModePrefs.revision.addListener(_onStreamKind);
    _checkVoice();
  }

  /// Rebuilds immediately when the saved Classic/New preference changes.
  void _onStyleChanged() {
    if (!mounted) return;
    _syncShellBackIntercept(context.read<SearchBloc>().state);
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncShellBackIntercept(context.read<SearchBloc>().state);
  }

  /// Hint / metadata filters follow Anime ↔ Movie/TV. Only rebuild when this
  /// tab is the active shell page — [TickerMode] stays true for every
  /// [IndexedStack] child on Android TV, so rebuilding Search while Home is
  /// visible was freezing the UI for seconds.
  bool get _isActiveShellTab {
    final scope = TvShellTabScope.maybeOf(context);
    if (scope == null) return true; // pushed route, not an idle shell tab
    return scope.activeIndex == TvShellTab.search;
  }

  void _onStreamKind() {
    if (!mounted) return;
    if (!_isActiveShellTab) return;
    setState(() {});
  }

  Future<void> _checkVoice() async {
    try {
      final ok = await _voiceChannel.invokeMethod<bool>('isAvailable') ?? false;
      if (mounted && ok) setState(() => _voiceAvailable = true);
    } catch (_) {
      // No native handler / not Android → leave the mic hidden.
    }
  }

  /// Open the system voice dialog; on a recognised phrase, fill the field and
  /// run the search (same path as pressing OK on the keyboard).
  Future<void> _startVoice() async {
    try {
      final text = await _voiceChannel.invokeMethod<String>('listen', {
        'prompt': context.l10n.speakTheTitle,
      });
      if (!mounted || text == null || text.isEmpty) return;
      _controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      context.read<SearchBloc>().add(SearchRunRequested(text));
    } catch (_) {
      // Recogniser cancelled / unavailable — nothing to do.
    }
  }

  /// Searches the current catalogue with the same source and genre restrictions.
  Future<List<MediaItem>> _loadTypingRecommendations(String query) async {
    if (_isLibrary && sl.isRegistered<MetadataRepository>()) {
      final prefer = widget.metadataPrefer;
      return prefer == null
          ? sl<MetadataRepository>().tvSearchWithSourceRecovery(
              query,
              filters: _metaFilters,
            )
          : sl<MetadataRepository>().tvSearchWithSourceRecovery(
              query,
              filters: _metaFilters,
              prefer: prefer,
            );
    }
    if (sl.isRegistered<SourceRepository>()) {
      final result = await sl<SourceRepository>().searchStatus(
        query,
        sourceId: _pinnedSourceId,
        cache: true,
      );
      return result.items;
    }
    return const [];
  }

  void _onFieldText() {
    if (!mounted) return;
    _syncShellBackIntercept(context.read<SearchBloc>().state);
  }

  /// Field text, a running/finished search, or live suggestions — anything
  /// that is not the idle root (recents / genres).
  bool _isActiveSearch(SearchState s) =>
      _controller.text.trim().isNotEmpty ||
      s.query.trim().isNotEmpty ||
      s.status != SearchStatus.idle ||
      s.suggestions.isNotEmpty;

  void _syncShellBackIntercept(SearchState state) {
    final want = !_newSearch && _isActiveShellTab && _isActiveSearch(state);
    if (want) {
      shellBackIntercepted.value = true;
      _ownsIntercept = true;
    } else if (_ownsIntercept) {
      shellBackIntercepted.value = false;
      _ownsIntercept = false;
    }
  }

  /// Back from results / a typed query: stay on Search, show the idle root.
  void _clearToRoot() {
    _controller.clear();
    context.read<SearchBloc>().add(const SearchQueryChanged(''));
  }

  @override
  void dispose() {
    TvSearchSourceBridge.instance.detach(this);
    _filtersPillFocus.dispose();
    _firstChipFocus.dispose();
    _sourcesPillFocus.dispose();
    _stylePrefs?.removeListener(_onStyleChanged);
    ZModePrefs.revision.removeListener(_onStreamKind);
    _controller.removeListener(_onFieldText);
    if (_ownsIntercept) {
      shellBackIntercepted.value = false;
      _ownsIntercept = false;
    }
    _controller.dispose();
    super.dispose();
  }

  List<String> _tagsFor(MediaItem m) {
    // Quality is NOT here — it has its own top-right corner on the card.
    final t = <String>[];
    if ((m.dubCount ?? 0) > 0) t.add('DUB');
    if ((m.subCount ?? 0) > 0 && t.length < 2) t.add('SUB');
    return t;
  }

  void _openDetail(MediaItem item) {
    // A metadata result opens on the provider this search ran on; in a
    // mixed all-sources search, on the catalogue whose row it came from.
    final prefer = _isLibrary
        ? widget.metadataPrefer
        : _catalogueOfResult(item);
    Navigator.push(context, DetailScreen.route(item, prefer: prefer));
  }

  /// The catalogue provider whose row [item] sits in, when this is a mixed
  /// all-sources search; null for a source's result.
  PreferredProvider? _catalogueOfResult(MediaItem item) {
    for (final g in context.read<SearchBloc>().state.groups) {
      final provider = catalogueOfGroupId(g.sourceId);
      if (provider != null && g.items.contains(item)) return provider;
    }
    return null;
  }

  /// Whether Filters and Genres can apply here: a provider picked for this
  /// search always can (one that cannot filter hands filtered searches to
  /// AniList or TMDB); otherwise the saved provider decides, since a source
  /// or Stremio search switches to it for filters.
  bool get _metaSupportsFilters {
    if (!sl.isRegistered<MetadataRepository>()) return false;
    if (_isLibrary && widget.metadataPrefer != null) return true;
    return sl<MetadataRepository>().supportsFilters;
  }

  /// Filters exist only for metadata search: on a source or Stremio target,
  /// applying [filters] switches this search to the saved metadata provider
  /// with them. Returns false when there is no metadata target to switch to.
  bool _switchToMetadataWith(MetaFilters filters) {
    final onPicked = widget.onTargetPicked;
    if (onPicked == null) return false;
    for (final t in _targets()) {
      if (t.isMetadata) {
        onPicked(t, _controller.text, filters);
        return true;
      }
    }
    return false;
  }

  /// Records submitted drafts without navigating away from inline search.
  Future<void> _recordNewSearch(String query) async {
    if (!_isLibrary && query.trim().isNotEmpty) {
      context.read<SearchBloc>().add(SearchRunRequested(query));
    }
    await widget.history?.add(query);
    if (mounted) setState(() {});
  }

  void _openNewSearchDetail(MediaItem item) {
    if (!_isLibrary) widget.history?.add(_controller.text);
    _openDetail(item);
  }

  Future<void> _openMetaFilters() async {
    final picked = await pickMetaFilters(
      context,
      _metaFilters,
      useDialog: true,
      canFilter: _metaSupportsFilters,
    );
    if (!mounted) return;
    if (picked != null) _setMetaFilters(picked);
    _refocus(_filtersPillFocus);
  }

  /// Uses [picked] as this search's filters. On a source search they only
  /// apply to the metadata catalogue, so the search switches to it.
  void _setMetaFilters(MetaFilters picked) {
    if (!_isLibrary && _switchToMetadataWith(picked)) return;
    setState(() => _metaFilters = picked);
    // Only a metadata search takes these filters into its bloc.
    if (!_newSearch && _isLibrary) applyMetaFilters(context, _metaFilters);
  }

  /// Flips one Filters & Genres choice from the phone remote (group [key]
  /// and choice [id]; key `clear` resets them all).
  void _onRemoteFilter(String key, String id) {
    if (!mounted || !_metaSupportsFilters) {
      throw StateError('Filters need a catalogue search on the TV.');
    }
    final next = key == 'clear'
        ? MetaFilters(adult: _metaFilters.adult)
        : metaFilterToggled(
            _metaFilters,
            key,
            id,
            genres: switch (currentMetaFilterKind()) {
              final kind? => metaGenresFor(kind, adult: _metaFilters.adult),
              null => const [],
            },
          );
    if (next == null) {
      throw StateError('That filter is not available on the TV.');
    }
    // Set first so the reply to the phone already carries the new picks,
    // even when applying them rebuilds the search on the catalogue.
    _metaFilters = next;
    _setMetaFilters(next);
  }

  /// Filters & Genres rows for the phone remote, cached per filters value
  /// and catalogue kind so the frequent snapshot pushes stay cheap.
  Map<String, dynamic>? _remoteFilters() {
    if (!_metaSupportsFilters) return null;
    final kind = currentMetaFilterKind();
    if (kind == null) return null;
    final cached = _remoteFiltersCache;
    if (cached != null &&
        identical(cached.$1, _metaFilters) &&
        cached.$2 == kind) {
      return cached.$3;
    }
    final json = {
      'count': _activeFilterEntries().length,
      'groups': [
        for (final g in metaFilterGroups(context, kind, _metaFilters))
          g.toJson(),
      ],
    };
    _remoteFiltersCache = (_metaFilters, kind, json);
    return json;
  }

  /// Last [_remoteFilters] answer and what it was built from.
  (MetaFilters, ZKind, Map<String, dynamic>)? _remoteFiltersCache;

  /// Filters & Genres and Sources as compact glass pills beside the Search
  /// pill. Which sources an all-sources search covers is picked on the
  /// Sources page.
  Widget _newSearchControls() {
    final l10n = context.l10n;
    // One per chip shown (each genre counts), like the Filters page.
    final count = _activeFilterEntries().length;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TvGlassPill(
            key: const ValueKey('tv-search-filters'),
            focusNode: _filtersPillFocus,
            label: '${l10n.filters} & ${l10n.genres}',
            icon: Icons.tune_rounded,
            badge: count,
            onTap: _openMetaFilters,
          ),
          // What the search runs on; OK opens the list to change it.
          if (_currentTarget != null) ...[
            const SizedBox(width: 8),
            BlocBuilder<SearchBloc, SearchState>(
              buildWhen: (a, b) =>
                  a.switchedSourceId != b.switchedSourceId ||
                  a.currentSourceOnly != b.currentSourceOnly,
              builder: (context, _) => TvGlassPill(
                key: const ValueKey('tv-search-target'),
                focusNode: _sourcesPillFocus,
                label: l10n.sources,
                semanticLabel: _targetLabel,
                leading: _TargetBadge(name: _sourcesBadge(_currentTarget!)),
                trailingIcon: Icons.expand_more_rounded,
                horizontalPadding: 12,
                onTap: _openSourcesPage,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Focus of the Sources pill, given back after the Sources page closes.
  final _sourcesPillFocus = FocusNode(debugLabel: 'tv-search-sources');

  /// Bumped when the chosen sources change in place, so the cached
  /// controls (and the Sources pill's count) rebuild.
  int _sourcesRevision = 0;

  /// Last built controls and filter chips, with what they were built from:
  /// reused while unchanged so new results don't rebuild the pills.
  (Object?, Widget)? _controlsCache;
  (MetaFilters, Widget?)? _chipsCache;

  /// [_newSearchControls], rebuilt only when the filters, target or chosen
  /// sources change (its Sources pill follows the bloc on its own).
  Widget _cachedControls() {
    final key = (_metaFilters, _currentTarget, _sourcesRevision);
    final cached = _controlsCache;
    if (cached != null && cached.$1 == key) return cached.$2;
    final built = _newSearchControls();
    _controlsCache = (key, built);
    return built;
  }

  /// [_newFilterChips], rebuilt only when the filters change.
  Widget? _cachedFilterChips() {
    final cached = _chipsCache;
    if (cached != null && identical(cached.$1, _metaFilters)) return cached.$2;
    final built = _newFilterChips();
    _chipsCache = (_metaFilters, built);
    return built;
  }

  /// Focus of the Filters & Genres pill, where focus goes when the last
  /// filter chip is removed.
  final _filtersPillFocus = FocusNode(debugLabel: 'tv-search-filters');

  /// Focus of the first filter chip, where focus goes after a chip is
  /// removed while others are left. Replaced on each removal: the removed
  /// chip lets go of its node after the next chip has taken it, which would
  /// leave a shared node detached.
  FocusNode _firstChipFocus = FocusNode(debugLabel: 'tv-search-first-chip');

  /// Removes filter chips by switching to [next], then puts focus on the
  /// first chip left (or the Filters pill) so the D-pad never loses it.
  void _removeFilterChips(MetaFilters next) {
    final old = _firstChipFocus;
    _firstChipFocus = FocusNode(debugLabel: 'tv-search-first-chip');
    setState(() => _metaFilters = next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.dispose();
      if (!mounted) return;
      final target = _activeFilterEntries().isEmpty
          ? _filtersPillFocus
          : _firstChipFocus;
      if (target.context != null) target.requestFocus();
    });
  }

  /// The active filters as grey removable chips (OK removes one), plus Clear
  /// all when there are several; null when no filter is on.
  Widget? _newFilterChips() {
    final chips = _activeFilterEntries();
    if (chips.isEmpty) return null;
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(vertical: 3),
        children: [
          for (final (i, (label, without)) in chips.indexed) ...[
            TvGlassPill(
              key: ValueKey('tv-search-filter-chip-$label'),
              focusNode: i == 0 ? _firstChipFocus : null,
              label: label,
              selected: true,
              trailingIcon: Icons.close_rounded,
              onTap: () => _removeFilterChips(without),
            ),
            const SizedBox(width: 8),
          ],
          if (chips.length > 1)
            TvGlassPill(
              key: const ValueKey('tv-search-clear-filters'),
              label: context.l10n.clearAll,
              onTap: () =>
                  _removeFilterChips(MetaFilters(adult: _metaFilters.adult)),
            ),
        ],
      ),
    );
  }

  /// Each active filter's label with the filters left once it is removed.
  List<(String, MetaFilters)> _activeFilterEntries() {
    final f = _metaFilters;
    return [
      for (final g in f.genres)
        (g, f.copyWith(genres: [...f.genres]..remove(g))),
      for (final t in f.tags) (t, f.copyWith(tags: [...f.tags]..remove(t))),
      if (f.year != null) ('${f.year}', f.copyWith(clearYear: true)),
      if (f.season != null)
        (metaSeasonLabel(f.season!), f.copyWith(clearSeason: true)),
      if (f.format != null)
        (metaFormatLabel(f.format!), f.copyWith(clearFormat: true)),
      if (f.status != null)
        (metaStatusLabel(f.status!), f.copyWith(clearStatus: true)),
      if (f.minScore != null) ('${f.minScore}+', f.copyWith(clearScore: true)),
      if (f.sort != MetaSort.popularity)
        (metaSortLabel(context, f.sort), f.copyWith(sort: MetaSort.popularity)),
    ];
  }

  Widget _libraryControls() {
    final filterCount = metaFilterActiveCount(_metaFilters);
    final showAdult =
        sl.isRegistered<PlaybackPrefs>() &&
        sl<PlaybackPrefs>().adultMetadata &&
        (!sl.isRegistered<ViewerProfileStore>() ||
            sl<ViewerProfileStore>().adultMetadataAllowed);
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 0, 48, 20),
      child: Row(
        children: [
          TvFocusable(
            key: const ValueKey('tv-search-filters'),
            variant: TvFocusVariant.float,
            scale: 1.0,
            borderRadius: 999,
            waitForKeyUp: true,
            semanticLabel: context.l10n.filters,
            onTap: _openMetaFilters,
            builder: (focused) {
              final fg = filterCount > 0 || focused
                  ? AppColors.accent
                  : AppColors.textSecondary;
              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: focused
                      ? Colors.white.withValues(alpha: 0.08)
                      : AppColors.surface2,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.tune_rounded, size: 22, color: fg),
                    const SizedBox(width: 8),
                    Text(
                      context.l10n.filters,
                      style: TextStyle(
                        color: fg,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (filterCount > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.accent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$filterCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          if (_currentTarget != null) ...[
            const SizedBox(width: 12),
            _targetPill(),
          ],
          const SizedBox(width: 12),
          Expanded(child: _activeFilterChips()),
          if (showAdult) ...[const SizedBox(width: 12), _tvAdultToggle()],
        ],
      ),
    );
  }

  /// Removable chips for applied catalogue filters so D-pad can clear one
  /// without reopening the dialog.
  Widget _activeFilterChips() {
    final chips = _activeFilterEntries();
    if (chips.isEmpty) return const SizedBox.shrink();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        children: [
          for (final (label, without) in chips) ...[
            TvFocusable(
              variant: TvFocusVariant.float,
              scale: 1.0,
              borderRadius: 20,
              semanticLabel: label,
              onTap: () {
                setState(() => _metaFilters = without);
                if (_isLibrary) applyMetaFilters(context, without);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppColors.accent, width: 2),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: AppText.headline.copyWith(
                        color: AppColors.accent,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: AppColors.accent,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
          ],
          if (chips.length > 1)
            TvFocusable(
              key: const ValueKey('tv-search-clear-filters'),
              variant: TvFocusVariant.pill,
              scale: 1.0,
              semanticLabel: context.l10n.clearAll,
              onTap: () {
                final cleared = MetaFilters(adult: _metaFilters.adult);
                setState(() => _metaFilters = cleared);
                if (_isLibrary) applyMetaFilters(context, cleared);
              },
              builder: (focused) => Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
                child: Text(
                  context.l10n.clearAll,
                  style: TextStyle(
                    color: focused ? Colors.black : AppColors.accent,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tvAdultToggle() {
    final on = _metaFilters.adult;
    return TvFocusable(
      key: const ValueKey('tv-search-nsfw'),
      variant: TvFocusVariant.pill,
      onTap: () {
        setState(() => _metaFilters = _metaFilters.copyWith(adult: !on));
        if (_isLibrary) applyMetaFilters(context, _metaFilters);
      },
      builder: (focused) {
        final active = on || focused;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          decoration: BoxDecoration(
            color: on
                ? AppColors.accent.withValues(alpha: 0.16)
                : (focused
                      ? Colors.white.withValues(alpha: 0.08)
                      : AppColors.surface2),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: on ? AppColors.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Text(
            'NSFW',
            style: TextStyle(
              color: active ? AppColors.accent : AppColors.textSecondary,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      },
    );
  }

  /// All sources / Current source chips for an all-sources search (Z Mode
  /// off), as before the target chip existed.
  Widget _sourcesScopeChips() {
    return BlocBuilder<SearchBloc, SearchState>(
      buildWhen: (a, b) => a.currentSourceOnly != b.currentSourceOnly,
      builder: (context, state) {
        final current = state.currentSourceOnly;
        Widget chip({
          required Key key,
          required String label,
          required IconData icon,
          required bool selected,
          required bool value,
        }) {
          return TvFocusable(
            key: key,
            variant: TvFocusVariant.float,
            scale: 1.0,
            borderRadius: 999,
            onTap: () =>
                context.read<SearchBloc>().add(SearchScopeChanged(value)),
            builder: (focused) {
              final bg = selected ? Colors.white : Colors.transparent;
              final fg = selected
                  ? Colors.black
                  : (focused ? AppColors.textPrimary : AppColors.textSecondary);
              return Container(
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 13,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 18, color: fg),
                    const SizedBox(width: 8),
                    Text(
                      label,
                      style: TextStyle(
                        color: fg,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(48, 0, 48, 12),
          child: Row(
            children: [
              chip(
                key: const ValueKey('tv-search-scope-all'),
                label: context.l10n.allSources,
                icon: Icons.travel_explore_rounded,
                selected: !current,
                value: false,
              ),
              const SizedBox(width: 10),
              chip(
                key: const ValueKey('tv-search-scope-current'),
                label: context.l10n.currentSource,
                icon: Icons.filter_center_focus_rounded,
                selected: current,
                value: true,
              ),
            ],
          ),
        );
      },
    );
  }

  /// `Searching <target>` pill for the Classic layout; OK opens
  /// [_openTargetPicker] so D-pad users can change what Search runs on.
  Widget _targetPill() => BlocBuilder<SearchBloc, SearchState>(
    buildWhen: (a, b) => a.switchedSourceId != b.switchedSourceId,
    builder: (context, _) => TvFocusable(
      key: const ValueKey('tv-search-target'),
      // Open on release, like the New-style chip, so the release of this OK
      // press cannot land on the list it opens.
      waitForKeyUp: true,
      requireKeyDown: true,
      variant: TvFocusVariant.float,
      scale: 1.0,
      borderRadius: 999,
      semanticLabel: _targetLabel,
      onTap: _openTargetPicker,
      builder: (focused) {
        final fg = focused ? Colors.black : AppColors.accent;
        return Container(
          decoration: BoxDecoration(
            color: focused ? Colors.white : AppColors.surface2,
            borderRadius: BorderRadius.circular(999),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.swap_horiz_rounded, size: 20, color: fg),
              const SizedBox(width: 8),
              // Long source names scroll like a song title.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: TvMarqueeText(
                  _targetLabel,
                  style: TextStyle(
                    color: fg,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  /// Source this pinned search queries now (switched on this page, or the
  /// Home Source Catalogue one); null when Search is not pinned to a source.
  String? get _pinnedSourceId =>
      context.read<SearchBloc>().pinnedSourceId ?? widget.fixedSourceId;

  /// What this search runs on now: the pinned source (which can change
  /// inside the bloc) or else the target the parent reports.
  SearchTarget? get _currentTarget {
    final pinned = _pinnedSourceId;
    if (pinned != null) return SearchTarget.source(pinned);
    final target = widget.target;
    // After an Anime <-> Movie/TV switch a picked provider may no longer
    // apply (the repository then uses the saved one); name that instead.
    if (target != null && target.isMetadata) {
      final targets = _targets();
      if (!targets.contains(target)) {
        for (final t in targets) {
          if (t.isMetadata) return t;
        }
      }
    }
    return target;
  }

  /// Display name of [target] here.
  String _targetName(SearchTarget target) {
    final fixedName = widget.fixedSourceName;
    if (fixedName != null && target.sourceId == widget.fixedSourceId) {
      return fixedName;
    }
    return searchTargetName(target, allSources: context.l10n.allSources);
  }

  /// `Searching <target>` for the chip and pill.
  String get _targetLabel {
    final target = _currentTarget;
    return target == null
        ? context.l10n.searchIn
        : '${context.l10n.searching} ${_targetName(target)}';
  }

  /// Targets the picker, the Sources page and the phone remote offer:
  /// metadata providers, Stremio, all sources (several sources at once, in
  /// Z Mode too) and installed sources.
  List<SearchTarget> _targets() => tvSearchTargets(
    includeAllSources: true,
    everyKind: true,
    mode: widget.forceMode,
  );

  /// What the phone remote shows for this search: the current target and
  /// every target it can switch to (`{id, name, sources: [{id, name}]}`),
  /// plus `filters` (`{count, groups}`) when Filters & Genres can apply, and
  /// the Sources page's cards (`entries`: `[{id, name, subtitle, kind}]`)
  /// with the ids turned on now (`on`) for the phone's Sources sheet.
  Map<String, dynamic>? _remoteSnapshot() {
    if (!mounted) return null;
    final current = _currentTarget;
    if (current == null) return null;
    final filters = _remoteFilters();
    final targets = _targets();
    return {
      'id': current.id,
      'name': _targetName(current),
      'sources': [
        for (final t in targets) {'id': t.id, 'name': _targetName(t)},
      ],
      'entries': [
        for (final e in tvSourceEntries(context, targets, _targetName))
          {
            'id': e.id,
            'name': e.name,
            'subtitle': e.subtitle,
            'kind': e.kind.name,
          },
      ],
      'on': [..._sourcesOnNow(targets)],
      'filters': ?filters,
    };
  }

  /// Shares this search with the phone remote while it is the page on screen
  /// (active rail tab, no route on top), and stops sharing otherwise. Runs
  /// after each build: the shell rebuilds this page on every tab switch, and
  /// [routeIsCurrent] comes from [ModalRoute.of] in build so a route covering
  /// it rebuilds it too.
  void _syncRemoteSource(bool routeIsCurrent) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final onScreen =
          _currentTarget != null && _isActiveShellTab && routeIsCurrent;
      if (onScreen) {
        TvSearchSourceBridge.instance.attach(
          this,
          snapshot: _remoteSnapshot,
          onSwitch: (id) {
            final target = SearchTarget.fromId(id);
            if (target == null || !_targets().contains(target)) {
              throw StateError('That source is not available on the TV.');
            }
            _switchTarget(target);
          },
          onFilter: _onRemoteFilter,
          // The phone's Sources sheet: the same rules as the TV page.
          onSources: (ids) {
            final targets = _targets();
            final known = {for (final t in targets) t.id};
            if (!ids.every(known.contains)) {
              throw StateError('That source is not available on the TV.');
            }
            unawaited(_applySources(targets, ids));
          },
          // Only what the snapshot shows; results streaming in from each
          // source must not rebuild and re-send it.
          changes: context
              .read<SearchBloc>()
              .stream
              .map((s) => (s.switchedSourceId, s.currentSourceOnly))
              .distinct(),
        );
      } else {
        TvSearchSourceBridge.instance.detach(this);
      }
    });
  }

  /// Source ids an all-sources search covers now: just the Home source in
  /// current-source mode, else every listed source not switched off.
  Set<String> _allSourcesOn(List<SearchTarget> targets) {
    final bloc = context.read<SearchBloc>();
    if (bloc.state.currentSourceOnly) {
      final home = SearchTarget.source(sl<ActiveSourceCubit>().state);
      // Only when it is one of the listed sources (it can be hidden).
      return targets.contains(home) ? {home.id} : {};
    }
    // Read the switched-off set once, not once per source.
    final prefs = sl<SearchSourcePrefs>();
    final excluded = prefs.excluded;
    final catalogues = prefs.catalogues;
    return {
      for (final t in targets)
        if (t.sourceId case final id? when !excluded.contains(id))
          t.id
        else if (t.provider case final p? when catalogues.contains(p.name))
          t.id,
    };
  }

  /// Target ids this search runs on now, as the Sources page (TV or phone)
  /// shows them turned on.
  Set<String> _sourcesOnNow(List<SearchTarget> targets) {
    final current = _currentTarget;
    if (current == null) return <String>{};
    return current == const SearchTarget.allSources()
        ? _allSourcesOn(targets)
        : {current.id};
  }

  /// Badge on the Sources pill: the target's name, or "N sources" when an
  /// all-sources search covers several.
  String _sourcesBadge(SearchTarget target) {
    if (target != const SearchTarget.allSources()) return _targetName(target);
    final on = _allSourcesOn(_targets());
    return on.length == 1
        ? _targetName(SearchTarget.fromId(on.first) ?? target)
        : context.l10n.sourcesCount(on.length);
  }

  /// Opens the full-screen Sources page and applies what was turned on.
  Future<void> _openSourcesPage() async {
    final targets = _targets();
    if (targets.isEmpty) return;
    final picked = await showTvSourcesPage(
      context,
      entries: tvSourceEntries(context, targets, _targetName),
      initialOn: _sourcesOnNow(targets),
    );
    if (!mounted) return;
    if (picked != null) await _applySources(targets, picked);
    _refocus(_sourcesPillFocus);
  }

  /// After a full-screen page closes, puts focus back on [node] when the
  /// page left nothing focused here (the search may have been rebuilt).
  void _refocus(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || node.context == null) return;
      final focus = FocusManager.instance.primaryFocus;
      if (focus == null || focus.context == null || focus is FocusScopeNode) {
        node.requestFocus();
      }
    });
  }

  /// Runs this search on the [on] targets: one catalogue provider or one
  /// source directly; any other mix (catalogues included) as an all-sources
  /// search limited to them, with each catalogue as its own row on top
  /// (saved as the search-source choice, like the phone's).
  Future<void> _applySources(List<SearchTarget> targets, Set<String> on) async {
    final ids = <String>[];
    final all = <String>[];
    final catalogues = <PreferredProvider>[];
    for (final t in targets) {
      if (t.provider case final p?) {
        if (on.contains(t.id)) catalogues.add(p);
      } else if (t.sourceId case final id?) {
        all.add(id);
        if (on.contains(t.id)) ids.add(id);
      }
    }
    // Nothing turned on: keep searching what it searched before.
    if (ids.isEmpty && catalogues.isEmpty) return;
    if (ids.isEmpty && catalogues.length == 1) {
      return _switchTarget(SearchTarget.metadata(catalogues.single));
    }
    if (catalogues.isEmpty && ids.length == 1) {
      return _switchTarget(SearchTarget.source(ids.first));
    }
    final prefs = sl<SearchSourcePrefs>();
    await prefs.setCatalogues({for (final p in catalogues) p.name});
    await prefs.setManyIncluded(ids, true);
    await prefs.setManyIncluded(all.where((id) => !ids.contains(id)), false);
    if (!mounted) return;
    const target = SearchTarget.allSources();
    if (_currentTarget != target) {
      await sl<SearchPrefs>().setCurrentSourceOnly(false);
      _switchTarget(target);
      return;
    }
    // Same all-sources search, new set of sources: search again in place.
    final bloc = context.read<SearchBloc>();
    if (bloc.state.currentSourceOnly) {
      bloc.add(const SearchScopeChanged(false));
      return;
    }
    final query = _controller.text.trim().isNotEmpty
        ? _controller.text.trim()
        : bloc.state.query.trim();
    if (query.isNotEmpty) bloc.add(SearchRunRequested(query));
    setState(() => _sourcesRevision++);
  }

  /// D-pad list of everything this search can run on, focus on the current
  /// one. Picking one changes this search page only; the saved metadata
  /// provider and Home's catalogue stay as they are.
  Future<void> _openTargetPicker() async {
    final current = _currentTarget;
    final targets = _targets();
    if (targets.isEmpty) return;
    final picked = await showDialog<SearchTarget>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(context.l10n.searchIn),
        children: [
          SizedBox(
            width: 420,
            height: 360,
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final t in targets)
                  TvFocusable(
                    key: ValueKey('tv-search-target-${t.id}'),
                    waitForKeyUp: true,
                    // The OK that opened this list must not pick a row.
                    requireKeyDown: true,
                    autofocus:
                        t == current ||
                        (!targets.contains(current) &&
                            identical(t, targets.first)),
                    onTap: () => Navigator.pop(dialogContext, t),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _targetName(t),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (t == current) const Icon(Icons.check, size: 18),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    _switchTarget(picked);
  }

  /// Switches this search to [target] (from the page's picker or the phone
  /// remote). One source to another stays in this search (results swap in
  /// place); anything else asks [SearchScreen] to rebuild the search for the
  /// new target, carrying the typed text over.
  void _switchTarget(SearchTarget target) {
    if (!mounted || target == _currentTarget) return;
    final bloc = context.read<SearchBloc>();
    final id = target.sourceId;
    if (id != null &&
        bloc.fixedSourceId != null &&
        (id == bloc.fixedSourceId ||
            bloc.switchableSources().any((s) => s.id == id))) {
      _switchSource(id);
      return;
    }
    widget.onTargetPicked?.call(target, _controller.text, _metaFilters);
  }

  /// Switches this pinned search to [sourceId] inside the bloc. A typed but
  /// not yet submitted query is searched on the new source too, so the
  /// results panel never comes up empty.
  void _switchSource(String sourceId) {
    if (!mounted) return;
    final bloc = context.read<SearchBloc>();
    bloc.add(SearchPinnedSourceChanged(sourceId));
    final draft = _controller.text.trim();
    if (draft.isNotEmpty && draft != bloc.state.query.trim()) {
      bloc.add(SearchRunRequested(draft));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Only the small watcher depends on the route, so a route pushed over
    // the shell does not rebuild this whole (often offstage) page.
    return _RouteCurrentWatcher(
      onBuild: _syncRemoteSource,
      child: _buildPage(context),
    );
  }

  /// The search page itself; see [build].
  Widget _buildPage(BuildContext context) {
    if (_newSearch) {
      Widget keyboard(SearchState? state) => TvSearchInputScreen(
        key: const ValueKey('tv-new-search-page'),
        initialQuery: _controller.text,
        compactStyle: true,
        inlineSearch: true,
        controls: _cachedControls(),
        filterChips: _cachedFilterChips(),
        requestKey:
            '${_metaFilters.toJson()}:${state?.switchedSourceId ?? widget.fixedSourceId}:${ZModePrefs.streamKind}',
        recentQueries: widget.history?.recent() ?? const [],
        loadRecommendations: _loadTypingRecommendations,
        onQueryChanged: (query) => _controller.text = query,
        onSearchSubmitted: _recordNewSearch,
        onRecommendationSelected: _openNewSearchDetail,
        submittedResults: state == null
            ? null
            : [for (final group in state.sortedVisibleGroups) ...group.items],
        submittedLoading: state?.status == SearchStatus.loading,
        // A search with a catalogue in it shows a row per catalogue/source.
        submittedGroups:
            state == null ||
                !state.groups.any((g) => g.sourceId.startsWith('meta:'))
            ? null
            : [
                for (final g in state.sortedVisibleGroups)
                  TvSearchResultGroup(
                    id: g.sourceId,
                    name: g.sourceName,
                    items: g.items,
                  ),
              ],
      );
      if (_isLibrary) return keyboard(null);
      return BlocBuilder<SearchBloc, SearchState>(
        builder: (context, state) => keyboard(state),
      );
    }
    final hint = searchHintForScope(context, widget.scope);
    return BlocConsumer<SearchBloc, SearchState>(
      listenWhen: (a, b) =>
          a.status != b.status ||
          a.query != b.query ||
          a.suggestions != b.suggestions,
      listener: (context, state) => _syncShellBackIntercept(state),
      builder: (context, state) {
        return PopScope(
          // Idle Search lets the shell handle Back (Home / exit). An active
          // query owns Back so the remote does not leave the tab.
          canPop: !_isActiveSearch(state),
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            _clearToRoot();
          },
          child: Scaffold(
            backgroundColor: AppColors.bg,
            body: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Search field ──────────────────────────────────────────────────
                  // Original Classic field: OK / tap opens the system IME.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(48, 20, 48, 10),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.search_rounded,
                          size: 32,
                          color: AppColors.textSecondary,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: TvTextField(
                            controller: _controller,
                            autofocus: true,
                            textInputAction: TextInputAction.search,
                            onChanged: (text) => context.read<SearchBloc>().add(
                              SearchQueryChanged(text),
                            ),
                            onSubmitted: (text) => context
                                .read<SearchBloc>()
                                .add(SearchRunRequested(text)),
                            style: AppText.title.copyWith(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w400,
                            ),
                            cursorColor: Colors.white,
                            decoration: InputDecoration(
                              hintText: hint,
                              hintStyle: AppText.title.copyWith(
                                color: AppColors.textTertiary,
                                fontWeight: FontWeight.w400,
                              ),
                              border: UnderlineInputBorder(
                                borderSide: BorderSide(
                                  color: AppColors.hairline,
                                  width: 1,
                                ),
                              ),
                              enabledBorder: UnderlineInputBorder(
                                borderSide: BorderSide(
                                  color: AppColors.hairline,
                                  width: 1,
                                ),
                              ),
                              focusedBorder: const UnderlineInputBorder(
                                borderSide: BorderSide(
                                  color: Colors.white,
                                  width: 2,
                                ),
                              ),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 12,
                              ),
                            ),
                          ),
                        ),
                        // Voice search — D-pad RIGHT from the field reaches it. Only
                        // rendered when the device has a recogniser (see _checkVoice).
                        if (_voiceAvailable) ...[
                          const SizedBox(width: 12),
                          TvFocusable(
                            variant: TvFocusVariant.float,
                            scale: 1.08,
                            onTap: _startVoice,
                            semanticLabel: context.l10n.voiceSearch,
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppColors.surface2,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.mic_none_rounded,
                                size: 26,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (_isLibrary || _pinnedSourceId != null)
                    _libraryControls()
                  else ...[
                    _sourcesScopeChips(),
                    // Filters, Genres and the target pill, as on every
                    // other target.
                    if (widget.target != null) _libraryControls(),
                  ],
                  // ── Results / states ──────────────────────────────────────────────
                  Expanded(
                    child: BlocBuilder<SearchBloc, SearchState>(
                      builder: (context, state) {
                        // Show live suggestions while the user is typing but before
                        // a full search has run (same logic as the phone).
                        if (state.status != SearchStatus.success &&
                            state.suggestions.isNotEmpty) {
                          return _suggestionList(state.suggestions);
                        }
                        switch (state.status) {
                          case SearchStatus.idle:
                            return _idleView();
                          case SearchStatus.loading:
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(40, 8, 40, 40),
                              child: SkeletonGrid(
                                crossAxisCount: tvPosterGridColumns(context),
                                childAspectRatio: tvPosterGridAspect(context),
                              ),
                            );
                          case SearchStatus.error:
                            return EmptyState(
                              icon: Icons.error_outline,
                              message: context.l10n.searchFailedTryAgain,
                            );
                          case SearchStatus.success:
                            if (_isLibrary) return _resultsGrid(state);
                            return state.currentSourceOnly
                                ? _resultsGrid(state)
                                : _resultsRows(state);
                        }
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Idle (recent searches + empty prompt) ───────────────────────────────────

  /// Idle body: recent terms with a D-pad-focusable Clear, matching the phone
  /// landing page. Falls back to the empty prompt when there's nothing stored
  /// (tests that omit [SearchScreenTv.history] hit this path too).
  /// Browse by genre, from Search's idle body.
  ///
  /// The rail cannot take a seventh item — at 960x540 a seventh pushes
  /// Settings off the drawer entirely. Search's idle body is the honest home
  /// for it: browsing by genre IS a search, and this is the screen you are
  /// already on when you have nothing typed.
  ///
  /// Hidden when the catalogue cannot filter, exactly as the phone card is.
  Widget _genresEntry() {
    if (!_metaSupportsFilters) return const SizedBox.shrink();
    // Browses on the provider this search runs on (the saved one for a
    // source or Stremio search).
    final prefer = _isLibrary ? widget.metadataPrefer : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 4, 48, 0),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: TvFocusable(
          key: const ValueKey('tv-search-genres'),
          variant: TvFocusVariant.pill,
          waitForKeyUp: true,
          semanticLabel: context.l10n.genres,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => GenresScreenTv(prefer: prefer),
            ),
          ),
          builder: (focused) {
            final fg = focused ? Colors.black : AppColors.accent;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.local_offer_outlined, size: 20, color: fg),
                  const SizedBox(width: 10),
                  Text(
                    context.l10n.genres,
                    style: TextStyle(
                      color: fg,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _idleView() {
    final history = widget.history;
    final recent = history?.recent() ?? const <String>[];
    if (history == null || recent.isEmpty) {
      return Column(
        children: [
          _genresEntry(),
          Expanded(
            child: EmptyState(
              icon: Icons.search_rounded,
              message: context.l10n.searchForSomethingToWatch,
            ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 4),
      children: [
        // Also above the recents. main only put it on the empty branch, which
        // made Genres unreachable the moment you had searched once.
        _genresEntry(),
        Padding(
          padding: const EdgeInsets.fromLTRB(48, 8, 48, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  context.l10n.recentSearches,
                  style: AppText.overline,
                ),
              ),
              TvFocusable(
                key: const ValueKey('tv-search-clear-history'),
                variant: TvFocusVariant.pill,
                semanticLabel: context.l10n.clearSearchHistory,
                onTap: () async {
                  await history.clear();
                  if (mounted) setState(() {});
                },
                builder: (focused) {
                  final fg = focused ? Colors.black : AppColors.accent;
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    child: Text(
                      context.l10n.clear,
                      style: TextStyle(
                        color: fg,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        for (final q in recent)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 48, vertical: 2),
            child: TvListFocusable(
              // KeyDown would run the search and dispose this row before KeyUp;
              // Filters (waitForKeyUp) then treats that KeyUp as its own tap.
              waitForKeyUp: true,
              onTap: () {
                _controller.value = TextEditingValue(
                  text: q,
                  selection: TextSelection.collapsed(offset: q.length),
                );
                context.read<SearchBloc>().add(SearchRunRequested(q));
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.history_rounded,
                      size: 22,
                      color: AppColors.textTertiary,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        q,
                        style: AppText.headline.copyWith(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  // ── Results grid ─────────────────────────────────────────────────────────────

  /// Flat D-pad-navigable poster grid of all visible results across all sources.
  ///
  /// Source grouping (phone's horizontal rows) doesn't translate to TV D-pad
  /// navigation; a flat grid lets the user move through all results with a
  /// single D-pad sweep. The data comes from [SearchState.visibleResults] which
  /// honours the active sort + content-type / genre / decade filters — identical
  /// to what the phone's flat-grid path uses.
  Widget _resultsGrid(SearchState state) {
    final items = state.visibleResults;
    if (items.isEmpty) return _noResults(state);
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(40, 8, 40, 40),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: tvPosterGridColumns(context),
        // Keep the grid geometry aligned with the selected title placement.
        childAspectRatio: tvPosterGridAspect(context),
        crossAxisSpacing: 18,
        mainAxisSpacing: 22,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        // First result gets autofocus so D-pad DOWN from the field lands here.
        return TvPosterTile(
          autofocus: i == 0,
          title: item.title,
          logoItem: item,
          surface: CustomPosterSurface.search,
          imageUrl: item.cover,
          wideImageUrl: item.banner,
          headers: item.coverHeaders,
          genres: item.genres,
          isAdult: item.isAdult,
          scoreBadge: item.score,
          tags: _tagsFor(item),
          qualityBadge: item.quality,
          dubBadge: item.dubBadge,
          onTap: () => _openDetail(item),
        );
      },
    );
  }

  /// Shared "nothing matched" panel — used by both the flat grid (current
  /// source) and the grouped rows (all sources).
  Widget _noResults(SearchState state) {
    final l10n = context.l10n;
    return Center(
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
            l10n.noResultsFor(state.query),
            textAlign: TextAlign.center,
            style: AppText.headline,
          ),
          const SizedBox(height: 6),
          Text(
            l10n.checkTheSpellingOrTryADifferentTitle,
            textAlign: TextAlign.center,
            style: AppText.body,
          ),
        ],
      ),
    );
  }

  // ── Grouped rows (all-sources) ────────────────────────────────────────────────

  /// CloudStream-style source-grouped results: one horizontal row per source
  /// (header = source name + count), stacked vertically in arrival order. D-pad
  /// UP/DOWN moves between sources, LEFT/RIGHT within a source — the same feel as
  /// the TV Home rows. Only used for the "All sources" scope; a single source
  /// still renders as the flat [_resultsGrid].
  Widget _resultsRows(SearchState state) {
    final groups = state.sortedVisibleGroups;
    if (groups.isEmpty) return _noResults(state);
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 40),
      itemCount: groups.length,
      itemBuilder: (context, gi) {
        final g = groups[gi];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 18, 48, 10),
              child: Text(
                context.l10n.sourceNameItemCount(g.sourceName, g.items.length),
                style: AppText.headline,
              ),
            ),
            SizedBox(
              // Poster (130 × 195 at 2:3) + title + focus-scale headroom.
              height:
                  (posterLayout(context) == PosterCardLayout.wide
                      ? 175.0
                      : 250.0) *
                  posterCardScale(context),
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                // Don't clip the focused card's scale-up + glow.
                clipBehavior: Clip.none,
                padding: const EdgeInsets.symmetric(horizontal: 40),
                itemCount: g.items.length,
                itemBuilder: (context, i) {
                  final item = g.items[i];
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: 16),
                    child: SizedBox(
                      width:
                          (posterLayout(context) == PosterCardLayout.wide
                              ? 208.0
                              : 130.0) *
                          posterCardScale(context),
                      // First tile of the first row gets autofocus so D-pad DOWN
                      // from the field/suggestions lands on a result.
                      child: TvPosterTile(
                        autofocus: gi == 0 && i == 0,
                        title: item.title,
                        logoItem: item,
                        surface: CustomPosterSurface.search,
                        imageUrl: item.cover,
                        wideImageUrl: item.banner,
                        headers: item.coverHeaders,
                        genres: item.genres,
                        isAdult: item.isAdult,
                        scoreBadge: item.score,
                        tags: _tagsFor(item),
                        qualityBadge: item.quality,
                        dubBadge: item.dubBadge,
                        onTap: () => _openDetail(item),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  // ── Suggestion list ───────────────────────────────────────────────────────────

  /// D-pad-navigable suggestion list shown while the user is typing.
  ///
  /// Each suggestion is wrapped in [TvFocusable] so the user can D-pad down
  /// from the field and OK to fill + run that query without re-opening the
  /// keyboard.
  Widget _suggestionList(List<String> suggestions) {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: suggestions.length,
      itemBuilder: (context, i) {
        final s = suggestions[i];
        // The 48px gap lives OUTSIDE TvFocusable and scale is 1.0 — a full-width
        // row otherwise makes the focus ring overflow off the right edge and
        // overlap the field above (tester report).
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 48, vertical: 2),
          child: TvListFocusable(
            waitForKeyUp: true,
            onTap: () {
              _controller.value = TextEditingValue(
                text: s,
                selection: TextSelection.collapsed(offset: s.length),
              );
              context.read<SearchBloc>().add(SearchRunRequested(s));
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
              child: Row(
                children: [
                  const Icon(
                    Icons.search_rounded,
                    size: 22,
                    color: AppColors.textTertiary,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      s,
                      style: AppText.headline.copyWith(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Calls [onBuild] with whether its route is the current one, on every build
/// of its own: the first one and each time the route's status changes. Keeps
/// that route dependency off the large search page around it.
class _RouteCurrentWatcher extends StatelessWidget {
  const _RouteCurrentWatcher({required this.onBuild, required this.child});

  /// Receives `ModalRoute.of(context)?.isCurrent`, true outside any route.
  final void Function(bool routeIsCurrent) onBuild;

  /// The page shown unchanged.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    onBuild(ModalRoute.of(context)?.isCurrent ?? true);
    return child;
  }
}

/// Small blue badge on the Sources pill naming what the search runs on now
/// (for example AniList or one source's name); long names are cut short.
class _TargetBadge extends StatelessWidget {
  /// Shows [name].
  const _TargetBadge({required this.name});

  /// Target name shown in the badge.
  final String name;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 24,
      constraints: const BoxConstraints(maxWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 9),
      decoration: BoxDecoration(
        color: const Color(0xFF02A9FF),
        borderRadius: BorderRadius.circular(12),
      ),
      // widthFactor 1: as wide as the name, not the whole 150 px allowed.
      child: Center(
        widthFactor: 1,
        child: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11.5,
            height: 1,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}
