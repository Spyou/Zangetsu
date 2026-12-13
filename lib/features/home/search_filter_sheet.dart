part of 'search_screen.dart';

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
