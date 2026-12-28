// Continue Watching rail: the phone's card, made D-pad focusable.
part of 'home_screen_tv.dart';

// ── Continue Watching Rail ──────────────────────────────────────────────────

/// A labelled row of D-pad-focusable Continue Watching cards, drawn with the
/// phone's own [ContinueCard] so both homes look the same. OK resumes the episode at its saved position. Mirrors the phone home's
/// Continue Watching row; fed by local [WatchHistory.recent] history.
class _TvContinueRail extends StatelessWidget {
  const _TvContinueRail({
    required this.history,
    required this.onResume,
    this.onLongPress,
    this.firstAutofocus = false,
    this.onFocusEntry,
    this.focusScrollAlignment = 0.5,
    this.focusScrollCurve = Curves.ease,
    this.focusScrollDuration = const Duration(milliseconds: 200),
    this.focusScrollEdgeMargin,
  });

  /// Slide the row only near its edges; see
  /// [TvFocusable.focusScrollEdgeMargin].
  final double? focusScrollEdgeMargin;

  /// Curve and duration of the scroll that follows focus; see
  /// [TvFocusable.focusScrollCurve].
  final Curve focusScrollCurve;

  /// See [focusScrollCurve].
  final Duration focusScrollDuration;

  final List<HistoryEntry> history;
  final void Function(HistoryEntry) onResume;
  final void Function(HistoryEntry)? onLongPress;
  final bool firstAutofocus;

  /// Called when one of the cards takes focus (drives the home backdrop).
  final void Function(HistoryEntry)? onFocusEntry;

  /// Where a focused card lands in its scroll views; see
  /// [TvRail.focusScrollAlignment].
  final double focusScrollAlignment;

  // Sized with the home's other rows (see [kTvHomeCardScale]).
  static const double _cardWidth = 300 * kTvHomeCardScale;

  @override
  Widget build(BuildContext context) {
    // 16:9 until a larger text size needs more room for the labels.
    final cardHeight = math.max(
      _cardWidth * 9 / 16,
      ContinueCard.minimumHeight(MediaQuery.textScalerOf(context)),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 12, right: 48),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  context.l10n.continueWatching,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.86),
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (onLongPress != null) ...[
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      context.l10n.holdOkForOptions,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.5),
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          // Snug headroom for the focused card's scale-up (Clip.none lets it
          // spill, so no crop).
          SizedBox(
            height: cardHeight + 14,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              padding: const EdgeInsets.only(left: 4, right: 40),
              itemCount: history.length,
              itemBuilder: (context, index) {
                final e = history[index];
                final sub = e.episodeNumber != null
                    ? context.l10n.continueDotEpisode(e.episodeNumber!.toInt())
                    : context.l10n.continueLabel;
                final card = TvFocusable(
                  autofocus: firstAutofocus && index == 0,
                  variant: TvFocusVariant.float,
                  scale: 1.05,
                  borderRadius: 14,
                  focusScrollAlignment: focusScrollAlignment,
                  focusScrollCurve: focusScrollCurve,
                  focusScrollDuration: focusScrollDuration,
                  focusScrollEdgeMargin: focusScrollEdgeMargin,
                  onTap: () => onResume(e),
                  onLongPress: onLongPress == null
                      ? null
                      : () => onLongPress!(e),
                  semanticLabel: '${e.showTitle}, $sub',
                  // TvFocusable owns OK, touch and the spoken label.
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: SizedBox(
                        height: cardHeight,
                        child: ValueListenableBuilder<int>(
                          valueListenable: CustomPosterPrefs.revision,
                          builder: (context, _, _) {
                            final art = e.thumbnail ?? e.cover;
                            return ContinueCard(
                              title: e.showTitle,
                              imageUrl:
                                  CustomPosterSource.urlForHistory(
                                    e,
                                    surface:
                                        CustomPosterSurface.continueWatching,
                                    shape: 'landscape',
                                  ) ??
                                  art,
                              fallbackImageUrl: art,
                              headers: e.coverHeaders,
                              progress: e.progress,
                              position: e.position,
                              duration: e.duration,
                              episodeNumber: e.episodeNumber,
                              cellWidth: _cardWidth,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                );
                final report = onFocusEntry;
                return Container(
                  width: _cardWidth + 16,
                  padding: const EdgeInsetsDirectional.only(end: 16),
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    width: _cardWidth,
                    child: report == null
                        ? card
                        : _TvEntryFocus(
                            entry: e,
                            onFocusEntry: report,
                            child: card,
                          ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Reports [entry] when the card inside takes focus, and again when a removal
/// slides another show under the focus, so the backdrop follows it.
class _TvEntryFocus extends StatefulWidget {
  const _TvEntryFocus({
    required this.entry,
    required this.onFocusEntry,
    required this.child,
  });

  final HistoryEntry entry;
  final void Function(HistoryEntry) onFocusEntry;
  final Widget child;

  @override
  State<_TvEntryFocus> createState() => _TvEntryFocusState();
}

class _TvEntryFocusState extends State<_TvEntryFocus> {
  bool _focused = false;

  @override
  void didUpdateWidget(_TvEntryFocus old) {
    super.didUpdateWidget(old);
    if (!_focused ||
        (old.entry.showId == widget.entry.showId &&
            old.entry.sourceId == widget.entry.sourceId)) {
      return;
    }
    // After the frame: the backdrop can't be told to rebuild during a build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focused) widget.onFocusEntry(widget.entry);
    });
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (focused) {
      _focused = focused;
      if (focused) widget.onFocusEntry(widget.entry);
    },
    child: widget.child,
  );
}
