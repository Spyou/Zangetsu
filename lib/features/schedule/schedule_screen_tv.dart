import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import '../../core/models/home_section.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/schedule/schedule_models.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/zmode/zmode_ids.dart';
import '../home/home_screen_tv.dart'
    show TvBackdropInfo, TvBackdropMeta, TvBackdropStage, TvRail;
import '../home/tv_search/tv_glass_pill.dart';
import 'schedule_cubit.dart';
import 'schedule_screen.dart' show openCanonical;
import '../../l10n/l10n.dart';

String _fmtTime(DateTime d, String locale) => DateFormat.jm(locale).format(d);

/// "Aired", "Soon", "in 3h" or "in 2d" for an episode airing at [airs].
String _countdown(AppLocalizations l10n, DateTime airs, DateTime now) {
  final diff = airs.difference(now);
  if (diff.isNegative) return l10n.scheduleAired;
  if (diff.inMinutes < 60) return l10n.scheduleSoon;
  if (diff.inHours < 24) return l10n.scheduleInHours(diff.inHours);
  return l10n.scheduleInDays(diff.inDays);
}

String _monthDay(DateTime d, String locale) =>
    DateFormat.yMMMd(locale).format(d);

/// How the rows scroll to follow focus; the same glide as the TV Home rows.
const Curve _kRowGlide = Curves.easeOutCubic;

/// Duration of that scroll, as on TV Home.
const Duration _kRowGlideTime = Duration(milliseconds: 260);

/// Rows slide only when focus comes within about one poster of an edge, as
/// on TV Home.
const double _kRowEdge = 124;

/// TV Schedule laid out like TV Home: the focused show's backdrop, logo,
/// meta line and a two-line synopsis on top, the Anime / Movies & TV / My
/// List tabs top-right, and Home's poster rows below.
///
/// Rows are one per day. The first row is the day picked in the day pills
/// (which sit in that row's title band), and the rest of the week follows
/// underneath, so Down walks forward through the week. Today's row lists
/// what is still to air first and the aired episodes last, dimmed. Movies &
/// TV has no day pills (as before) and gets one row per release date.
class ScheduleScreenTv extends StatefulWidget {
  /// Creates the TV Schedule page.
  const ScheduleScreenTv({super.key});

  @override
  State<ScheduleScreenTv> createState() => _ScheduleScreenTvState();
}

/// Holds the picked tab and day, the focused show and the D-pad bridges
/// between the rows, the day pills and the tabs.
class _ScheduleScreenTvState extends State<ScheduleScreenTv> {
  int _tab = 0; // 0 = Anime, 1 = Movies & TV, 2 = My List
  late final DateTime _today;
  late DateTime _selectedDay;

  /// The show whose card has focus; drives the backdrop.
  final ValueNotifier<MediaItem?> _focused = ValueNotifier<MediaItem?>(null);

  /// Index of the row that last had focus. The day pills show only while
  /// it is the first row, so they never sit over a later row's title.
  final ValueNotifier<int> _focusedRow = ValueNotifier<int>(0);

  /// Focus nodes for the three tabs, so Up from the rows and pills lands on
  /// the picked one.
  final List<FocusNode> _tabNodes = List.generate(
    3,
    (i) => FocusNode(debugLabel: 'tv-schedule-tab-$i'),
  );

  /// Focus nodes for the seven day pills, so Up from the rows lands on the
  /// picked day.
  final List<FocusNode> _dayNodes = List.generate(
    7,
    (i) => FocusNode(debugLabel: 'tv-schedule-day-$i'),
  );

  final ScrollController _rowsController = ScrollController();

  /// Everything shown about each card, by its item url. Kept across
  /// rebuilds so the backdrop can still describe a show from the day
  /// before a switch while it fades over.
  final Map<String, _ScheduleShow> _shows = {};

