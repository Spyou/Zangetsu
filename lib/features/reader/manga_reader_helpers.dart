part of 'manga_reader_screen.dart';

/// Save-or-share choice from [_MangaReaderScreenState._showPageActions].
enum _PageAction { save, share }

BoxFit _pageBoxFit(
  String fitModeKey, {
  double? pageAspect,
  double screenAspect = 1,
}) {
  final mode = FitMode.values.firstWhere(
    (m) => m.name == fitModeKey,
    orElse: () => FitMode.contain,
  );
  return fitToBoxFit(
    mode,
    pageAspect: pageAspect ?? 0,
    screenAspect: screenAspect,
  );
}

/// Same as [_pageBoxFit], but for the webtoon (vertical) strip: it's always
/// rendered `width: double.infinity`, so 'contain' has no meaning there — its
/// contain-equivalent default is fit-to-width, matching the reader's
/// original hardcoded behavior. Any other explicitly-chosen fit is honored
/// as-is.
BoxFit _verticalBoxFit(String fitModeKey) {
  if (fitModeKey == 'contain') return BoxFit.fitWidth;
  return _pageBoxFit(fitModeKey);
}

/// A [ScaleGestureRecognizer] that stays out of the gesture arena until a
/// *second* pointer lands, then claims it immediately. That two-part rule is
/// what lets the webtoon strip zoom without losing its scroll: a lone finger
/// is never contested, so the ListView underneath scrolls normally; the moment
/// a second finger goes down this grabs the arena — before the Scrollable's
/// vertical-drag recognizer can cross its touch slop — so the pinch reliably
/// wins instead of being read as a drag.
/// What a chapter looks like while its page list is being fetched: the reader,
/// empty, with a spinner in the middle of it.
///
/// It replaced a full screen of shimmering page slots — see the `_loading`
/// branch of `_buildBody`. Indeterminate on purpose: a source hands back the
/// whole page list in one response, so there is no honest percentage to show,
/// and a ring sitting at some invented number would be worse than one that
/// just says "working".
class _ChapterLoadingBar extends StatelessWidget {
  const _ChapterLoadingBar({this.label});

  /// Which chapter is being fetched. Chrome is hidden when a chapter opens,
  /// so without this the screen is a spinner on black and says nothing about
  /// what it is waiting for.
  final String? label;

  @override
  Widget build(BuildContext context) {
    final name = label;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 34,
            height: 34,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              strokeCap: StrokeCap.round,
              trackGap: 4,
              color: AppColors.accent,
              backgroundColor: AppColors.textSecondary.withValues(alpha: 0.16),
            ),
          ),
          if (name != null && name.isNotEmpty) ...[
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 40),
              child: Text(
                name,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MangaTranslationPage {
  const _MangaTranslationPage({required this.index, required this.page});

  final int index;
  final PageImage page;
}

/// Where one page of the strip came from.
///
/// The strip is flat — a single list the reader scrolls — but it can hold
/// several chapters at once, so every page has to carry its own provenance:
/// which chapter, where in that chapter, and how long that chapter is. The
/// page counter, the slider, progress saving and scrobbling all read these
/// rather than assuming the strip IS one chapter.
class _PageSlot {
  const _PageSlot(this.chapterIdx, this.pageInChapter, this.chapterPages);

  final int chapterIdx;
  final int pageInChapter;
  final int chapterPages;

  /// Last page of its chapter — where the transition card goes.
  bool get isChapterEnd => pageInChapter == chapterPages - 1;
}

class _PagedPinchStart {
  const _PagedPinchStart({
    required this.scale,
    required this.span,
    required this.focalScene,
    required this.viewport,
  });

  final double scale;
  final double span;
  final Offset focalScene;
  final Size viewport;
}

class _PagedPanStart {
  const _PagedPanStart({required this.pointer, required this.translation});

  final Offset pointer;
  final Offset translation;
}

/// Stops both an already-active drag and its release fling while the user is
/// pinching/drag-panning a page. `NeverScrollableScrollPhysics` alone rejects
/// new drags but leaves an existing drag's user offset untouched.
class _PagedPinchLockPhysics extends PageScrollPhysics {
  const _PagedPinchLockPhysics({super.parent});

  @override
  _PagedPinchLockPhysics applyTo(ScrollPhysics? ancestor) =>
      _PagedPinchLockPhysics(parent: buildParent(ancestor));

  @override
  bool get allowUserScrolling => false;

  @override
  bool get allowImplicitScrolling => false;

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) => 0;

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) => null;
}

class _TwoFingerScaleRecognizer extends ScaleGestureRecognizer {
  final Set<int> _pointers = {};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointers.add(event.pointer);
    if (_pointers.length >= 2) resolve(GestureDisposition.accepted);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointers.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}

