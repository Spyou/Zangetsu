import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/zmode/metadata_filters.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../l10n/l10n.dart';
import '../home/tv_search/tv_glass_pill.dart';
import '../home/tv_search/tv_search_tint.dart';

/// Full-screen "Filters & Genres" page for TV.
///
/// Genres sit as a grid of colour tiles on the left; Sort by, Format,
/// Status, Season, Year and Minimum score are chip rows on the right, so
/// every option is one D-pad move away with no pop-up pickers. Back leaves
/// without applying; Show results returns the picked filters.
///
/// The page is opaque and tinted with the colours of the show last opened
/// from search, so the screen behind it is not painted at all (cheap on
/// low-end TVs) and no blur is used.
Future<MetaFilters?> showMetaFilterDialogTv(
  BuildContext context,
  ZKind kind,
  MetaFilters current, {
  bool showStatus = true,
}) {
  return Navigator.of(context, rootNavigator: true).push<MetaFilters>(
    PageRouteBuilder<MetaFilters>(
      transitionDuration: Duration(
        milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 180,
      ),
      reverseTransitionDuration: Duration(
        milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 140,
      ),
      pageBuilder: (_, _, _) =>
          _MetaFilterPageTv(kind: kind, initial: current, showStatus: showStatus),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

/// The Filters & Genres page; see [showMetaFilterDialogTv].
class _MetaFilterPageTv extends StatefulWidget {
  /// [kind] picks the genre list and which rows apply.
  const _MetaFilterPageTv({
    required this.kind,
    required this.initial,
    required this.showStatus,
  });

  /// Anime, movie or TV catalogue.
  final ZKind kind;

  /// Filters already applied when the page opens.
  final MetaFilters initial;

  /// Whether the Status row applies to this catalogue.
  final bool showStatus;

  @override
  State<_MetaFilterPageTv> createState() => _MetaFilterPageTvState();
}

/// Holds the filters being edited until Show results.
class _MetaFilterPageTvState extends State<_MetaFilterPageTv> {
  late MetaFilters _f = widget.initial;

  /// Genre names for this catalogue, computed once.
  late final List<String> _genres = metaGenresFor(
    widget.kind,
    adult: widget.initial.adult,
  );

  /// Years offered in the Year row, newest first.
  late final List<int> _years = [
    for (var y = DateTime.now().year; y > DateTime.now().year - 25; y--) y,
  ];

  bool get _isVideo => widget.kind == ZKind.movie || widget.kind == ZKind.tv;

  /// Filters switched on. Sort counts only when moved off its default.
  int get _count =>
      _f.genres.length +
      (_f.year != null ? 1 : 0) +
      (_f.season != null ? 1 : 0) +
      (_f.format != null ? 1 : 0) +
      (widget.showStatus && _f.status != null ? 1 : 0) +
      (_f.minScore != null ? 1 : 0) +
      (_f.sort != MetaSort.popularity ? 1 : 0);

  /// Formats this catalogue can filter by.
  List<MetaFormat> get _formats {
    if (_isVideo) return const [MetaFormat.tv, MetaFormat.movie];
    if (widget.kind == ZKind.anime) {
      return const [
        MetaFormat.tv,
        MetaFormat.movie,
        MetaFormat.ova,
        MetaFormat.special,
      ];
    }
    return const [];
  }

  /// Adds or removes [genre].
  void _toggleGenre(String genre) {
    final next = [..._f.genres];
    next.contains(genre) ? next.remove(genre) : next.add(genre);
    setState(() => _f = _f.copyWith(genres: next));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: Stack(
          fit: StackFit.expand,
          children: [
            const Positioned.fill(child: TvSearchBackdropTint()),
            FocusScope(
              autofocus: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(40, 28, 40, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _header(context),
                    const SizedBox(height: 20),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 11, child: _genreGrid(context)),
                          const SizedBox(width: 32),
                          Expanded(
                            flex: 10,
                            child: ListView(
                              key: const ValueKey('tv-meta-filter-dialog'),
                              clipBehavior: Clip.none,
                              padding: const EdgeInsets.only(bottom: 32),
                              children: _optionRows(context),
                            ),
                          ),
                        ],
                      ),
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

  /// Title, picked count, Reset and Show results.
  Widget _header(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${l10n.filters} & ${l10n.genres}',
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 32,
                  height: 1.1,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _count == 0 ? l10n.any : '$_count picked',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 15,
                  height: 1,
                ),
              ),
            ],
          ),
        ),
        if (_count > 0) ...[
          TvGlassPill(
            key: const ValueKey('tv-meta-filter-reset'),
            label: l10n.reset,
            height: 36,
            fontSize: 15,
            horizontalPadding: 16,
            onTap: () => setState(() => _f = MetaFilters(adult: _f.adult)),
          ),
          const SizedBox(width: 10),
        ],
        TvGlassPill(
          key: const ValueKey('tv-meta-filter-apply'),
          label: _count == 0 ? l10n.apply : '${l10n.apply} · $_count',
          height: 36,
          fontSize: 15,
          horizontalPadding: 16,
          onTap: () => Navigator.of(context).pop(_f),
        ),
      ],
    );
  }

  /// Genres as a lazy 4-column grid of colour tiles.
  Widget _genreGrid(BuildContext context) {
    final picked = _f.genres.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(
          picked == 0
              ? context.l10n.genres
              : '${context.l10n.genres} · $picked picked',
        ),
        Expanded(
          child: GridView.builder(
            key: const ValueKey('tv-meta-filter-genres'),
            clipBehavior: Clip.none,
            padding: const EdgeInsets.only(bottom: 32, top: 2),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisExtent: 62,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            itemCount: _genres.length,
            itemBuilder: (context, i) => _GenreTile(
              key: ValueKey('tv-genre-${_genres[i]}'),
              genre: _genres[i],
              colour: _tileColours[i % _tileColours.length],
              picked: _f.genres.contains(_genres[i]),
              autofocus: i == 0,
              onTap: () => _toggleGenre(_genres[i]),
            ),
          ),
        ),
      ],
    );
  }

  /// Sort, Format, Status, Season, Year and Minimum score chip rows.
  List<Widget> _optionRows(BuildContext context) {
    final l10n = context.l10n;
    return [
      _chipRow<MetaSort>(
        key: 'sort',
        title: l10n.sortBy,
        values: MetaSort.values,
        current: _f.sort,
        label: (v) => metaSortLabel(context, v),
        onPick: (v) => _f.copyWith(sort: v ?? MetaSort.popularity),
        clearable: false,
      ),
      if (_formats.isNotEmpty)
        _chipRow<MetaFormat>(
          key: 'format',
          title: l10n.format,
          values: _formats,
          current: _f.format,
          label: metaFormatLabel,
          onPick: (v) => v == null
              ? _f.copyWith(clearFormat: true)
              : _f.copyWith(format: v),
        ),
      if (widget.showStatus)
        _chipRow<MetaStatus>(
          key: 'status',
          title: l10n.status,
          values: MetaStatus.values,
          current: _f.status,
          label: metaStatusLabel,
          onPick: (v) => v == null
              ? _f.copyWith(clearStatus: true)
              : _f.copyWith(status: v),
        ),
      if (!_isVideo)
        _chipRow<MetaSeason>(
          key: 'season',
          title: l10n.season,
          values: MetaSeason.values,
          current: _f.season,
          label: metaSeasonLabel,
          onPick: (v) => v == null
              ? _f.copyWith(clearSeason: true)
              : _f.copyWith(season: v),
        ),
      _chipRow<int>(
        key: 'year',
        title: l10n.year,
        values: _years,
        current: _f.year,
        label: (y) => '$y',
        onPick: (v) =>
            v == null ? _f.copyWith(clearYear: true) : _f.copyWith(year: v),
        scrolls: true,
      ),
      _chipRow<int>(
        key: 'score',
        title: l10n.minimumScore,
        values: const [50, 60, 70, 80, 90],
        current: _f.minScore,
        label: (v) => '$v+',
        onPick: (v) => v == null
            ? _f.copyWith(clearScore: true)
            : _f.copyWith(minScore: v),
      ),
    ];
  }

  /// One titled row of chips. Picking the chip that is already on turns it
  /// off (back to Any), unless the row is not [clearable]. [scrolls] lays
  /// a long row (years) out lazily in one sideways line.
  Widget _chipRow<T>({
    required String key,
    required String title,
    required List<T> values,
    required T? current,
    required String Function(T) label,
    required MetaFilters Function(T? value) onPick,
    bool clearable = true,
    bool scrolls = false,
  }) {
    final l10n = context.l10n;
    final entries = <(T?, String)>[
      if (clearable) (null, l10n.any),
      for (final v in values) (v, label(v)),
    ];
    Widget chip((T?, String) e) {
      final (value, text) = e;
      final on = value == current;
      return TvGlassPill(
        key: ValueKey('tv-meta-filter-$key-$text'),
        label: text,
        icon: on ? Icons.check_rounded : null,
        selected: on,
        height: 32,
        fontSize: 13.5,
        onTap: () => setState(
          () => _f = onPick(on && clearable ? null : value),
        ),
      );
    }

    return Padding(
      key: ValueKey('tv-meta-filter-$key'),
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _sectionLabel(title),
          if (scrolls)
            SizedBox(
              height: 38,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                padding: const EdgeInsets.symmetric(vertical: 3),
                itemCount: entries.length,
                separatorBuilder: (_, _) => const SizedBox(width: 7),
                itemBuilder: (_, i) => chip(entries[i]),
              ),
            )
          else
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [for (final e in entries) chip(e)],
            ),
        ],
      ),
    );
  }

  /// Small grey heading above a section.
  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(
      text,
      style: const TextStyle(
        color: AppColors.textSecondary,
        fontSize: 14,
        height: 1,
      ),
    ),
  );
}

