import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/di/injector.dart';
import '../../../l10n/l10n.dart';
import '../../../core/models/provider_info.dart';
import '../../../core/repository/source_repository.dart';
import '../../../core/stremio/stremio_ref.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/tv/tv_focusable.dart';
import '../../../core/tv/tv_text_field.dart';
import '../../../core/ui/source_switcher.dart';
import '../../search/search_target.dart';
import 'tv_glass_pill.dart';
import 'tv_search_tint.dart';

/// What kind of card a [TvSourceEntry] is, for the page's filter chips.
enum TvSourceKind {
  /// A catalogue provider (AniList, TMDB...): searched on its own.
  metadata,

  /// A source that serves anime.
  anime,

  /// A source that serves movies and TV shows (Stremio included).
  movies,
}

/// One card on the TV Sources page.
@immutable
class TvSourceEntry {
  /// Card for [id] (a [SearchTarget.id]) named [name].
  const TvSourceEntry({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.kind,
  });

  /// The [SearchTarget.id] this card stands for.
  final String id;

  /// Name on the card.
  final String name;

  /// Small line under the name (language, or what the provider does).
  final String subtitle;

  /// Which filter chip the card falls under.
  final TvSourceKind kind;

  /// Catalogue providers search on their own, so picking one turns every
  /// other card off (and picking a source turns the provider off).
  bool get exclusive => kind == TvSourceKind.metadata;
}

/// Builds the Sources page cards from the search [targets] (the all-sources
/// target is left out: turning several sources on is how that is picked).
List<TvSourceEntry> tvSourceEntries(
  BuildContext context,
  List<SearchTarget> targets,
  String Function(SearchTarget) nameOf,
) {
  final l10n = context.l10n;
  final repo = sl.isRegistered<SourceRepository>()
      ? sl<SourceRepository>()
      : null;
  return [
    for (final t in targets)
      if (t.isMetadata)
        TvSourceEntry(
          id: t.id,
          name: nameOf(t),
          subtitle: l10n.infoAndSearch,
          kind: TvSourceKind.metadata,
        )
      else if (t.sourceId case final id?)
        _sourceEntry(t, id, nameOf(t), repo, l10n.moviesTV),
  ];
}

/// Card for one installed source; the language (when the source reports
/// one) and its kind make the small line.
TvSourceEntry _sourceEntry(
  SearchTarget target,
  String id,
  String name,
  SourceRepository? repo,
  String moviesLabel,
) {
  final movies = id == stremioSourceId || _isMovieSource(id);
  final lang = _languageName(repo?.languageFor(id));
  final parts = [?lang, if (movies) moviesLabel];
  return TvSourceEntry(
    id: target.id,
    name: name,
    subtitle: parts.join(' · '),
    kind: movies ? TvSourceKind.movies : TvSourceKind.anime,
  );
}

/// True when the source says it serves movies and TV rather than anime.
bool _isMovieSource(String id) {
  try {
    return sourceTypeOf(id) == ProviderType.movie;
  } catch (_) {
    // Source managers not registered (tests): treat as anime.
    return false;
  }
}

/// Full name for a common language code, else the code in capitals.
String? _languageName(String? code) {
  if (code == null || code.isEmpty) return null;
  const names = {
    'en': 'English',
    'ja': 'Japanese',
    'es': 'Español',
    'es-419': 'Español (LatAm)',
    'pt': 'Português',
    'pt-br': 'Português (BR)',
    'fr': 'Français',
    'de': 'Deutsch',
    'it': 'Italiano',
    'ar': 'العربية',
    'id': 'Indonesia',
    'tr': 'Türkçe',
    'ru': 'Русский',
    'hi': 'हिन्दी',
    'zh': '中文',
    'ko': '한국어',
    'vi': 'Tiếng Việt',
    'th': 'ไทย',
    'all': 'Multi',
  };
  return names[code.toLowerCase()] ?? code.toUpperCase();
}

