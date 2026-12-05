import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/di/injector.dart';
import '../../core/mode/content_mode.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/models/watch_status.dart';
import '../../core/playback/category_store.dart';
import '../../core/playback/my_list.dart';
import '../../core/profiles/profile_scope.dart';
import '../../core/playback/playback_prefs.dart' show PosterCardLayout;
import '../../core/playback/watch_history.dart';
import '../../core/stremio/stremio_library_badge.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/prefs/list_sort.dart';
import 'arrange_tabs_screen.dart';
import '../../core/theme/app_colors.dart';
import '../../core/tracker/tracker_item_url.dart';
import '../../l10n/l10n.dart';
import '../../core/tracker/tracker_hub.dart';
import '../../core/tv/tv_poster_tile.dart';
import '../../core/tv/tv_shell_tab_scope.dart';
import '../../core/ui/poster_card.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/ui/list_status_sheet.dart';
import '../../core/ui/states.dart';
import '../../core/ui/tracker_entry_sheet.dart';
import '../../core/ui/tracker_badge.dart';
import '../detail/detail_screen.dart';
import 'cubit/my_list_cubit.dart';
import 'cubit/tracker_list_cubit.dart';
import 'library_filter.dart';
import 'home_screen_tv.dart' show TvBackdropStage;
import 'my_list_tv_panel.dart';
import 'search_screen.dart';
import 'tv_search/tv_glass_pill.dart';

/// Left inset of the tabs and grid, the same as Home's rows.
const double _kEdge = 24;

/// Grid columns for portrait posters: seven across, so a long list goes
/// down a row at a time instead of along one endless row.
const int _kPortraitColumns = 7;

/// Grid columns when the user picked wide posters.
const int _kWideColumns = 3;

/// Space between grid columns.
const double _kGridGap = 14;

/// Grid insets: room for the focused poster's scale and ring on every side.
const EdgeInsets _kGridPadding = EdgeInsets.fromLTRB(_kEdge, 12, 24, 24);

/// TV My List backed by [MyListCubit] (own list) and [TrackerListCubit]
/// (AniList / MAL / Simkl when connected).
///
/// Laid out like Home ([TvBackdropStage]): the focused title's backdrop fills
/// the top of the screen with its logo (or title), type / year / episodes
/// line, rating, list status with progress, and synopsis top-left
/// ([MyListTvStageInfo]). The source pills sit top-right. Just above the
/// posters, the status tabs show ONE list at a time (Watching, Planning,
/// ...), and that list is a seven-across poster grid that scrolls down.
///
/// OK on a poster opens the show page (or Search for a tracker stub that
/// can't be identified); a held OK opens the same status/remove sheet as
/// the phone long-press. The rail↔content focus bridge in [RootShellTv]
/// handles LEFT from the first column → rail.
class MyListScreenTv extends StatefulWidget {
  const MyListScreenTv({super.key, this.initialStatus});

  /// Land on one status chip instead of All — same contract as the phone
  /// screen's [MyListScreen.initialStatus].
  final WatchStatus? initialStatus;

  @override
  State<MyListScreenTv> createState() => _MyListScreenTvState();
}

class _MyListScreenTvState extends State<MyListScreenTv> {
  late WatchStatus? _statusFilter = widget.initialStatus;
  // Until a chip is picked, the first chip (Watching by default) is on screen.
  bool _pickedFilter = false;
  String? _customListFilter;
  String? _categoryFilter;
  ListSort? _sort = ListSortPrefs.sortBy;
  bool _sortDesc = ListSortPrefs.descending;

  CategoryStore? get _cats =>
      sl.isRegistered<CategoryStore>() ? sl<CategoryStore>() : null;

  /// The title the backdrop shows: the focused poster's, or the first one of
  /// the list on screen.
  final ValueNotifier<MediaItem?> _stageFocus = ValueNotifier(null);

  /// Shown by the backdrop until any poster takes focus.
  MediaItem? _firstShown;

  /// Whether the own list (not a tracker) is on screen.
  bool _ownList = true;

  /// The backdrop item looked up for each list entry, and the entry key
  /// each backdrop item stands for, so the info block can find the latest
  /// entry (status and progress) for the title the backdrop shows.
  final Map<MyListEntry, MediaItem> _stageItemOf = HashMap.identity();
  final Map<MediaItem, String> _keyOfStageItem = HashMap.identity();
  final Map<String, MyListEntry> _entryByKey = {};