/// Base colours of the genre tiles, cycled through the grid.
const _tileColours = [
  Color(0xFF7A2F3A),
  Color(0xFF2F5A7A),
  Color(0xFF7A6A2F),
  Color(0xFF4A2F7A),
  Color(0xFF2F7A55),
  Color(0xFF5A2F2F),
  Color(0xFF2F4A5A),
  Color(0xFF7A2F6A),
];

/// One genre tile: a rounded colour gradient with the name at the bottom
/// left and a white tick when picked; solid white with black text while
/// focused.
class _GenreTile extends StatelessWidget {
  /// Builds the tile for [genre].
  const _GenreTile({
    super.key,
    required this.genre,
    required this.colour,
    required this.picked,
    required this.onTap,
    this.autofocus = false,
  });

  /// Genre name.
  final String genre;

  /// Base colour of the gradient.
  final Color colour;

  /// Whether the genre is switched on.
  final bool picked;

  /// Toggles the genre.
  final VoidCallback onTap;

  /// Whether the tile takes focus when the page opens.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      autofocus: autofocus,
      waitForKeyUp: true,
      requireKeyDown: true,
      scale: 1.05,
      variant: TvFocusVariant.none,
      borderRadius: 18,
      semanticLabel: genre,
      onTap: onTap,
      builder: (focused) => Container(
        padding: const EdgeInsets.fromLTRB(13, 0, 10, 11),
        alignment: Alignment.bottomLeft,
        decoration: BoxDecoration(
          color: focused ? Colors.white : null,
          gradient: focused
              ? null
              : LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    picked ? colour : colour.withValues(alpha: 0.6),
                    const Color(0x8C14141A),
                  ],
                ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: Colors.white.withValues(alpha: focused ? 1 : 0.07),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Text(
                genre,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: focused
                      ? Colors.black
                      : (picked ? Colors.white : const Color(0xFFD5D5DD)),
                  fontSize: 14.5,
                  height: 1,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (picked)
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: focused ? Colors.black : Colors.white,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.check_rounded,
                  size: 13,
                  color: focused ? Colors.white : Colors.black,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Label for a sort order.
String metaSortLabel(BuildContext c, MetaSort s) => switch (s) {
  MetaSort.popularity => c.l10n.sortPopularity,
  MetaSort.score => c.l10n.sortScore,
  MetaSort.trending => c.l10n.sortTrending,
  MetaSort.newest => c.l10n.sortNewest,
  MetaSort.title => c.l10n.sortTitle,
};

/// Label for an anime season.
String metaSeasonLabel(MetaSeason s) => switch (s) {
  MetaSeason.winter => 'Winter',
  MetaSeason.spring => 'Spring',
  MetaSeason.summer => 'Summer',
  MetaSeason.fall => 'Fall',
};

/// Label for a format.
String metaFormatLabel(MetaFormat f) => switch (f) {
  MetaFormat.tv => 'TV',
  MetaFormat.movie => 'Movie',
  MetaFormat.ova => 'OVA',
  MetaFormat.special => 'Special',
  MetaFormat.manga => 'Manga',
  MetaFormat.novel => 'Novel',
  MetaFormat.oneShot => 'One shot',
};

/// Label for a release status.
String metaStatusLabel(MetaStatus s) => switch (s) {
  MetaStatus.releasing => 'Airing',
  MetaStatus.finished => 'Finished',
  MetaStatus.notYetReleased => 'Upcoming',
  MetaStatus.cancelled => 'Cancelled',
};