  /// The first show on the page, for the backdrop before anything has
  /// focus and after a tab or day switch.
  MediaItem? _firstItem;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _today = DateTime(now.year, now.month, now.day);
    _selectedDay = _today;
  }

  @override
  void dispose() {
    _focused.dispose();
    _focusedRow.dispose();
    for (final n in [..._tabNodes, ..._dayNodes]) {
      n.dispose();
    }
    _rowsController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ScheduleCubit>().state;
    final days = [for (var i = 0; i < 7; i++) _today.add(Duration(days: i))];
    final showDays = _tab != 1; // anime + my-list use the day picker
    final loading = _tab == 1 ? state.loadingSoon : state.loadingAiring;
    final rows = loading
        ? const <_ScheduleRow>[]
        : _tab == 1
        ? _movieRows(state.comingSoon)
        : _airingRows(
            _tab == 2 ? state.myListByDay : state.airingByDay,
            days,
            state,
          );
    final firstCardRow = rows.indexWhere((r) => r.items.isNotEmpty);
    _firstItem = firstCardRow < 0 ? null : rows[firstCardRow].items.first;
    final dayCounts = {
      for (final d in days)
        d:
            ((_tab == 2 ? state.myListByDay : state.airingByDay)[d] ??
                    const <AiringEntry>[])
                .length,
    };

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: TvBackdropStage(
        focused: _focused,
        fallback: _firstItem,
        active: true,
        metaOf: (item) => Future.value(
          TvBackdropMeta(description: _shows[item.url]?.synopsis),
        ),
        infoBuilder: _info,
        header: _ScheduleTabs(
          labels: [l10n.anime, l10n.moviesTV, l10n.myList],
          selected: _tab,
          nodes: _tabNodes,
          autofocus: !loading && firstCardRow < 0 && !showDays,
          onSelect: _selectTab,
          onDown: showDays && !loading ? () => _focusDayPill(days) : null,
        ),
        band: showDays
            ? _DayPills(
                days: days,
                selectedDay: _selectedDay,
                counts: dayCounts,
                nodes: _dayNodes,
                shown: _focusedRow,
                autofocus: !loading && firstCardRow < 0,
                onSelect: _selectDay,
                onFocused: () => _focusedRow.value = 0,
                onUp: () => _tabNodes[_tab].requestFocus(),
              )
            : null,
        rows: _rowsView(rows, firstCardRow, showDays, days, loading),
      ),
    );
  }

  /// The rows, with Up from the first row of cards bridged to the day pills
  /// (or to the tabs on Movies & TV). Left is left to the shell, which
  /// opens the dock from the first card as on every TV page.
  ///
  /// The wrapping focus node is there from the first frame, ahead of the
  /// tabs and pills, so the shell's "first focusable on the page" (entering
  /// from the dock) is the first card rather than a tab.
  Widget _rowsView(
    List<_ScheduleRow> rows,
    int firstCardRow,
    bool showDays,
    List<DateTime> days,
    bool loading,
  ) {
    final l10n = context.l10n;
    final Widget content;
    if (loading) {
      content = Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 48),
          child: CircularProgressIndicator(color: AppColors.accent),
        ),
      );
    } else if (firstCardRow < 0 && !showDays) {
      content = Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.only(left: 12, top: 24),
          child: Text(
            l10n.couldnTLoadComingSoonPullToRefresh,
            style: AppText.caption,
          ),
        ),
      );
    } else {
      content = _rowsScroll(rows, firstCardRow, showDays);
    }
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is KeyUpEvent ||
            event.logicalKey != LogicalKeyboardKey.arrowUp ||
            firstCardRow < 0 ||
            _focusedRow.value != firstCardRow) {
          return KeyEventResult.ignored;
        }
        if (_rowsController.hasClients && _rowsController.offset > 0) {
          _rowsController.animateTo(
            0,
            duration: _kRowGlideTime,
            curve: _kRowGlide,
          );
        }
        if (showDays) {
          _focusDayPill(days);
        } else {
          _focusedRow.value = 0;
          _tabNodes[_tab].requestFocus();
        }
        return KeyEventResult.handled;
      },
      child: content,
    );
  }

  /// The scrolling day rows.
  Widget _rowsScroll(List<_ScheduleRow> rows, int firstCardRow, bool showDays) {
    return CustomScrollView(
      controller: _rowsController,
      clipBehavior: Clip.none,
      // About a screen of rows stays built above and below, so Up / Down
      // always finds the next row ready.
      scrollCacheExtent: const ScrollCacheExtent.viewport(1),
      slivers: [
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, i) => KeyedSubtree(
              key: ValueKey('tv-schedule-row-$_tab-${rows[i].id}'),
              child: _row(rows[i], i, firstCardRow, showDays),
            ),
            childCount: rows.length,
          ),
        ),
        // Room under the last row so it can pin to the top like the others.
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.sizeOf(context).height * 0.36),
        ),
      ],
    );
  }

  /// One Home row of [row]'s shows, or the empty message for the picked day.
  Widget _row(_ScheduleRow row, int index, int firstCardRow, bool showDays) {
    final pillsAbove = index == 0 && showDays;
    if (row.items.isEmpty) {
      return SizedBox(
        height: _kEmptyRowHeight,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Text(row.emptyMessage ?? '', style: AppText.caption),
          ),
        ),
      );
    }
    return TvRail(
      section: HomeSection(title: row.title, items: row.items),
      // Straight to the show page, like My List; Search only without an id.
      onTap: (item) {
        final show = _shows[item.url];
        openCanonical(
          context,
          kind: show?.canonical?.kind ?? ZKind.anime,
          id: show?.canonical?.id,
          title: show?.title ?? item.title,
          coverUrl: item.cover,
        );
      },
      showTitle: !pillsAbove,
      plainPosters: true,
      firstAutofocus: index == firstCardRow,
      focusScrollAlignment: 0,
      focusScrollCurve: _kRowGlide,
      focusScrollDuration: _kRowGlideTime,
      focusScrollEdgeMargin: _kRowEdge,
      onFocusItem: (item) {
        _focused.value = item;
        _focusedRow.value = index;
      },
      badgeOf: (item) {
        final show = _shows[item.url];
        return show == null ? null : _CardBadge(show: show);
      },
      dimmedOf: (item) => _shows[item.url]?.aired ?? false,
    );
  }

  /// The backdrop's info block for [item]: logo or title, the episode /
  /// air time line, the countdown and My List marks, and two lines of
  /// synopsis so the copy never reaches the rows.
  Widget _info(MediaItem item, String? logoUrl) {
    final show = _shows[item.url];
    final meta = TvBackdropMeta(description: show?.synopsis);
    return TvBackdropInfo(
      item: item,
      logoUrl: logoUrl,
      meta: Future.value(meta),
      initialMeta: meta,
      metaLine: show?.metaLine,
      extra: show == null ? null : _InfoMarks(show: show),
      maxSynopsisLines: 2,
    );
  }

  /// Switches tab, keeping the old behaviour, and starts the new rows from
  /// the top.
  void _selectTab(int tab) {
    if (tab == _tab) return;
    setState(() => _tab = tab);
    _restartRows();
  }

  /// Picks [day], as the old day chips did, and starts the rows from it.
  void _selectDay(DateTime day) {
    if (day == _selectedDay) return;
    setState(() => _selectedDay = day);
    _restartRows();
  }

  /// Scrolls the rows back to the top and points the backdrop at the new
  /// first show once the rows have been rebuilt.
  void _restartRows() {
    _focusedRow.value = 0;
    if (_rowsController.hasClients) _rowsController.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _firstItem != null) _focused.value = _firstItem;
    });
  }

  /// One row per day from the picked day to the end of the week. The
  /// picked day always has a row (with a message when it is empty); later
  /// days only when something airs.
  List<_ScheduleRow> _airingRows(
    Map<DateTime, List<AiringEntry>> byDay,
    List<DateTime> days,
    ScheduleState state,
  ) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toString();
    final now = DateTime.now();
    final start = days.indexOf(_selectedDay).clamp(0, days.length - 1);
    final rows = <_ScheduleRow>[];
    for (var i = start; i < days.length; i++) {
      final day = days[i];
      final entries = [...?byDay[day]]
        ..sort((a, b) => a.airsAtLocal.compareTo(b.airsAtLocal));
      // Still to air first, then what already aired (dimmed).
      final ordered = [
        ...entries.where((e) => !e.airsAtLocal.isBefore(now)),
        ...entries.where((e) => e.airsAtLocal.isBefore(now)),
      ];
      if (ordered.isEmpty && i != start) continue;
      final items = [
        for (final e in ordered)
          _remember(_airingShow(e, l10n, locale, now, state)),
      ];
      rows.add(
        _ScheduleRow(
          id: '${day.millisecondsSinceEpoch}',
          title: _dayTitle(day, l10n, locale),
          items: items,
          emptyMessage: _tab == 2
              ? l10n.noneOfFollowedAirOnThisDay
              : l10n.nothingAiringOnThisDay,
        ),
      );
    }
    return rows;
  }

  /// Movies & TV: one row per release date, soonest first, undated titles
  /// last under "Later".
  List<_ScheduleRow> _movieRows(List<ComingSoonEntry> entries) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toString();
    final byDay = <DateTime?, List<ComingSoonEntry>>{};
    for (final e in entries) {
      final d = e.releaseDate;
      final key = d == null ? null : DateTime(d.year, d.month, d.day);
      (byDay[key] ??= []).add(e);
    }
    final keys = byDay.keys.whereType<DateTime>().toList()..sort();
    return [
      for (final key in [...keys, if (byDay.containsKey(null)) null])
        _ScheduleRow(
          id: key == null ? 'later' : '${key.millisecondsSinceEpoch}',
          title: key == null ? l10n.later : _dayTitle(key, l10n, locale),
          items: [
            for (final e in byDay[key]!) _remember(_movieShow(e, l10n, locale)),
          ],
        ),
    ];
  }

  /// Stores [show] for its card's badge and the backdrop; returns its item.
  MediaItem _remember(_ScheduleShow show) {
    _shows[show.item.url] = show;
    return show.item;
  }

  /// Focuses the day pill for [_selectedDay]. The pills only take focus
  /// while the first row is in use, so when a later row was, they are shown
  /// first and focused on the next frame.
  void _focusDayPill(List<DateTime> days) {
    final node = _dayNodes[days.indexOf(_selectedDay)];
    if (_focusedRow.value == 0) {
      node.requestFocus();
      return;
    }
    _focusedRow.value = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) node.requestFocus();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Calendar days from today to [day], counted in UTC so a daylight-saving
  /// change never makes tomorrow 23 hours (zero days) away.
  int _daysFromToday(DateTime day) => DateTime.utc(
    day.year,
    day.month,
    day.day,
  ).difference(DateTime.utc(_today.year, _today.month, _today.day)).inDays;

  /// Row title for [day]: "Today", "Tomorrow · Saturday", else "Sunday 6"
  /// (with the month when it is not this month).
  String _dayTitle(DateTime day, AppLocalizations l10n, String locale) {
    final diff = _daysFromToday(day);
    if (diff == 0) return l10n.relativeToday;
    if (diff == 1) {
      return '${l10n.relativeTomorrow} · ${DateFormat.EEEE(locale).format(day)}';
    }
    if (day.month == _today.month && day.year == _today.year) {
      return '${DateFormat.EEEE(locale).format(day)} ${day.day}';
    }
    return DateFormat.MMMEd(locale).format(day);
  }

  /// The card, badge and backdrop copy for one anime airing.
  _ScheduleShow _airingShow(
    AiringEntry e,
    AppLocalizations l10n,
    String locale,
    DateTime now,
    ScheduleState state,
  ) {
    final time = _fmtTime(e.airsAtLocal, locale);
    final day = DateTime(
      e.airsAtLocal.year,
      e.airsAtLocal.month,
      e.airsAtLocal.day,
    );
    final diff = e.airsAtLocal.difference(now);
    final c = e.malId == null
        ? null
        : ZCanonical(ZKind.anime, 'mal:${e.malId}');
    return _ScheduleShow(
      item: MediaItem(
        id: e.malId == null ? 'schedule:${e.title}' : 'mal:${e.malId}',
        title: e.title,
        // One url per show AND episode, so the backdrop follows a show that
        // airs on two days to the right episode.
        url: c == null
            ? 'schedule://anime/${Uri.encodeComponent(e.title)}/ep/${e.episode}'
            : ZmodeIds.episodeUrl(c, e.episode),
        type: ProviderType.anime,
        sourceId: ZmodeIds.sourceId,
        cover: e.coverUrl,
        banner: e.bannerUrl,
        malId: e.malId,
      ),
      title: e.title,
      badge: '$time · ${l10n.episodeNumberShort(e.episode)}',
      hot: !diff.isNegative && diff.inMinutes < 60,
      aired: diff.isNegative,
      metaLine: [
        l10n.episodeLabel(e.episode),
        '${_shortDay(day, l10n, locale)} $time',
        if (e.format.isNotEmpty) e.format,
      ].join('  •  '),
      countdown: _countdown(l10n, e.airsAtLocal, now),

      followed: _tab == 2 || state.followed.matches(e),
      synopsis: e.synopsis,
      canonical: c,
    );
  }

  /// The card, badge and backdrop copy for one movie or TV release.
  _ScheduleShow _movieShow(
    ComingSoonEntry e,
    AppLocalizations l10n,
    String locale,
  ) {
    final kind = e.isTv ? l10n.series : l10n.movie;
    final c = ZCanonical(e.isTv ? ZKind.tv : ZKind.movie, 'tmdb:${e.tmdbId}');
    final date = e.releaseDate;
    return _ScheduleShow(
      item: MediaItem(
        id: 'tmdb:${e.tmdbId}',
        title: e.title,
        url:
            '${ZmodeIds.showUrl(c)}/on/${date?.millisecondsSinceEpoch ?? 0}'
            '/${e.episodeLabel ?? ''}',
        type: ProviderType.movie,
        sourceId: ZmodeIds.sourceId,
        cover: e.posterUrl,
        banner: e.backdropUrl,
        tmdbId: e.tmdbId,
        tmdbIsTv: e.isTv,
      ),
      title: e.title,
      badge: e.episodeLabel ?? kind,
      hot: false,
      aired: false,
      metaLine: [
        kind,
        ?e.episodeLabel,
        if (date != null) _monthDay(date, locale),
      ].join('  •  '),
      countdown: null,
      followed: false,
      synopsis: e.synopsis,
      canonical: c,
    );
  }

  /// "Today", "Tomorrow" or a short weekday and date, for the meta line.
  String _shortDay(DateTime day, AppLocalizations l10n, String locale) {
    final diff = _daysFromToday(day);
    if (diff == 0) return l10n.relativeToday;
    if (diff == 1) return l10n.relativeTomorrow;
    return '${DateFormat('EEE', locale).format(day)} ${day.day}';
  }
}