/// Opens the full-screen TV Sources page with [initialOn] turned on and
/// returns the ids turned on when the user leaves it (Done or Back), or null
/// when nothing changed.
Future<Set<String>?> showTvSourcesPage(
  BuildContext context, {
  required List<TvSourceEntry> entries,
  required Set<String> initialOn,
}) {
  return Navigator.of(context, rootNavigator: true).push<Set<String>>(
    PageRouteBuilder<Set<String>>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 160),
      reverseTransitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (_, _, _) =>
          _TvSourcesPage(entries: entries, initialOn: initialOn),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

/// Filter chips across the top of the page.
enum _SourcesFilter { all, on, anime, movies }

/// The Sources page: a find box, filter chips and a lazy four-column card
/// grid split into "Turned on" and "More sources".
class _TvSourcesPage extends StatefulWidget {
  /// Page over [entries], starting with [initialOn] on.
  const _TvSourcesPage({required this.entries, required this.initialOn});

  /// Every card the page can show.
  final List<TvSourceEntry> entries;

  /// Ids on when the page opened.
  final Set<String> initialOn;

  @override
  State<_TvSourcesPage> createState() => _TvSourcesPageState();
}

/// State for [_TvSourcesPage]: the on set, the filter and the find text.
class _TvSourcesPageState extends State<_TvSourcesPage> {
  late final Set<String> _on = {...widget.initialOn};
  final _find = TextEditingController();
  _SourcesFilter _filter = _SourcesFilter.all;

  /// Cards split into the two groups. Worked out when the page opens and
  /// when the filter or find text changes, NOT on every toggle, so a card
  /// never jumps out from under the D-pad focus.
  late List<TvSourceEntry> _onGroup;
  late List<TvSourceEntry> _moreGroup;

  @override
  void initState() {
    super.initState();
    _regroup();
  }

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  /// Rebuilds [_onGroup] and [_moreGroup] from the filter and find text.
  void _regroup() {
    final q = _find.text.trim().toLowerCase();
    final shown = widget.entries.where((e) {
      if (q.isNotEmpty && !e.name.toLowerCase().contains(q)) return false;
      return switch (_filter) {
        _SourcesFilter.all => true,
        _SourcesFilter.on => _on.contains(e.id),
        _SourcesFilter.anime => e.kind == TvSourceKind.anime,
        _SourcesFilter.movies => e.kind == TvSourceKind.movies,
      };
    });
    _onGroup = [
      for (final e in shown)
        if (_on.contains(e.id)) e,
    ];
    _moreGroup = [
      for (final e in shown)
        if (!_on.contains(e.id)) e,
    ];
  }

  /// Turns [entry] on or off, keeping catalogue providers on their own.
  void _toggle(TvSourceEntry entry) {
    setState(() {
      if (_on.contains(entry.id)) {
        _on.remove(entry.id);
      } else if (entry.exclusive) {
        _on
          ..clear()
          ..add(entry.id);
      } else {
        final providers = {
          for (final e in widget.entries)
            if (e.exclusive) e.id,
        };
        _on
          ..removeAll(providers)
          ..add(entry.id);
      }
    });
  }

  /// Shows [filter]'s cards.
  void _setFilter(_SourcesFilter filter) {
    if (filter == _filter) return;
    setState(() {
      _filter = filter;
      _regroup();
    });
  }

  /// Leaves the page, handing back the on set (null when unchanged).
  void _finish() {
    final same =
        _on.length == widget.initialOn.length &&
        _on.containsAll(widget.initialOn);
    Navigator.of(context).pop(same ? null : {..._on});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final total = widget.entries.length;
    return PopScope(
      canPop: false,
      // Back keeps what was turned on, like Done: toggles apply as made.
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _finish();
      },
      child: Scaffold(
        // The tint below paints the page colour; no second full-screen fill.
        backgroundColor: Colors.transparent,
        body: Stack(
          fit: StackFit.expand,
          children: [
            const TvSearchBackdropTint(blurred: true),
            FocusScope(
              autofocus: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(56, 30, 56, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.sources,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 34,
                                  height: 1.1,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                l10n.sourcesOnCount(_on.length, total),
                                style: const TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TvGlassPill(
                          key: const ValueKey('tv-sources-all-off'),
                          label: l10n.turnAllOff,
                          onTap: () => setState(_on.clear),
                        ),
                        const SizedBox(width: 10),
                        TvGlassPill(
                          key: const ValueKey('tv-sources-done'),
                          label: l10n.done,
                          selected: true,
                          onTap: _finish,
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        SizedBox(width: 320, child: _findBox(context)),
                        const SizedBox(width: 12),
                        for (final (filter, label) in [
                          (_SourcesFilter.all, l10n.all),
                          (_SourcesFilter.on, l10n.turnedOn),
                          (_SourcesFilter.anime, l10n.anime),
                          (_SourcesFilter.movies, l10n.moviesTV),
                        ]) ...[
                          TvGlassPill(
                            key: ValueKey('tv-sources-filter-${filter.name}'),
                            label: label,
                            selected: filter == _filter,
                            onTap: () => _setFilter(filter),
                          ),
                          const SizedBox(width: 8),
                        ],
                      ],
                    ),
                    const SizedBox(height: 14),
                    Expanded(child: _grid(context)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// "Find a source" box; OK opens the TV keyboard and the phone remote's
  /// keyboard can type into it too.
  Widget _findBox(BuildContext context) {
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(20),
      borderSide: BorderSide(color: color, width: width),
    );
    return SizedBox(
      height: 40,
      child: TvTextField(
        key: const ValueKey('tv-sources-find'),
        controller: _find,
        textInputAction: TextInputAction.search,
        style: const TextStyle(color: Colors.white, fontSize: 15),
        cursorColor: AppColors.accent,
        inputFormatters: [LengthLimitingTextInputFormatter(40)],
        onChanged: (_) => setState(_regroup),
        decoration: InputDecoration(
          hintText: context.l10n.findASource,
          hintStyle: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: 15,
          ),
          prefixIcon: const Icon(
            Icons.search_rounded,
            size: 18,
            color: AppColors.textSecondary,
          ),
          isDense: true,
          filled: true,
          fillColor: Colors.white.withValues(alpha: 0.09),
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          border: border(Colors.white.withValues(alpha: 0.07), 1),
          enabledBorder: border(Colors.white.withValues(alpha: 0.07), 1),
          focusedBorder: border(Colors.white, 2),
        ),
      ),
    );
  }

  /// The two card groups, built lazily so a long source list stays cheap.
  Widget _grid(BuildContext context) {
    final l10n = context.l10n;
    const delegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 4,
      mainAxisExtent: 84,
      crossAxisSpacing: 14,
      mainAxisSpacing: 14,
    );
    Widget header(String text) => SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 10),
        child: Text(
          text,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 14),
        ),
      ),
    );
    SliverGrid group(List<TvSourceEntry> items, bool autofocusFirst) =>
        SliverGrid.builder(
          gridDelegate: delegate,
          itemCount: items.length,
          itemBuilder: (context, i) => _SourceCard(
            key: ValueKey('tv-source-${items[i].id}'),
            entry: items[i],
            on: _on.contains(items[i].id),
            autofocus: autofocusFirst && i == 0,
            onTap: () => _toggle(items[i]),
          ),
        );
    return CustomScrollView(
      clipBehavior: Clip.none,
      slivers: [
        if (_onGroup.isNotEmpty) ...[
          header('${l10n.turnedOn} · ${_onGroup.length}'),
          group(_onGroup, true),
        ],
        if (_moreGroup.isNotEmpty) ...[
          header('${l10n.moreSources} · ${_moreGroup.length}'),
          group(_moreGroup, _onGroup.isEmpty),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    );
  }
}

/// One rounded source card: letter tile, name, small line and an on tick.
/// Focused cards turn white with black text; off cards are dimmed.
class _SourceCard extends StatelessWidget {
  /// Card for [entry]; [on] draws the tick.
  const _SourceCard({
    super.key,
    required this.entry,
    required this.on,
    required this.autofocus,
    required this.onTap,
  });

  /// Source shown.
  final TvSourceEntry entry;

  /// Whether the source is turned on.
  final bool on;

  /// Whether this card takes focus when the page opens.
  final bool autofocus;

  /// Toggles the source.
  final VoidCallback onTap;

  /// Tile colour picked from the name, so each source keeps its own.
  static const _tileColors = [
    Color(0xFF1E6FB8),
    Color(0xFF8E2F2F),
    Color(0xFF2E6B46),
    Color(0xFF5B3F8C),
    Color(0xFF8A6A1F),
    Color(0xFF2B6670),
    Color(0xFF7A2E55),
    Color(0xFF3B4A86),
  ];

  @override
  Widget build(BuildContext context) {
    final tile = _tileColors[entry.name.hashCode.abs() % _tileColors.length];
    final letter = entry.name.isEmpty
        ? '?'
        : entry.name.characters.first.toUpperCase();
    return TvFocusable(
      autofocus: autofocus,
      waitForKeyUp: true,
      requireKeyDown: true,
      scale: 1.04,
      variant: TvFocusVariant.none,
      borderRadius: 16,
      semanticLabel: entry.name,
      onTap: onTap,
      builder: (focused) {
        final dim = !on && !focused;
        final fg = focused ? Colors.black : Colors.white;
        final sub = focused ? Colors.black54 : AppColors.textSecondary;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: focused
                ? Colors.white
                : Colors.white.withValues(alpha: on ? 0.10 : 0.05),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: focused
                  ? Colors.white
                  : Colors.white.withValues(alpha: on ? 0.16 : 0.07),
            ),
          ),
          child: Row(
            children: [
              Opacity(
                opacity: dim ? 0.6 : 1,
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tile,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    letter,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 19,
                      height: 1,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Opacity(
                  opacity: dim ? 0.6 : 1,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: fg,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (entry.subtitle.isNotEmpty)
                        Text(
                          entry.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: sub, fontSize: 12.5),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _Tick(on: on, focused: focused),
            ],
          ),
        );
      },
    );
  }
}

/// Round on/off mark in a card's corner: a white tick when on (black on a
/// focused card), an empty ring when off.
class _Tick extends StatelessWidget {
  /// Mark for [on], drawn for a [focused] card or a resting one.
  const _Tick({required this.on, required this.focused});

  /// Whether the source is on.
  final bool on;

  /// Whether the card has focus.
  final bool focused;

  @override
  Widget build(BuildContext context) {
    if (!on) {
      return Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: focused ? Colors.black38 : Colors.white38,
            width: 1.5,
          ),
        ),
      );
    }
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: focused ? Colors.black : Colors.white,
      ),
      child: Icon(
        Icons.check_rounded,
        size: 14,
        color: focused ? Colors.white : Colors.black,
      ),
    );
  }
}