  /// Wraps the first poster, so the page can put focus on it when its tab
  /// opens.
  final FocusNode _firstPosterWrap = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// Grid index of the focused poster, or -1 when focus is elsewhere.
  int _focusedIndex = -1;

  /// Number of posters in the grid now, and how many sit in one row.
  int _gridCount = 0;
  int _gridColumns = _kPortraitColumns;

  /// The shell tab shown last time this page looked, to spot it opening.
  int? _shellTab;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tab = context
        .dependOnInheritedWidgetOfExactType<TvShellTabScope>()
        ?.activeIndex;
    if (tab != _shellTab) {
      _shellTab = tab;
      if (tab == TvShellTab.myList) {
        // Runs after the shell has focused the page's first control (the
        // chips), so opening My List from the dock lands on the first poster.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _firstPosterWrap.traversalDescendants
              .where((n) => n.canRequestFocus)
              .firstOrNull
              ?.requestFocus();
        });
      }
    }
  }

  @override
  void dispose() {
    _stageFocus.dispose();
    _firstPosterWrap.dispose();
    super.dispose();
  }

  /// This device's watch history, newest play per show, looked up by
  /// source + show id, by MAL id, and by title. Re-read each time the own
  /// list draws, so a title just watched shows its new progress.
  Map<String, HistoryEntry> _historyByShow = const {};
  Map<int, HistoryEntry> _historyByMal = const {};
  Map<String, HistoryEntry> _historyByTitle = const {};

  /// Re-reads the watch history into the lookups above.
  void _readHistory() {
    if (!sl.isRegistered<WatchHistory>()) return;
    final byShow = <String, HistoryEntry>{};
    final byMal = <int, HistoryEntry>{};
    final byTitle = <String, HistoryEntry>{};
    // Newest first, so the first one seen per key is the latest play.
    for (final h in sl<WatchHistory>().all()) {
      byShow.putIfAbsent('${h.sourceId}:${h.showId}', () => h);
      if (h.malId != null) byMal.putIfAbsent(h.malId!, () => h);
      final title = h.showTitle.trim().toLowerCase();
      if (title.isNotEmpty) byTitle.putIfAbsent(title, () => h);
    }
    _historyByShow = byShow;
    _historyByMal = byMal;
    _historyByTitle = byTitle;
  }

  /// The latest play of an own-list [item] on this device, or null.
  HistoryEntry? _historyFor(MediaItem item) =>
      _historyByShow['${item.sourceId}:${item.id}'] ??
      (item.malId == null ? null : _historyByMal[item.malId!]) ??
      _historyByTitle[item.title.trim().toLowerCase()];

  /// Episodes watched for [entry]: the tracker's count, or for the own list
  /// the count read from this device's watch history.
  int? _progressOf(MyListEntry entry) {
    if (entry.progress != null || !_ownList) return entry.progress;
    final h = _historyFor(entry.item);
    return h == null ? null : episodesWatchedFrom(h);
  }

  /// [entries] without manga and novels, which the TV cannot open.
  static List<MyListEntry> _videoOnly(List<MyListEntry> entries) => [
    for (final e in entries)
      if (e.item.type != ProviderType.manga &&
          e.item.type != ProviderType.novel)
        e,
  ];

  /// [entries] with one card per show. The same show saved from two places
  /// (the catalogue and a source, say) showed twice. Matched by MAL,
  /// AniList or TMDB id, or by the same title and kind when neither copy
  /// names a different MAL id; the copy with a status wins, else the first.
  static List<MyListEntry> _withoutDuplicates(List<MyListEntry> entries) {
    final out = <MyListEntry>[];
    final slotOf = <String, int>{};
    for (final e in entries) {
      final item = e.item;
      final title = item.title.trim().toLowerCase();
      final keys = [
        if (item.malId != null) 'mal:${item.malId}',
        if (item.anilistId != null) 'al:${item.anilistId}',
        if (item.tmdbId != null) 'tmdb:${item.tmdbId}:${item.tmdbIsTv}',
        if (title.isNotEmpty) 'title:${item.type.name}:$title',
      ];
      int? slot;
      for (final k in keys) {
        final at = slotOf[k];
        if (at == null) continue;
        final other = out[at].item.malId;
        // Same title, different MAL ids: two shows (a remake, say).
        if (k.startsWith('title:') &&
            other != null &&
            item.malId != null &&
            other != item.malId) {
          continue;
        }
        slot = at;
        break;
      }
      if (slot == null) {
        slot = out.length;
        out.add(e);
      } else if (out[slot].status == null && e.status != null) {
        out[slot] = e;
      }
      for (final k in keys) {
        slotOf.putIfAbsent(k, () => slot!);
      }
    }
    return out;
  }

  /// Identity of an entry across list reloads.
  static String _key(MyListEntry e) => '${e.item.sourceId}:${e.item.id}';

  /// The item the backdrop looks [entry]'s art up by. Tracker stubs are
  /// looked up by their catalogue id. Cached so the same entry always gives
  /// the same item.
  MediaItem _stageItem(MyListEntry entry) {
    final known = _stageItemOf[entry];
    if (known != null) return known;
    if (_stageItemOf.length > 600) {
      _stageItemOf.clear();
      _keyOfStageItem.clear();
    }
    final item = _ownList
        ? entry.item
        : (playableTrackerItem(entry.item) ?? entry.item);
    _stageItemOf[entry] = item;
    _keyOfStageItem[item] = _key(entry);
    _entryByKey[_key(entry)] = entry;
    return item;
  }

  /// Hands the list on screen to the backdrop after this frame: the latest
  /// entries for the info block, and its first title. When the list itself
  /// changed (another tab or source) and focus is not on a poster, the
  /// backdrop jumps to the new list's first title.
  void _publishShown(List<MyListEntry> shown) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final e in shown) {
        _entryByKey[_key(e)] = e;
      }
      final first = shown.isEmpty ? null : _stageItem(shown.first);
      final firstKey = first == null ? null : _keyOfStageItem[first];
      final shownKey = _firstShown == null
          ? null
          : _keyOfStageItem[_firstShown!];
      if (firstKey == shownKey) return;
      setState(() => _firstShown = first);
      if (first != null && _focusedIndex < 0) _stageFocus.value = first;
    });
  }

  /// RIGHT from the last poster of a row stays put: without this the move
  /// jumped up to the source pills in the top-right corner.
  KeyEventResult _onGridKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight ||
        _focusedIndex < 0) {
      return KeyEventResult.ignored;
    }
    final lastInRow =
        _focusedIndex % _gridColumns == _gridColumns - 1 ||
        _focusedIndex >= _gridCount - 1;
    return lastInRow ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  Future<void> _openOwnItem(BuildContext context, MediaItem item) async {
    final cubit = context.read<MyListCubit>();
    await Navigator.push(context, DetailScreen.route(item));
    cubit.reload();
  }

  /// TV used to send EVERY tracker entry to a search, even the ones carrying
  /// the catalogue id that opens Detail directly. Same rule as the phone now:
  /// open it if we can identify it, search only when we cannot.
  void _openTrackerItem(BuildContext context, MediaItem stub) {
    final item = playableTrackerItem(stub);
    if (item != null) {
      _openOwnItem(context, item);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(initialQuery: stub.title),
      ),
    );
  }

  ListSort _sortFor({required bool isMyList}) {
    final chosen = _sort;
    if (chosen != null && optionsFor(isMyList: isMyList).contains(chosen)) {
      return chosen;
    }
    return defaultSortFor(isMyList: isMyList);
  }

  void _cycleSort({required bool isMyList}) {
    final options = optionsFor(isMyList: isMyList);
    final current = _sortFor(isMyList: isMyList);
    final i = options.indexOf(current);
    final next = options[(i + 1) % options.length];
    setState(() => _sort = next);
    ListSortPrefs.save(next, _sortDesc);
  }

  Future<void> _arrangeTabs(List<ListCategory> categories) async {
    final profileId = _cats?.profileId ?? kDefaultProfileId;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArrangeTabsScreen(
          categories: categories,
          profileId: profileId,
          reading:
              sl.isRegistered<ContentModeCubit>() &&
              sl<ContentModeCubit>().state.isReading,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  void _toggleSortDir({required bool isMyList}) {
    setState(() => _sortDesc = !_sortDesc);
    ListSortPrefs.save(_sortFor(isMyList: isMyList), _sortDesc);
  }

  void _selectFilter(String id) {
    setState(() {
      _statusFilter = null;
      _customListFilter = null;
      _categoryFilter = null;
      _pickedFilter = true;
      if (id.startsWith('status:')) {
        final name = id.substring(7);
        _statusFilter = WatchStatus.values.firstWhere((s) => s.name == name);
      } else if (id.startsWith('cat:')) {
        _categoryFilter = id.substring(4);
      } else if (id.startsWith('list:')) {
        _customListFilter = id.substring(5);
      }
    });
  }

  String get _selectedFilterId {
    if (_categoryFilter != null) return 'cat:$_categoryFilter';
    if (_customListFilter != null) return 'list:$_customListFilter';
    if (_statusFilter != null) return 'status:${_statusFilter!.name}';
    return 'all';
  }

  @override
  Widget build(BuildContext context) {
    final reading =
        sl.isRegistered<ContentModeCubit>() &&
        sl<ContentModeCubit>().state.isReading;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: BlocBuilder<TrackerListCubit, TrackerListState>(
        builder: (context, tlState) {
          if (_ownList != tlState.isMyList) {
            _ownList = tlState.isMyList;
            _stageItemOf.clear();
            _keyOfStageItem.clear();
          }
          final ownEmpty = context.select<MyListCubit, bool>(
            (c) => !c.state.any(
              (e) =>
                  e.item.type != ProviderType.manga &&
                  e.item.type != ProviderType.novel,
            ),
          );
          final (band, rows) = tlState.isMyList
              ? _ownListBody(context)
              : _trackerBody(context, tlState);
          return TvBackdropStage(
            focused: _stageFocus,
            fallback: _firstShown,
            active: true,
            metaOf: (_) => Future.value(null),
            infoBuilder: (item, logoUrl) {
              final key = _keyOfStageItem[item];
              final entry = key == null ? null : _entryByKey[key];
              if (entry == null) return const SizedBox.shrink();
              return MyListTvStageInfo(
                entry: entry,
                logoUrl: logoUrl,
                lookupItem: (_) => item,
                reading: reading,
                lastWatched: _ownList ? _historyFor(entry.item) : null,
              );
            },
            header: Align(
              alignment: Alignment.topRight,
              child: _SourceChips(
                tlState: tlState,
                // With posters the first one takes focus.
                autofocus: tlState.isMyList && ownEmpty,
              ),
            ),
            band: band,
            rows: rows,
          );
        },
      ),
    );
  }

  /// The status tabs and the grid of the own list.
  (Widget?, Widget) _ownListBody(BuildContext context) {
    return (
      null,
      BlocBuilder<MyListCubit, List<MyListEntry>>(
        builder: (context, all) {
          // The TV has no reader: saved manga or novels (from a restored
          // backup, say) are left out.
          final entries = _withoutDuplicates(_videoOnly(all));
          _readHistory();
          if (entries.isEmpty) {
            _publishShown(const []);
            return EmptyState(
              icon: Icons.bookmark_outline,
              message: context.l10n.titlesYouAddAppearHere,
            );
          }
          return _filteredGrid(
            context,
            entries: entries,
            isMyList: true,
            autofocusFirst: true,
            onTap: (item) => _openOwnItem(context, item),
            onLongPress: (entry) {
              final cubit = context.read<MyListCubit>();
              showListStatusSheet(
                context,
                item: entry.item,
                malId: entry.item.malId,
                tmdbId: entry.item.tmdbId,
                tmdbIsTv: entry.item.tmdbIsTv,
                imdbId: entry.item.imdbId,
                onChanged: cubit.reload,
              );
            },
          );
        },
      ),
    );
  }

  /// The status tabs and the grid of a tracker's list, or its loading,
  /// error or empty state.
  (Widget?, Widget) _trackerBody(
    BuildContext context,
    TrackerListState tlState,
  ) {
    // AniList and MAL hand back the manga side of the account too; the TV
    // has no reader, so those rows stay off this page like the own list's.
    final trackerEntries = _videoOnly(tlState.entries);
    // Loading, error and empty states leave the backdrop on the last title.
    if (tlState.status == TrackerListStatus.loading ||
        tlState.status == TrackerListStatus.error ||
        trackerEntries.isEmpty) {
      _publishShown(const []);
    }
    switch (tlState.status) {
      case TrackerListStatus.loading:
        return (
          null,
          Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 48),
              child: CircularProgressIndicator(color: AppColors.accent),
            ),
          ),
        );
      case TrackerListStatus.error:
        return (
          null,
          EmptyState(
            icon: Icons.cloud_off_rounded,
            message: context.l10n.couldnTLoadTryAgainFromSettings,
          ),
        );
      case TrackerListStatus.idle:
      case TrackerListStatus.ready:
        if (trackerEntries.isEmpty) {
          return (
            null,
            EmptyState(
              icon: Icons.bookmark_outline,
              message: context.l10n.noTitlesInThisList,
            ),
          );
        }
        final tracker = tlState.tracker!;
        return (
          null,
          _filteredGrid(
            context,
            entries: trackerEntries,
            isMyList: false,
            customListNames: tlState.customListNames,
            autofocusFirst: true,
            onTap: (item) => _openTrackerItem(context, item),
            onLongPress: (entry) {
              showTrackerEntrySheet(
                context,
                tracker: tracker,
                item: entry.item,
                status: entry.status,
                progress: entry.progress,
                score: entry.score,
                tmdbIsTv: entry.tmdbIsTv,
                customLists: entry.customLists,
                isPrivate: entry.isPrivate,
                onFind: () => _openTrackerItem(context, entry.item),
                onChanged: () => context.read<TrackerListCubit>().refresh(),
              );
            },
          ),
        );
    }
  }

  /// The status tabs (one list at a time) over the grid of that list.
  Widget _filteredGrid(
    BuildContext context, {
    required List<MyListEntry> entries,
    required bool isMyList,
    required bool autofocusFirst,
    required void Function(MediaItem) onTap,
    required void Function(MyListEntry) onLongPress,
    List<String> customListNames = const [],
  }) {
    final statuses = presentLibraryStatuses(entries);
    final customLists = <String>[...customListNames];
    if (!isMyList) {
      for (final e in entries) {
        for (final name in e.customLists) {
          if (!customLists.contains(name)) customLists.add(name);
        }
      }
      customLists.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }
    final categories = isMyList
        ? (_cats?.all() ?? const <ListCategory>[])
        : const <ListCategory>[];

    // All, the statuses and the own categories, in the order the user
    // arranged them (own list); the first one is on screen until a tab is
    // picked.
    final tabIds = [
      'all',
      for (final st in statuses) 'status:${st.name}',
      for (final c in categories) 'cat:${c.id}',
    ];
    final orderedIds = isMyList
        ? orderLibraryTabs(
            tabIds,
            (id) => id,
            profileId: _cats?.profileId ?? kDefaultProfileId,
          )
        : tabIds;
    final selectedId =
        isMyList && !_pickedFilter && widget.initialStatus == null
        ? orderedIds.first
        : _selectedFilterId;
    final statusFilter = selectedId.startsWith('status:')
        ? WatchStatus.values.byName(selectedId.substring(7))
        : null;
    final categoryId = selectedId.startsWith('cat:')
        ? selectedId.substring(4)
        : null;

    // How many titles each status tab holds.
    final counts = <String, int>{'all': entries.length};
    for (final e in entries) {
      final st = e.status;
      if (st != null) {
        counts['status:${st.name}'] = (counts['status:${st.name}'] ?? 0) + 1;
      }
    }

    final shown = sortLibrary(
      filterLibraryEntries(
        entries,
        status: statusFilter,
        customList: _customListFilter,
        inCategory: categoryId == null
            ? null
            : (e) => _cats?.isIn(e.item, categoryId) ?? false,
      ),
      _sortFor(isMyList: isMyList),
      _sortDesc,
    );
    final shuffleCandidates = isMyList
        ? shown
        : shown
              .where((entry) => playableTrackerItem(entry.item) != null)
              .toList();
    _publishShown(shown);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FilterChips(
          statuses: statuses,
          counts: counts,
          customLists: isMyList ? const [] : customLists,
          categories: categories,
          selectedId: selectedId,
          sortLabel: _sortChipLabel(isMyList: isMyList),
          // The first poster takes focus; with none, the first chip does.
          autofocusAll: shown.isEmpty,
          tabIds: orderedIds,
          onArrange: isMyList ? () => _arrangeTabs(categories) : null,
          onSelect: _selectFilter,
          onCycleSort: () => _cycleSort(isMyList: isMyList),
          onToggleSortDir: () => _toggleSortDir(isMyList: isMyList),
          onShuffle: shuffleCandidates.isEmpty
              ? null
              : () {
                  final entry = pickRandomLibraryEntry(shuffleCandidates);
                  if (entry != null) onTap(entry.item);
                },
        ),
        Expanded(
          child: shown.isEmpty
              ? EmptyState(
                  icon: Icons.filter_list_off_rounded,
                  message: context.l10n.noTitlesInThisList,
                )
              : _posterGrid(
                  entries: shown,
                  autofocusFirst: autofocusFirst,
                  onTap: onTap,
                  onLongPress: onLongPress,
                ),
        ),
      ],
    );
  }

  String _sortChipLabel({required bool isMyList}) {
    final by = _sortFor(isMyList: isMyList);
    return '${listSortLabel(by)} · ${listSortDirectionLabel(by, _sortDesc)}';
  }

  /// Seven posters across; going down moves a whole row, so a long list
  /// scrolls down rather than sideways.
  Widget _posterGrid({
    required List<MyListEntry> entries,
    required bool autofocusFirst,
    required void Function(MediaItem) onTap,
    required void Function(MyListEntry) onLongPress,
  }) {
    final wide = posterLayout(context) == PosterCardLayout.wide;
    final columns = wide ? _kWideColumns : _kPortraitColumns;
    final titleHeight = posterTitleInside(context, wide: wide) ? 0.0 : 28.0;
    _gridColumns = columns;
    _gridCount = entries.length;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onGridKey,
      child: LayoutBuilder(
        builder: (context, box) {
          final cellWidth =
              (box.maxWidth -
                  _kGridPadding.horizontal -
                  _kGridGap * (columns - 1)) /
              columns;
          final artHeight = wide ? cellWidth * 9 / 16 : cellWidth * 3 / 2;
          return GridView.builder(
            // Insets keep the focused poster's scale and ring inside the
            // grid instead of under the tabs.
            padding: _kGridPadding,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              childAspectRatio: cellWidth / (artHeight + titleHeight),
              crossAxisSpacing: _kGridGap,
              mainAxisSpacing: 14,
            ),
            itemCount: entries.length,
            itemBuilder: (context, i) => Focus(
              focusNode: i == 0 ? _firstPosterWrap : null,
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: (has) => _onPosterFocus(i, entries[i], has),
              child: _posterTile(
                entries[i],
                autofocus: autofocusFirst && i == 0,
                onTap: onTap,
                onLongPress: onLongPress,
              ),
            ),
          );
        },
      ),
    );
  }

  /// Keeps the focused grid index in step with focus and points the
  /// backdrop at the focused poster. Focus moving up to the tabs keeps the
  /// last poster on the backdrop.
  void _onPosterFocus(int index, MyListEntry entry, bool has) {
    if (has) {
      _focusedIndex = index;
      _stageFocus.value = _stageItem(entry);
    } else if (_focusedIndex == index) {
      _focusedIndex = -1;
    }
  }

  /// One poster card of the grid.
  Widget _posterTile(
    MyListEntry entry, {
    required bool autofocus,
    required void Function(MediaItem) onTap,
    required void Function(MyListEntry) onLongPress,
  }) {
    return TvPosterTile(
      autofocus: autofocus,
      title: entry.item.title,
      logoItem: entry.item,
      surface: CustomPosterSurface.library,
      topLeftBadge: behindLabel(entry, context.l10n.comingSoonShort),
      topRightBadge: entry.item.sourceId == stremioSourceId
          ? const StremioLibraryBadge()
          : entry.isPrivate
          ? const PrivateTrackerBadge()
          : null,
      imageUrl: entry.item.cover,
      wideImageUrl: entry.item.banner,
      headers: entry.item.coverHeaders,
      genres: entry.item.genres,
      isAdult: entry.item.isAdult,
      scoreBadge: entry.item.score,
      progressBadge: _progressOf(entry) == null
          ? null
          : '${entry.item.type == ProviderType.manga || entry.item.type == ProviderType.novel ? 'Ch' : 'EP'} ${_progressOf(entry)}',
      onTap: () => onTap(entry.item),
      onLongPress: () => onLongPress(entry),
    );
  }
}