/// Height of the picked day's row when nothing airs: the card height plus
/// the focus headroom of a TV Home row, so the rows below stay in place.
const double _kEmptyRowHeight = 176;

/// One row of the page.
class _ScheduleRow {
  /// Creates a row.
  const _ScheduleRow({
    required this.id,
    required this.title,
    required this.items,
    this.emptyMessage,
  });

  /// Stable id within a tab, so a row keeps its own scroll state.
  final String id;

  /// Row title, drawn in the title band above the cards.
  final String title;

  /// The row's cards.
  final List<MediaItem> items;

  /// Shown instead of cards when [items] is empty.
  final String? emptyMessage;
}

/// What a card and the backdrop show for one scheduled episode or release.
class _ScheduleShow {
  /// Creates the copy for one card.
  const _ScheduleShow({
    required this.item,
    required this.title,
    required this.badge,
    required this.hot,
    required this.aired,
    required this.metaLine,
    required this.countdown,
    required this.followed,
    required this.synopsis,
    required this.canonical,
  });

  /// The card's item (poster, wide art, logo lookup).
  final MediaItem item;

  /// The title OK searches for, as before.
  final String title;

  /// Card corner label: air time and episode ("4:30 PM · E1122").
  final String badge;

  /// Airs within the hour: the badge turns accent red.
  final bool hot;