/// Where a tap on a page lands, in the paged (ltr/rtl) reader.
/// The page indices to prefetch after landing on [current] — the next
/// [count] pages (default 3, matching the reader's original hardcoded
/// window), clamped to the chapter's bounds. Pure so the "preload the next N"
/// contract is unit-testable without a real image loader.
/// Where the reader is, for a vertical chapter.
///
/// [atBottom] alone used to mean "the last page", and that is what let a fast
/// scroll finish a chapter nobody read: pages that have not loaded reserve a
/// guess, so the list can be half its real length and its "bottom" nowhere
/// near the end. Reaching the bottom only counts when the last page has
/// actually drawn.
int? verticalPageIndex({
  required bool atBottom,
  required bool lastPageLoaded,
  required int pageCount,
  required Map<int, double> visible,
}) {
  if (pageCount <= 0) return 0;
  if (atBottom && lastPageLoaded) return pageCount - 1;
  return mostVisiblePage(visible);
}

/// The page with most of itself on screen, from each built page's reported
/// visible fraction — null when nothing has reported yet.
///
/// This replaces reading the page number off scroll position, which assumed
/// every page was the same height. Webtoon pages are not, so the counter
/// stuck, jumped and skipped numbers, and you could not tell whether you were
/// reading in sequence.
int? mostVisiblePage(Map<int, double> visible) {
  int? best;
  var bestFraction = 0.0;
  for (final e in visible.entries) {
    // Ties go to the earlier page: scrolling forward, the page you are
    // leaving should not win back the counter from the one arriving.
    if (e.value > bestFraction) {
      bestFraction = e.value;
      best = e.key;
    }
  }
  return best;
}

/// A page taller than it is wide, which manga and webtoon pages both are.
/// Only used until the chapter's own first page has been measured.
/// Shown whenever the reader has nothing to display — the fetch threw, or it
/// came back with no pages at all.
///
/// One message for both on purpose. "No pages" reads as "this chapter is
/// empty", which sends people away; the usual cause is the source failing and
/// the usual fix is the Retry underneath it.
/// How many times the reader asks the source for a chapter before showing an
/// error. Two, not more: a source that fails twice in a row is not having a
/// blip, and a reader staring at a spinner wants to be told.
const int _loadAttempts = 2;

/// Long enough for a dropped request to not simply fail again, short enough
/// that nobody reads it as the app being stuck.
const Duration _retryDelay = Duration(milliseconds: 600);

const String kChapterLoadFailedMessage = "Couldn't load this chapter.";

const double kDefaultPageAspect = 1.45;

/// Height to hold for a page that hasn't drawn yet: its own measured shape,
/// else this chapter's, else a sensible portrait guess.
///
/// The placeholder used to be a flat 200px against a page that renders at
/// fifteen hundred or more, so every load grew the list by most of a screen —
/// the page being read slid away underneath, and maxScrollExtent moved enough
/// that anything derived from it was noise.
double reservedPageHeight(double width, {double? measured, double? chapter}) {
  final aspect = measured ?? chapter ?? kDefaultPageAspect;
  return width * (aspect <= 0 ? kDefaultPageAspect : aspect);
}

List<int> preloadWindow(int current, int pageCount, {int count = 3}) {
  final result = <int>[];
  for (var i = current + 1; i <= current + count && i < pageCount; i++) {
    result.add(i);
  }
  return result;
}

/// Clamps a saved/candidate page index into the valid `[0, pageCount)`
/// range — guards a chapter whose page count changed since the position was
/// saved (source re-scraped with more/fewer pages) from producing an
/// out-of-range PageView/ListView jump.
int clampPageIndex(int index, int pageCount) {
  if (pageCount <= 0) return 0;
  if (index < 0) return 0;
  if (index >= pageCount) return pageCount - 1;
  return index;
}

/// Estimates the current page index for the vertical (webtoon) reader from
/// scroll position. A ListView of variable-height images doesn't expose
/// per-item offsets cheaply, so this is a proportional approximation — good
/// enough for the progress bar/slider and for resume, not pixel-exact.
int estimateIndexFromScroll(double pixels, double maxExtent, int pageCount) {
  if (pageCount <= 0) return 0;
  if (maxExtent <= 0) return pageCount - 1; // whole chapter fits on screen
  // Scrolled to the bottom => the LAST page, deterministically. The
  // proportional estimate below assumes uniform page heights; webtoon pages
  // vary enormously and the reader appends a next-chapter footer, so it tops
  // out short of the final index — measured 95 of 99 at the visible end of a
  // chapter. Without this snap a chapter can never be marked read, which also
  // means it never scrobbles to AniList/MAL.
  if (pixels >= maxExtent - 8) return pageCount - 1;
  final raw = (pixels / maxExtent * (pageCount - 1)).round();
  return raw.clamp(0, pageCount - 1);
}

/// What the reader's ⋮ popup can return.
/// [openInWebView] is the in-app WebView; [openInBrowser] leaves the app for
/// the system browser. Both, and named apart, the way Mihon does it — one
/// item called "Open in browser" that opened a WebView was the confusing part.
enum _ReaderMenuAction {
  openInWebView,
  openInBrowser,
  toggleRead,
  settings,
  translatePage,
}