/// Focusable source pills beside the title: My List + each connected
/// tracker. Hidden when no trackers are connected.
class _SourceChips extends StatelessWidget {
  /// Creates the source pills for [tlState].
  const _SourceChips({required this.tlState, this.autofocus = false});

  final TrackerListState tlState;

  /// Focus the My List pill on open; only when there is no poster to take
  /// focus instead.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    if (!sl.isRegistered<TrackerHub>() ||
        !sl.isRegistered<ContentModeCubit>()) {
      return const SizedBox.shrink();
    }
    final hub = sl<TrackerHub>();
    return AnimatedBuilder(
      animation: Listenable.merge(hub.trackers),
      builder: (context, _) {
        final connected = hub
            .connectedForMode(sl<ContentModeCubit>().state)
            .toList();
        if (connected.isEmpty) return const SizedBox.shrink();

        final cubit = context.read<TrackerListCubit>();
        // Clip.none so the horizontal scroll doesn't shave the focus scale.
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 16, 4),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            child: Row(
              children: [
                TvGlassPill(
                  autofocus: autofocus,
                  height: 28,
                  fontSize: 13,
                  label: context.l10n.myList,
                  selected: tlState.isMyList,
                  onTap: () {
                    cubit.selectMyList();
                    if (sl.isRegistered<MyListStore>()) {
                      unawaited(sl<MyListStore>().pullFromCloud());
                    }
                  },
                ),
                for (final t in connected) ...[
                  const SizedBox(width: 8),
                  TvGlassPill(
                    height: 28,
                    fontSize: 13,
                    label: t.displayName == 'MyAnimeList'
                        ? 'MAL'
                        : t.displayName,
                    selected: tlState.tracker == t,
                    onTap: () => cubit.selectTracker(t),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Status / custom-list / category pills plus sort, arrange and shuffle.
/// One row so D-pad focus stays a single left-right pass above the grid;
/// the status tabs show one list at a time, each with its count.
class _FilterChips extends StatelessWidget {
  /// Creates the filter row.
  const _FilterChips({
    required this.statuses,
    this.counts = const {},
    required this.customLists,
    required this.categories,
    required this.selectedId,
    required this.sortLabel,
    required this.autofocusAll,
    required this.onSelect,
    required this.onCycleSort,
    required this.onToggleSortDir,
    required this.tabIds,
    this.onArrange,
    this.onShuffle,
  });

  final List<WatchStatus> statuses;

  /// How many titles each tab holds, by tab id; shown as a badge.
  final Map<String, int> counts;
  final List<String> customLists;
  final List<ListCategory> categories;
  final String selectedId;
  final String sortLabel;
  final bool autofocusAll;
  final void Function(String id) onSelect;
  final VoidCallback onCycleSort;
  final VoidCallback onToggleSortDir;
  final VoidCallback? onShuffle;
  /// All, status and category tab ids, in the order they show.
  final List<String> tabIds;
  final VoidCallback? onArrange;

  @override
  Widget build(BuildContext context) {
    final reading =
        sl.isRegistered<ContentModeCubit>() &&
        sl<ContentModeCubit>().state.isReading;
    Widget tab(String id, String label, {bool autofocus = false}) =>
        TvGlassPill(
          autofocus: autofocus,
          label: label,
          badge: counts[id],
          selected: selectedId == id,
          onTap: () => onSelect(id),
        );
    final labels = <String, String>{
      'all': context.l10n.all,
      for (final st in statuses)
        'status:${st.name}': shortLabelFor(st, reading: reading),
      for (final c in categories) 'cat:${c.id}': c.name,
    };
    final chips = <Widget>[
      for (var i = 0; i < tabIds.length; i++) ...[
        if (i > 0) const SizedBox(width: 8),
        tab(tabIds[i], labels[tabIds[i]]!, autofocus: i == 0 && autofocusAll),
      ],
      for (final name in customLists) ...[
        const SizedBox(width: 8),
        tab('list:$name', name),
      ],
      const SizedBox(width: 16),
      TvGlassPill(
        icon: Icons.sort_rounded,
        label: sortLabel,
        onTap: onCycleSort,
        onLongPress: onToggleSortDir,
      ),
      if (onArrange != null) ...[
        const SizedBox(width: 8),
        TvGlassPill(
          icon: Icons.swap_horiz_rounded,
          label: 'Arrange tabs',
          onTap: onArrange!,
        ),
      ],
      if (onShuffle != null) ...[
        const SizedBox(width: 8),
        TvGlassPill(
          icon: Icons.shuffle_rounded,
          label: context.l10n.shuffle,
          onTap: onShuffle!,
        ),
      ],
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(_kEdge, 0, 16, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        child: Row(children: chips),
      ),
    );
  }
}