  /// Already aired: the card is dimmed and the badge greyed.
  final bool aired;

  /// The backdrop's meta line ("Episode 1122  •  Today 4:30 PM  •  TV").
  final String metaLine;

  /// "Soon", "in 3h", "Aired" next to the meta line; null for none.
  final String? countdown;

  /// The show is in My List.
  final bool followed;

  /// Plain-text synopsis, or null.
  final String? synopsis;

  /// The title's AniList/TMDB id, which OK opens the show page with; null
  /// for the few airings without one (OK searches for the title then).
  final ZCanonical? canonical;
}

/// The air time and episode on a card's top-left corner.
class _CardBadge extends StatelessWidget {
  /// Creates the badge for [show].
  const _CardBadge({required this.show});

  /// The show the card belongs to.
  final _ScheduleShow show;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: show.hot ? AppColors.accent : Colors.black54,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        show.badge,
        maxLines: 1,
        style: AppText.caption.copyWith(
          color: show.aired ? AppColors.textSecondary : Colors.white,
          fontWeight: FontWeight.w800,
          fontSize: 10.5,
          height: 1.1,
        ),
      ),
    );
  }
}

/// The countdown pill and "My List" mark under the backdrop's meta line.
class _InfoMarks extends StatelessWidget {
  /// Creates the marks for [show].
  const _InfoMarks({required this.show});

  /// The focused show.
  final _ScheduleShow show;

  @override
  Widget build(BuildContext context) {
    final countdown = show.countdown;
    if (countdown == null && !show.followed) return const SizedBox.shrink();
    return Row(
      children: [
        if (countdown != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: show.aired
                  ? Colors.white.withValues(alpha: 0.12)
                  : AppColors.accent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.schedule_rounded,
                  size: 13,
                  color: Colors.white,
                ),
                const SizedBox(width: 6),
                Text(
                  countdown,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    height: 1.1,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        if (show.followed) ...[
          const SizedBox(width: 10),
          const Icon(Icons.bookmark_rounded, size: 14, color: Colors.white),
          const SizedBox(width: 6),
          Text(
            context.l10n.myList,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              height: 1.1,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }
}

/// The Anime / Movies & TV / My List tabs, top-right on a dark glass strip
/// in the same style as the TV Home catalogue tabs.
class _ScheduleTabs extends StatelessWidget {
  /// Creates the tabs strip.
  const _ScheduleTabs({
    required this.labels,
    required this.selected,
    required this.nodes,
    required this.autofocus,
    required this.onSelect,
    required this.onDown,
  });

  /// One label per tab.
  final List<String> labels;

  /// Index of the open tab.
  final int selected;

  /// One focus node per tab.
  final List<FocusNode> nodes;

  /// Focus the open tab on arrival (when there is no card to focus).
  final bool autofocus;

  /// Opens a tab.
  final ValueChanged<int> onSelect;

  /// Down from a tab; null leaves Down to the D-pad's own search.
  final VoidCallback? onDown;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.only(top: 14, left: 12, right: 28),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (node, event) {
            final down = onDown;
            if (down == null ||
                event is KeyUpEvent ||
                event.logicalKey != LogicalKeyboardKey.arrowDown) {
              return KeyEventResult.ignored;
            }
            down();
            return KeyEventResult.handled;
          },
          child: SizedBox(
            height: 40,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < labels.length; i++)
                        TvFocusable(
                          focusNode: nodes[i],
                          autofocus: autofocus && i == selected,
                          onTap: () => onSelect(i),
                          waitForKeyUp: true,
                          variant: TvFocusVariant.float,
                          scale: 1.04,
                          borderRadius: 18,
                          semanticLabel: labels[i],
                          builder: (focused) => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: i == selected || focused
                                  ? Colors.white
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Text(
                              labels[i],
                              style: TextStyle(
                                color: i == selected || focused
                                    ? Colors.black
                                    : Colors.white.withValues(alpha: 0.78),
                                fontSize: 13,
                                fontWeight: i == selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The week's day pills, drawn in the first row's title band. They show
/// (and take focus) only while the first row is the one in use, so a later
/// row's title never sits under them.
class _DayPills extends StatelessWidget {
  /// Creates the pills.
  const _DayPills({
    required this.days,
    required this.selectedDay,
    required this.counts,
    required this.nodes,
    required this.shown,
    required this.autofocus,
    required this.onSelect,
    required this.onFocused,
    required this.onUp,
  });

  /// The seven days, today first.
  final List<DateTime> days;

  /// The picked day.
  final DateTime selectedDay;

  /// Episodes per day; the picked pill shows its count.
  final Map<DateTime, int> counts;

  /// One focus node per pill.
  final List<FocusNode> nodes;

  /// Index of the row in use; the pills show while it is 0.
  final ValueListenable<int> shown;

  /// Focus the picked pill on arrival (when there is no card to focus).
  final bool autofocus;

  /// Picks a day.
  final ValueChanged<DateTime> onSelect;

  /// A pill took focus.
  final VoidCallback onFocused;

  /// Up from a pill.
  final VoidCallback onUp;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toString();
    final pills = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (has) {
        if (has) onFocused();
      },
      onKeyEvent: (node, event) {
        if (event is KeyUpEvent ||
            event.logicalKey != LogicalKeyboardKey.arrowUp) {
          return KeyEventResult.ignored;
        }
        onUp();
        return KeyEventResult.handled;
      },
      child: Padding(
        padding: const EdgeInsets.only(left: 12, top: 8, right: 28),
        child: Align(
          alignment: Alignment.topLeft,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.topLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < days.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  TvGlassPill(
                    label: i == 0
                        ? l10n.relativeToday
                        : '${DateFormat('EEE', locale).format(days[i])} ${days[i].day}',
                    focusNode: nodes[i],
                    autofocus: autofocus && days[i] == selectedDay,
                    selected: days[i] == selectedDay,
                    badge: days[i] == selectedDay ? counts[days[i]] : null,
                    height: 26,
                    fontSize: 12,
                    horizontalPadding: 10,
                    onTap: () => onSelect(days[i]),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return ValueListenableBuilder<int>(
      valueListenable: shown,
      child: pills,
      builder: (context, row, child) => ExcludeFocus(
        excluding: row != 0,
        child: AnimatedOpacity(
          opacity: row == 0 ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: child,
        ),
      ),
    );
  }
}
