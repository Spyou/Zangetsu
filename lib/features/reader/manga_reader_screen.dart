import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/reading/reader_image_budget.dart';
import '../../core/reading/crop_borders.dart';
import '../../core/reading/reader_page_queue.dart';
import '../../core/reading/reader_page_image.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:visibility_detector/visibility_detector.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:gal/gal.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/di/injector.dart';
import '../../core/error/exceptions.dart';
import '../../core/mangayomi/mangayomi_cloudflare.dart';
import '../../core/models/episode.dart';
import '../../core/reading/chapter_nav.dart';
import '../../core/reading/manga_translation/manga_page_translation_models.dart';
import '../../core/reading/manga_translation/manga_page_translation_overlay.dart';
import '../../core/reading/manga_translation/manga_page_translation_service.dart';
import '../../core/reading/manga_translation/manga_translation_languages.dart';
import '../../core/ui/native_page_provider.dart';
import '../../core/download/cbz_image.dart';
import '../../core/models/page_content.dart';
import '../../core/models/provider_info.dart';
import '../../core/reading/page_file_cache.dart';
import '../../core/reading/read_history.dart';
import '../../core/reading/read_store.dart';
import '../../core/ui/app_toast.dart';
import '../../core/repository/source_actions.dart' as source_actions;
import '../../core/reading/reader_overrides.dart';
import '../../core/reading/reader_prefs.dart';
import '../../core/reading/tap_zones.dart';
import '../../core/reading/reader_settings.dart';
import '../../core/reading/tiles/tile_decoder.dart';
import '../../core/reading/tiles/tiled_page_image.dart';
import '../../core/reading/volume_keys.dart';
import '../../core/repository/source_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tracker/tracker.dart';
import '../../core/tracker/tracker_hub.dart';
import 'reader_chrome.dart';
import 'reader_auto_scroll.dart';
import 'reader_auto_scroll_ui.dart';
import 'reader_comfort.dart';
import '../../l10n/l10n.dart';
import 'reader_pull_chapter.dart';
import 'manga_page_translation_settings_sheet.dart';
import 'paper_turn_pager.dart';
import 'manga_translation_floating_control.dart';

/// Image reader for manga chapters — the paged/webtoon counterpart of
/// [package:watch_app/features/reader/novel_reader_screen.dart]'s text
/// reader. Phone-only (no TV twin, no TV focus handling needed).
class MangaReaderScreen extends StatefulWidget {
  const MangaReaderScreen({
    super.key,
    required this.sourceId,
    required this.showId,
    this.showUrl,
    required this.showTitle,
    required this.cover,
    required this.chapters, // sorted ascending
    required this.startIndex,
    this.malId,
    this.resolveChapters = false,
    this.peek = false,
    this.translationService,
    this.pageFileCache,
  });

  final String sourceId;
  final String showId;
  final String? showUrl;
  final String showTitle;
  final String? cover;
  final List<Episode> chapters;
  final int startIndex;

  /// Opened as a look-ahead (or look-back) rather than as your current place:
  /// nothing is persisted. Every write lives behind [_saveProgress] — the
  /// per-chapter mark, the Continue entry AND the tracker scrobble — so one
  /// guard there covers all three. The mark matters as much as the rest,
  /// because the detail screen derives "where you left off" from the highest
  /// marked chapter; a peek mark alone would move your place.
  final bool peek;

  /// MAL id, when known — identifies the title for tracker chapter scrobble
  /// (AniList/MAL manga list). Falls back to [showTitle] when null/unmatched.
  final int? malId;

  /// True when [chapters] may be a single-chapter placeholder (e.g. a
  /// Continue Reading resume, which only has the last-read chapter) that
  /// should widen to the show's real chapter list in the background — see
  /// `_maybeResolveChapters`. Default false: every other caller (Detail
  /// screen) already passes the full list, so this is a no-op for them.
  final bool resolveChapters;

  /// Per-reader session service. The optional injection is also the seam for
  /// reader tests; production creates a fresh service for each open reader.
  final MangaPageTranslationService? translationService;

  /// Optional page-file cache seam for tests; production keeps its normal
  /// reader-owned cache instance.
  final PageFileCache? pageFileCache;

  @override
  State<MangaReaderScreen> createState() => _MangaReaderScreenState();
}

class _MangaReaderScreenState extends State<MangaReaderScreen>
    with ReaderComfortMixin<MangaReaderScreen>, TickerProviderStateMixin {
  /// Hands-free scrolling — webtoon only; paged modes step whole pages and
  /// have nothing to creep.
  late final ReaderAutoScroll _autoScroll;
  final GlobalKey _menuButtonKey = GlobalKey();
  late int _index; // chapter index
  // Mutable so a Continue Reading resume (opened with just the one chapter)
  // can widen to the show's full list in the background — see
  // `_maybeResolveChapters`. Every read of the chapter list goes through
  // this, never `widget.chapters` directly.
  late List<Episode> _chapters = widget.chapters;
  late final PageController _pageController;
  late final ScrollController _verticalController;

  /// The page the webtoon strip is CENTRED on — scroll offset 0 is its top.
  ///
  /// The strip is built as two slivers around it: the pages above, laid out
  /// upward into negative offsets, and this page onward laid out downward.
  /// That is what makes resuming exact. The old code jumped to
  /// `index / pageCount * maxScrollExtent`, a percentage of a height built
  /// from pages that had not loaded yet — so page 31 of 112 landed 28% down
  /// the strip and drifted further as the real heights arrived. Anchoring
  /// instead means a page above changing height extends the strip upward and
  /// cannot move what you are reading.
  int _anchorIndex = 0;

  /// Marks the centre sliver. Rebuilt with [_anchorIndex] so a seek re-centres
  /// rather than trying to compute where the page lives in pixels.
  Key _centerKey = const ValueKey('manga-center-0');

  bool _loading = true;
  String? _error;
  String? _cloudflareUrl;
  bool _solvingCloudflare = false;

  /// Every page currently in the strip — which, once you read past the end of
  /// a chapter, spans MORE THAN ONE chapter. [_slots] says which.
  List<PageImage>? _pages;

  /// Parallel to [_pages]: where each page came from. This is what lets one
  /// flat strip hold several chapters, so reading into the next one is just
  /// scrolling rather than tearing the reader down and building it again.
  final List<_PageSlot> _slots = [];

  /// Chapter indices already in the strip, in the order they were appended.
  final List<int> _stripChapters = [];

  /// One page at a time, nearest first. See [ReaderPageQueue].
  late final ReaderPageQueue _pageQueue;

  /// Resolves a page to a real on-disk file, for tiled decoding. See
  /// [PageFileCache].
  late final PageFileCache _pageFiles;

  /// Decodes tile-sized crops of a page file. See [TileDecoder].
  late final TileDecoder _tileDecoder;

  /// What the queue should actually do for a given page url.
  final Map<String, Future<void> Function()> _queueTasks = {};

  /// True while the next chapter is being fetched for the strip's tail.
  bool _appending = false;

  // Whether this chapter's first page turned out to be a long vertical strip.
  // Null until _detectWebtoon resolves it, and again on every chapter change.
  bool? _looksLikeWebtoon;

  /// Height/width past which a page is a strip rather than a comic page. A
  /// print-shaped page sits near 1.4 and a double spread below 1; a webtoon
  /// slice is usually 3x its width or more, so 2.5 lands in the gap.
  static const double _webtoonAspect = 2.5;

  // Current page, as a ValueNotifier rather than plain state: the top-bar
  // label and the bottom slider listen to it directly (ValueListenableBuilder
  // below), so a page turn/scroll tick no longer has to setState() the whole
  // screen — the PageView/ListView, chrome, etc. don't get rebuilt just to
  // update a page counter. `_pageIndex` stays as a getter/setter so every
  // existing read/write in this file (there are many) is unchanged.
  final ValueNotifier<int> _pageIndexVN = ValueNotifier<int>(0);
  int get _pageIndex => _pageIndexVN.value;
  set _pageIndex(int value) => _pageIndexVN.value = value;

  /// Bumped on every scroll frame (both modes — PageView scrolls too) so the
  /// page pill can show *while* scrolling, not just when the page flips.
  /// Nobody rebuilds on this except the pill itself.
  final ValueNotifier<int> _scrollTickVN = ValueNotifier<int>(0);

  late final MangaPageTranslationService _translationService =
      widget.translationService ?? MangaPageTranslationService();
  final Map<String, MangaPageTranslationResult> _translatedPages = {};
  final Map<String, _MangaTranslationPage> _failedTranslationPages = {};
  int? _translationChapterIndex;
  String? _translationSourceLanguage;
  String? _translationTargetLanguage;
  MangaTranslationEngine? _translationEngine;
  MangaOnlineTranslationProvider? _translationOnlineProvider;
  int _translationCompletedPages = 0;
  int _translationTotalPages = 0;
  int _translationRequestGeneration = 0;
  bool _showFloatingMangaTranslation = false;
  bool _chapterTranslationRunning = false;
  bool _chapterTranslationStopRequested = false;
  bool _chapterTranslationStopped = false;
  bool _showChapterTranslations = true;

  bool _chromeVisible = false;
  int _lastScrollSaveMs = 0;

  /// False for the moment between a chapter's pages arriving and the strip
  /// actually having laid out. See [_buildBody] for what it hides.
  bool _stripReady = true;
  Timer? _stripReadyTimer;

  /// Fires once scrolling has actually stopped, to move the anchor onto the
  /// page being read. See [_reanchorToCurrentPage].
  Offset? _lastDoubleTapPos;
  final Map<int, TransformationController> _zoomControllers = {};
  late final AnimationController _doubleTapZoomController;
  TransformationController? _animatedZoomTarget;
  Animation<Matrix4>? _doubleTapZoomAnimation;

  /// Paged mode observes raw pointers outside the gesture arena. That matters
  /// when PageView has already accepted a one-finger drag before finger two
  /// lands: a child ScaleGestureRecognizer cannot take that pointer back, but
  /// the reader can still freeze the pager and keep scaling the page.
  final Map<int, Offset> _pagedPointerPositions = {};
  final GlobalKey _pagedViewportKey = GlobalKey();
  int? _pagedGestureStartPosition;
  TransformationController? _pagedGestureController;
  Size _pagedGestureViewport = Size.zero;
  Offset _pagedGestureViewportOrigin = Offset.zero;
  _PagedPinchStart? _pagedPinchStart;
  _PagedPanStart? _pagedPanStart;
  bool _pagedPinchActive = false;
  bool _pagedZoomed = false;

  bool get _lockPagedScroll => _pagedPinchActive || _pagedZoomed;

  // Webtoon (vertical) pinch-zoom. The strip stays a lazy ListView for
  // one-finger scrolling; a two-finger pinch drives this scale/offset which a
  // Transform applies over the whole list. See _buildVertical.
  double _wScale = 1.0; // current strip scale, clamped [1, 4]

  /// ONE controller drives every page placeholder, so a screenful of them
  /// pulses together and costs a single ticker — same convention as
  /// `states.dart`'s skeleton grid.
  Offset _wOffset = Offset.zero; // current strip translation
  bool _wZooming = false; // true only while a 2-finger pinch is live
  double _wStartScale = 1.0; // scale at pinch start
  Offset _wStartFocalChild = Offset.zero; // child point grabbed under the focal

  // Chapter ids already scrobbled this session — dedupes a repeated
  // "finished" save (page turns, throttled scroll ticks, and the flush on
  // chapter change/dispose can all observe the same finished chapter).
  final Set<String> _scrobbled = {};

  /// True while the bottom-bar page slider is being dragged. `_seekToPage`
  /// jumps the real `PageController`/`ScrollController` on every drag tick
  /// (so the page/list stays visually in sync with the thumb) — but a
  /// `PageController.jumpToPage`/`ScrollController.jumpTo` synchronously
  /// re-fires `onPageChanged`/the scroll listener, which would otherwise
  /// call `_preload`/`_saveProgress` on every tick too. This flag makes
  /// those two listeners skip that work while a drag is live; `_commitSeek`
  /// (`onChangeEnd`) does it exactly once, when the drag settles.
  bool _seeking = false;

  @override
  void initState() {
    super.initState();
    _pageIndexVN.addListener(_refreshTranslationForPageChanges);
    _index = widget.startIndex;
    _pageController = PageController();
    _doubleTapZoomController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(_tickDoubleTapZoom);
    // Built here, NOT lazily: createTicker reads TickerMode off the
    // context, and a `late final` initialiser would run that on first
    // access — which, if auto-scroll was never used, is dispose(), where
    // the element is already deactivated and the lookup throws.
    _autoScroll = ReaderAutoScroll(vsync: this);
    // keepScrollOffset:false — the strip's position is OURS to set, via the
    // anchor. Left on (the default), Flutter stashes the offset in
    // PageStorage under the list's key and restores it when the strip is
    // rebuilt for the next chapter — so tapping "next" opened the new chapter
    // at the old one's offset, i.e. at the bottom, showing its end-of-chapter
    // card over a screen of pages that hadn't loaded.
    _pageQueue = ReaderPageQueue(
      fetch: (key) async =>
          await (_queueTasks.remove(key)?.call() ?? Future.value()),
    );
    _pageFiles = widget.pageFileCache ?? PageFileCache();
    _tileDecoder = TileDecoder();
    _verticalController = ScrollController(keepScrollOffset: false)
      ..addListener(_onVerticalScroll);
    // Wakelock/brightness/orientation — see ReaderComfortMixin. Best-effort:
    // a plugin-channel failure (e.g. an unusual device, or — in widget tests
    // — no host handler at all) must not crash the reader; the mixin itself
    // swallows that.
    applyReaderComfort();
    _syncVolumeKeys();
    // A manga page dwarfs the covers the app-wide 80MB budget was sized for;
    // measured mid-scroll the cache sat pinned at 79.4/80MB, evicting a page
    // for every page it took in. Raised for as long as a chapter is open.
    unawaited(ReaderImageBudget.acquire());
    // One-way loop: the highlight travels down the page and starts again.
    // reverse:true would walk it back up, which reads as a glitch.
    _load();
    _maybeResolveChapters();
  }

  @override
  void dispose() {
    // Same ordering as NovelReaderScreen: capture the final position before
    // any controller it depends on is disposed. Paged mode's _pageIndex is
    // already current (set on every settled onPageChanged); vertical mode's
    // is only updated on scroll events, so re-derive it from the live
    // ScrollController one last time before that controller goes away.
    ReaderImageBudget.release(); // hands the page bitmaps back to the OS
    _pageIndexVN.removeListener(_refreshTranslationForPageChanges);
    _invalidateMangaTranslationRequests();
    _captureFinalVerticalIndex();
    _flushProgress(); // reader close: don't lose the last-read position
    _autoScroll.dispose();
    VolumeKeys.disable(); // give the volume rocker back
    restoreReaderComfort();
    _pageQueue.dispose();
    unawaited(_tileDecoder.dispose());
    _stripReadyTimer?.cancel();
    _aspectFlush?.cancel();
    _verticalController.removeListener(_onVerticalScroll);
    _verticalController.dispose();
    _pageController.dispose();
    _doubleTapZoomController
      ..removeListener(_tickDoubleTapZoom)
      ..dispose();
    for (final c in _zoomControllers.values) {
      c.dispose();
    }
    _pageIndexVN.dispose();
    _scrollTickVN.dispose();
    super.dispose();
  }

  Episode get _chapter => _chapters[_index];

  /// Where next/prev actually go. A multi-group source lists every group's
  /// release in one flat list, so stepping by row lands on the SAME chapter
  /// from another group — see [adjacentChapterIndex].
  int? get _nextIndex => adjacentChapterIndex(_chapters, _index, step: 1);
  int? get _prevIndex => adjacentChapterIndex(_chapters, _index, step: -1);

  /// The chapter after everything currently in the strip — what an overscroll
  /// at the bottom should reach for.
  int? get _afterStrip => _stripChapters.isEmpty
      ? _nextIndex
      : adjacentChapterIndex(_chapters, _stripChapters.last, step: 1);

  /// Background upgrade for a Continue Reading resume: opened with just the
  /// one already-read chapter, this fetches the show's real chapter list
  /// (same repo call the Detail screen uses) and — once it lands — widens
  /// `_chapters` and corrects `_index` to the same chapter's new position,
  /// so prev/next light up without disturbing whatever's already on screen.
  /// Never touches `_load()`/scroll/page state itself. Silent no-op on any
  /// failure, an empty/single-chapter result, or a chapter that can't be
  /// found in the fetched list — the single chapter stays a perfectly usable
  /// reader on its own.
  Future<void> _maybeResolveChapters() async {
    if (!widget.resolveChapters || _chapters.length > 1) return;
    final current = _chapter;
    try {
      final fetched = await sl<SourceRepository>().episodes(
        widget.showId,
        sourceId: widget.sourceId,
      );
      if (!mounted || fetched.length <= 1) return;
      var newIndex = fetched.indexWhere((c) => c.url == current.url);
      if (newIndex < 0) {
        newIndex = fetched.indexWhere((c) => c.id == current.id);
      }
      if (newIndex < 0) return;
      setState(() {
        _chapters = fetched;
        _index = newIndex;
      });
    } catch (_) {
      // Keep the single chapter — no error UI, no regression.
    }
  }

  Future<void> _load() async {
    _invalidateMangaTranslationRequests();
    _translatedPages.clear();
    _failedTranslationPages.clear();
    _translationChapterIndex = null;
    _translationSourceLanguage = null;
    _translationTargetLanguage = null;
    _translationEngine = null;
    _translationOnlineProvider = null;
    _translationCompletedPages = 0;
    _translationTotalPages = 0;
    _chapterTranslationRunning = false;
    _chapterTranslationStopRequested = false;
    _chapterTranslationStopped = false;
    _showChapterTranslations = true;
    setState(() {
      _loading = true;
      _error = null;
      _cloudflareUrl = null;
    });
    try {
      final pages = await _fetchPages();
      if (!mounted) return;
      final saved = sl<ReadStore>().get(
        widget.sourceId,
        widget.showId,
        _chapter.id,
      );
      var start = clampPageIndex(saved?.pos ?? 0, pages.length);
      // Reopening a chapter you read to the end used to drop you straight onto
      // the end-of-chapter card, because that IS the saved position and the
      // card rides inside the last page. Useless place to land: nothing above
      // it you haven't read, nothing below it but a button.
      //
      // Vertical only. The card lives in the webtoon strip, so in paged mode
      // the last page is just a page and resuming onto it is exactly right.
      if (start == pages.length - 1 &&
          pages.length > 1 &&
          _effectiveDirection(sl<ReaderPrefs>()) == 'vertical') {
        start = 0;
      }
      setState(() {
        _pages = pages;
        _slots
          ..clear()
          ..addAll([
            for (var i = 0; i < pages.length; i++)
              _PageSlot(_index, i, pages.length),
          ]);
        _stripChapters
          ..clear()
          ..add(_index);
        _pageIndex = start;
        _loading = false;
      });
      _armStripReady();
      _preload(start, pages);
      _restoreControllerPositions(start, pages.length);
      _detectWebtoon();
    } on CloudflareRequiredException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = kChapterLoadFailedMessage;
        if (widget.sourceId.startsWith('mg:')) {
          _cloudflareUrl = error.url;
        }
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = kChapterLoadFailedMessage;
        _loading = false;
      });
    }
  }

  /// The chapter's pages, retrying once before giving up.
  ///
  /// The failure this recovers from is transient — a source hiccup, a dropped
  /// request — and opening the same chapter a second time is what worked every
  /// time this was hit by hand. Showing a Retry button for something the app
  /// can do itself just moves the problem onto the reader.
  ///
  /// Deliberately different from Mihon and the other readers, which show the
  /// button and leave it there. The cost is one extra request against a source
  /// that is genuinely down; the gain is that the common case fixes itself.
  ///
  /// A Cloudflare challenge is NOT retried: it needs a person to solve it, and
  /// asking again immediately only wastes their time.
  Future<List<PageImage>> _fetchPages() async {
    for (var attempt = 1; attempt <= _loadAttempts; attempt++) {
      try {
        final pages = await sl<SourceRepository>().pages(
          _chapter.url,
          sourceId: widget.sourceId,
        );
        if (pages.isNotEmpty || attempt == _loadAttempts) return pages;
        // An empty list from a chapter that plainly has pages is the same
        // transient failure wearing a different hat — worth one more go.
      } on CloudflareRequiredException {
        rethrow;
      } catch (_) {
        if (attempt == _loadAttempts) rethrow;
      }
      if (!mounted) return const [];
      await Future<void>.delayed(_retryDelay);
      if (!mounted) return const [];
    }
    // Unreachable: the last attempt either returns or rethrows.
    return const [];
  }

  /// Jumps whichever controller is actually mounted (paged xor vertical) to
  /// [start] once the freshly-loaded chapter has laid out. No-op for a
  /// never-read chapter (start == 0, both jumps are then harmless no-ops).
  void _restoreControllerPositions(int start, int pageCount) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_pageController.hasClients) {
        // In double-page mode the PageView is indexed by spread, so map the
        // real page we're resuming to onto its spread before jumping.
        final spreads = _activeSpreads();
        _pageController.jumpToPage(
          spreads == null ? start : _spreadOfPage(spreads, start),
        );
      }
      if (pageCount > 1) _anchorToPage(start);
    });
  }

  /// Reads the first page's real decoded size to work out whether the chapter
  /// is one long strip (manhwa) rather than comic pages — paged mode shows a
  /// strip as sideways slices, which is unreadable. Deliberately off the build
  /// path: [_effectiveDirection] runs on every build and only reads the result.
  ///
  /// The provider is the same bounded one the page widgets use, so this reads
  /// the page the reader is already decoding instead of fetching a second,
  /// full-size copy. A page that never resolves leaves the flag null and the
  /// reader keeps whatever direction was asked for.
  void _detectWebtoon() {
    final pages = _pages;
    if (pages == null || pages.isEmpty) return;
    if (_measuredFirstPage) return; // one resolve per chapter
    // The measurement is taken even with auto-webtoon off. It is the only
    // honest page shape available before anything renders, and the whole list
    // is sized from it — a chapter of unloaded pages reserving a guess is how
    // the list ends up half its real length. Only the DIRECTION decision below
    // is gated on the pref.
    _measuredFirstPage = true;
    final first = pages.first;
    final width = _decodeWidth(context);
    final stream = _pageProvider(
      first,
      width,
    ).resolve(ImageConfiguration.empty);
    late ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      stream.removeListener(listener);
      final aspect = info.image.height / info.image.width;
      final tall = aspect >= _webtoonAspect;
      info.dispose(); // only the size was wanted, not a retained decode
      if (!mounted) return;
      // Every page not yet seen reserves this. A webtoon slice runs 3x its
      // width or more, against the 1.45 a print page sits at — reserving the
      // wrong one shortens the list by half, and a fast scroll then reaches a
      // "bottom" that is nowhere near the end of the chapter.
      setState(() => _chapterAspect = aspect);
      if (!sl<ReaderPrefs>().autoWebtoon) return;
      if (_looksLikeWebtoon == tall) return;
      setState(() => _looksLikeWebtoon = tall);
      // Vertical and paged run off different controllers, so flipping here
      // would otherwise drop the reader back at the top of the chapter.
      _syncControllersAfterDirectionChange();
    }, onError: (_, _) => stream.removeListener(listener));
    stream.addListener(listener);
  }

  /// Decode width for the current device — see `readerDecodeWidth`'s doc.
  /// Computed from `context` rather than cached: it's cheap, and re-reading
  /// it picks up an orientation/window change for free.
  int _decodeWidth(BuildContext context) {
    final mq = MediaQuery.of(context);
    return readerDecodeWidth((mq.size.width * mq.devicePixelRatio).round());
  }

  /// Decode width for a page in the WEBTOON strip — see [webtoonZoomHeadroom].
  ///
  /// Tracks the live pinch, so an un-zoomed strip keeps a dozen cheap pages
  /// resident and a zoomed one re-resolves the pages on screen at the
  /// resolution actually being displayed. Settling on [_wScale] AFTER the
  /// gesture ends is deliberate: re-decoding mid-pinch would fight the
  /// gesture for the same frames.
  int _webtoonDecodeWidth(BuildContext context) {
    final mq = MediaQuery.of(context);
    final device = (mq.size.width * mq.devicePixelRatio).round();
    final animating =
        _doubleTapZoomAnimation != null && _animatedZoomTarget == null;
    return readerDecodeWidth(
      device,
      zoomHeadroom: webtoonZoomHeadroom(_wZooming || animating ? 1.0 : _wScale),
    );
  }

  void _preload(int index, List<PageImage> pages) {
    // The SAME width the list will ask for, or the page is fetched and decoded
    // twice under two different cache keys — paying double and warming neither.
    // Keyed off the direction actually being rendered, not the auto-webtoon
    // guess: an explicit 'vertical' override renders the strip too.
    final width = _effectiveDirection(sl<ReaderPrefs>()) == 'vertical'
        ? _webtoonDecodeWidth(context)
        : _decodeWidth(context);
    final window = [
      if (index >= 0 && index < pages.length) index,
      ...preloadWindow(
        index,
        pages.length,
        count: sl<ReaderPrefs>().preloadCount,
      ),
    ];

    // Through the queue, one at a time, nearest first — NOT all at once.
    //
    // Firing the whole window in parallel let the network decide what arrived
    // first, so pages appeared in a scatter rather than top to bottom, and on
    // a rate-limited source (measured at 8-19s per request) the page actually
    // on screen could finish LAST, behind four nobody had reached yet.
    //
    // The visible page goes in at [PagePriority.current] so it always wins;
    // the rest queue behind it in reading order. Anything still waiting that
    // the reader has since scrolled away from is dropped.
    final prefs = sl<ReaderPrefs>();
    final inspect =
        prefs.cropBorders ||
        const {'smart', 'height', 'original'}.contains(_effectiveFit(prefs));
    String queueKey(PageImage page) =>
        inspect ? 'inspect:${prefs.cropBorders}:$width:${page.url}' : page.url;
    final keep = <String>{for (final i in window) queueKey(pages[i])};
    _pageQueue.keepOnly(keep);
    for (final i in window) {
      final p = pages[i];
      // add starts the worker synchronously, so its task must already exist.
      final key = queueKey(p);
      _queueTasks[key] = () => _fetchPageBytes(p, i, width);
      _pageQueue.add(
        key,
        i == index ? PagePriority.current : PagePriority.adjacent,
      );
    }
    _warmNextChapter(index, pages.length);
    // Within a couple of pages of the strip's end — pull the next chapter on.
    if (sl<ReaderPrefs>().overscrollChapter && index >= pages.length - 2) {
      unawaited(_appendNextChapter());
    }
  }

  /// Moves [_index] onto the chapter the reader has actually scrolled into.
  ///
  /// Without this, reading on past a chapter boundary leaves the reader still
  /// "in" the old chapter: next/prev would skip one, the chapter sheet would
  /// highlight the wrong row, and the comfort of continuous scrolling would
  /// come with a reader that had lost track of where you are.
  void _followChapter(int stripIndex) {
    final c = _slotAt(stripIndex)?.chapterIdx;
    if (c == null || c == _index || c < 0 || c >= _chapters.length) return;
    setState(() => _index = c);
    _warmedNext = false; // the next chapter to warm is a different one now
  }

  /// Pulls the next chapter onto the END of the strip, so reading past the
  /// last page of one chapter just carries on into the next.
  ///
  /// This is what replaces the chapter change for anyone who simply keeps
  /// scrolling: nothing is torn down, there is no loading screen, the anchor
  /// does not move, and the pages are already below you by the time you reach
  /// them. Tapping "next chapter" still does a real [_goToChapter] — that is a
  /// deliberate jump, and rebuilding for it is correct.
  ///
  /// Appending only ever adds BELOW the reading position, which is the one
  /// direction that cannot move what you are looking at.
  Future<void> _appendNextChapter() async {
    if (_appending || !mounted) return;
    final pages = _pages;
    if (pages == null || pages.isEmpty || _stripChapters.isEmpty) return;
    final after = adjacentChapterIndex(_chapters, _stripChapters.last, step: 1);
    if (after == null || _stripChapters.contains(after)) return;

    // Drives the spinner on the end card, so it has to rebuild.
    setState(() => _appending = true);
    try {
      final next = await sl<SourceRepository>().pages(
        _chapters[after].url,
        sourceId: widget.sourceId,
      );
      if (!mounted || next.isEmpty) return;
      // The strip may have been rebuilt underneath us — a chapter jump, a
      // reload — while the request was in the air. Identity is the check: a
      // rebuild always assigns a NEW list.
      if (!identical(_pages, pages) || _stripChapters.contains(after)) return;
      setState(() {
        _pages = [...pages, ...next];
        for (var i = 0; i < next.length; i++) {
          _slots.add(_PageSlot(after, i, next.length));
        }
        _stripChapters.add(after);
        // Everything added sits BELOW the reading position, so the anchor and
        // the scroll offset are untouched — no compensation needed.
      });
    } catch (_) {
      // A chapter that will not load is not an error here — you simply reach
      // the end card, which still offers the explicit jump.
    } finally {
      if (mounted) {
        setState(() => _appending = false);
      } else {
        _appending = false;
      }
    }
  }

  /// Fetches the NEXT chapter's page list once you're most of the way through
  /// this one, so tapping through opens on pages instead of a spinner.
  ///
  /// Two thirds in, not on the last page: by the time the footer is on screen
  /// the tap is already coming, and the request needs a head start to be worth
  /// making. One request per chapter read, and only for someone who has
  /// actually read most of it — so it never costs anything for a chapter that
  /// was opened and abandoned.
  void _warmNextChapter(int index, int pageCount) {
    if (_warmedNext || pageCount < 3) return;
    // Late on purpose. Sources rate-limit, and this request queues behind the
    // SAME limiter the current chapter's page images are waiting on — warming
    // early bought a faster chapter change at the cost of slower pages in the
    // chapter being read, which is the wrong trade.
    if (index < pageCount - 2) return;
    final next = _nextIndex;
    if (next == null) return;
    _warmedNext = true;
    unawaited(
      sl<SourceRepository>().warmPages(
        _chapters[next].url,
        sourceId: widget.sourceId,
      ),
    );
  }

  /// Downloads one page's bytes, and learns its shape on the way past.
  ///
  /// Deliberately NOT precacheImage. A page decodes to width x height x 4 —
  /// around 28MB at our decode width — so precaching even a few pushed the
  /// already-decoded ones straight back out of the image cache and the reader
  /// paid to decode them again on the way past. Cache the original bytes;
  /// resizing on disk can squash tall images before the tile decoder sees them.
  Future<void> _fetchPageBytes(PageImage p, int index, int width) async {
    // A tile crop needs a real file on disk, which most pages do not start
    // with — resolve one here, off the same preload pass that measures the
    // page, so it is ready by the time the page is built.
    if (!_pageFile.containsKey(p.url)) {
      final f = await _pageFiles.fileFor(p.url, p.headers);
      if (f != null && mounted) {
        // Read the TRUE pixel size here rather than leaving it to the measure
        // paths below, because neither can supply it for every page kind: a
        // page the native side draws never reaches [_measureFromFile], and
        // [_measureFromProvider] only ever knows the size it decoded AT, not
        // the size the file really is. Getting that wrong means a tile crop
        // addressed in the wrong space — and a page cropped wrong is a visibly
        // broken page, not a slow one.
        await _recordPageFile(f, p.url);
      }
    }
    // A page the NATIVE side draws must be measured from what the native side
    // draws — never from the url.
    //
    // These are the sources that serve their pages scrambled and reassemble
    // them in their own interceptor. Fetching the url from Dart gets the
    // scrambled bytes, whose dimensions need not match the reassembled page at
    // all; reserving a slot from those and then rendering the real one leaves
    // black space around it. It also downloads every page twice, once here and
    // once natively, for nothing.
    // Trimming borders means looking at the pixels, which the header-only
    // path below deliberately never does. Opting in to the crop is opting in
    // to that decode.
    if (_drawnLocally(p) ||
        sl<ReaderPrefs>().cropBorders ||
        _effectiveFit(sl<ReaderPrefs>()) == 'smart' ||
        _effectiveFit(sl<ReaderPrefs>()) == 'height' ||
        _effectiveFit(sl<ReaderPrefs>()) == 'original') {
      await _measureFromProvider(p, width);
      return;
    }
    final stream = DefaultCacheManager().getFileStream(
      p.url,
      headers: p.headers,
    );
    await for (final r in stream) {
      if (r is FileInfo) {
        if (!mounted) return;
        await _recordPageFile(r.file, p.url);
        // Shape read off the file BEFORE the page is ever built — see
        // [_measureFromFile] for why that matters so much here.
        if (!_aspect.containsKey(p.url)) {
          await _measureFromFile(r.file, p.url, index);
        }
        return;
      }
    }
  }

  /// Records a page's shape, and — when the reader is trimming borders — the
  /// part of it that is actually artwork.
  ///
  /// The aspect stored is the CROPPED one, so the slot reserved for the page
  /// is the size the page will really draw at. Storing the full aspect and
  /// then drawing a cropped image would just move the flat band from inside
  /// the picture to underneath it.
  Future<void> _recordShape(String url, ui.Image image, int w, int h) async {
    if (sl<ReaderPrefs>().cropBorders && !_cropChecked.contains(url)) {
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (!mounted || !sl<ReaderPrefs>().cropBorders) return;
        if (data != null) {
          final r = findContentRect(data.buffer.asUint8List(), w, h);
          final cw = r.right - r.left, ch = r.bottom - r.top;
          if (cw > 0 && ch > 0 && (cw != w || ch != h)) {
            _crop[url] = (x: r.left / w, y: r.top / h, w: cw / w, h: ch / h);
          }
          _cropChecked.add(url);
        }
      } catch (_) {
        // Keep displaying the full image if reading its pixels fails.
      }
    }
    if (!mounted) return;
    _decodedSize[url] = Size(w.toDouble(), h.toDouble());
    final crop = sl<ReaderPrefs>().cropBorders ? _crop[url] : null;
    _aspect[url] = crop == null ? h / w : (h * crop.h) / (w * crop.w);
    _flushAspects();
  }

  /// Resolves a natively-drawn page far enough to learn its real shape.
  ///
  /// This is the only honest measurement for a page whose bytes the extension
  /// rewrites — it asks the very provider that will draw it. It costs a decode,
  /// which is why it is only ever done for pages [_preload] was going to fetch
  /// anyway, and why [ReaderImageBudget] raises the image cache while a chapter
  /// is open.
  Future<void> _measureFromProvider(PageImage p, int width) async {
    if (!mounted ||
        (_decodedSize.containsKey(p.url) &&
            (!sl<ReaderPrefs>().cropBorders || _cropChecked.contains(p.url)))) {
      return;
    }
    final done = Completer<void>();
    final stream = _pageProvider(p, width).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        final w = info.image.width, h = info.image.height;
        stream.removeListener(listener);
        unawaited(() async {
          try {
            if (mounted && w > 0 && h > 0) {
              await _recordShape(p.url, info.image, w, h);
            }
          } finally {
            info.dispose();
            if (!done.isCompleted) done.complete();
          }
        }());
      },
      onError: (_, _) {
        stream.removeListener(listener);
        if (!done.isCompleted) done.complete();
      },
    );
    stream.addListener(listener);
    return done.future;
  }

  /// Reads a page's true shape out of the downloaded file's header, without
  /// decoding the image.
  ///
  /// This is the fix for manhwa. A comic page is about one screen tall, so a
  /// placeholder guessing wrong is a small correction. A manhwa page is
  /// SEVERAL screens tall — the guess reserves one screen, the real image
  /// wants five, and the page grows by thousands of pixels while you are
  /// standing inside it. Anchoring cannot save you there: the anchor pins the
  /// page's TOP, and everything you are reading is below that top, so it all
  /// slides down. Measured on device, a page finishing its decode moved the
  /// panel being read ~700px down the screen with no input at all.
  ///
  /// So the shape is learned from the bytes [_preload] has already fetched,
  /// one download ahead of where you are reading. By the time a page reaches
  /// the viewport its slot is already the right size and there is nothing left
  /// to correct. `ImageDescriptor` parses the header only — no full decode, no
  /// bitmap, nothing added to the image cache.
  /// Records a page's true pixel size, read header-only from the file
  /// [PageFileCache] resolved for it. Header-only on purpose: the point is to
  /// avoid decoding the page, so pulling the whole thing in to ask how big it
  /// is would defeat the feature it serves.
  Future<void> _recordPageFile(File file, String url) async {
    if (_pageFile[url] == file.path && _pixelSize.containsKey(url)) return;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? desc;
    try {
      buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
      desc = await ui.ImageDescriptor.encoded(buffer);
      final w = desc.width, h = desc.height;
      if (w <= 0 || h <= 0 || !mounted) return;
      _pixelSize[url] = Size(w.toDouble(), h.toDouble());
      _pageFile[url] = file.path;
      _flushAspects();
    } catch (_) {
      // Unreadable means no tiling for this page, which is the same as not
      // having a file at all — the plain path draws it.
    } finally {
      desc?.dispose();
      buffer?.dispose();
    }
  }

  Future<void> _measureFromFile(File file, String url, int index) async {
    if (!mounted || _aspect.containsKey(url)) return;
    // ONLY pages below the one being read.
    //
    // Resizing a slot at or above the reading position pushes everything under
    // it down — that is the "it slides down while I'm reading" report, and it
    // is why the idle re-anchor alone was not enough: between stopping and the
    // anchor catching up, every page from the anchor down to you can still
    // shove you.
    //
    // Below the reading position there is nothing to shove: the strip simply
    // grows downward into space nobody is looking at. And because [_preload]
    // runs ahead, a page is measured while it is still below you and is the
    // right size by the time you arrive — so it never resizes under you at
    // all. Pages you have already passed keep their estimate, which costs
    // nothing but a slightly inexact scrollbar.
    if (index < _pageIndex) return;
    if (index == _pageIndex) {
      // The page you are standing in — allowed ONLY while you are at its very
      // top, where it can grow downward without moving anything on screen.
      // That is the chapter-open case, and skipping it cost a measured 316px
      // lurch the moment page one's image landed. Once you have scrolled into
      // the page its top is above you, and resizing it would shove the panel
      // you are reading.
      if (index != _anchorIndex || !_verticalController.hasClients) return;
      if (_verticalController.position.pixels > 0) return;
    }
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? desc;
    try {
      // fromFilePath, NOT readAsBytes + fromUint8List. The latter pulls the
      // whole page into the Dart heap and then copies it again — several MB
      // per page, on the UI isolate, while you are scrolling. This hands the
      // path to the engine and never materialises the bytes in Dart at all.
      buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
      desc = await ui.ImageDescriptor.encoded(buffer);
      final w = desc.width, h = desc.height;
      if (w <= 0 || h <= 0 || !mounted) return;
      _aspect[url] = h / w;
      _pixelSize[url] = Size(w.toDouble(), h.toDouble());
      _flushAspects();
    } catch (_) {
      // An unreadable file is the image loader's problem, not ours — it will
      // show its own error. Leaving the aspect unset just means the old guess.
    } finally {
      desc?.dispose();
      buffer?.dispose();
    }
  }

  /// Batches newly-measured shapes into one rebuild.
  ///
  /// [_preload] fetches several pages at once, and calling setState per page
  /// would lay the strip out several times for one scroll — which is how an
  /// earlier attempt at measuring ahead ended up tripling scroll bounce.
  void _flushAspects() {
    if (_aspectFlush?.isActive ?? false) return;
    _aspectFlush = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      if (!_verticalController.hasClients) {
        setState(() {});
        return;
      }
      // Never while the finger is down or the fling is running. setState here
      // rebuilds every laid-out page, and doing that mid-scroll is a stutter
      // you can feel. These corrections only ever apply to pages BELOW the
      // reader, so nothing is lost by waiting for the scroll to settle.
      if (_verticalController.position.isScrollingNotifier.value) {
        _aspectFlush = Timer(
          const Duration(milliseconds: 250),
          () => _flushAspects(),
        );
        return;
      }
      // Hold `pixels` — NOT the distance from the top of the strip.
      //
      // Offset 0 is the anchor page's top, so a page ABOVE the anchor getting
      // its true height only pushes minScrollExtent further negative; at the
      // same `pixels` the anchor is still in the same place on screen and
      // nothing you are looking at moves. Restoring the distance-from-top
      // instead would faithfully re-apply every correction made above you,
      // which is precisely the shove this is here to stop.
      final pixels = _verticalController.position.pixels;
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_verticalController.hasClients) return;
        final p = _verticalController.position;
        if ((p.pixels - pixels).abs() < 0.5) return;
        _verticalController.jumpTo(
          pixels.clamp(p.minScrollExtent, p.maxScrollExtent),
        );
      });
    });
  }

  Timer? _aspectFlush;

  void _onPageChanged(int index) {
    // `index` is a spread index when the double-page view is active, else a
    // real page index. Map it back to a real page so `_pageIndex` NEVER holds
    // a spread index — every downstream consumer (`_saveProgress`, resume,
    // mark-read, scrobble, the slider, the "pg x/N" label) reads it as an
    // actual page. Using the highest page of the spread means the final spread
    // yields the final page, so `ReadStore.finished` still fires at the end.
    final spreads = _activeSpreads();
    // The transition page sits past the last real one. Leave _pageIndex on the
    // final page rather than letting it run out of range — everything
    // downstream (the pg x/N label, resume, mark-read, scrobble, the slider)
    // reads it as a real page.
    final count = spreads?.length ?? _pages?.length ?? 0;
    if (index >= count) return;
    final page = spreads == null
        ? index
        : spreads[index].reduce((a, b) => a > b ? a : b);
    // Just the notifier, not setState — see the field comment on
    // _pageIndexVN. The next-chapter overlay and chrome's page counter each
    // listen for this themselves.
    _pageIndex = page;
    if (!_pagedPinchActive) {
      final zoomed =
          (_zoomControllers[page]?.value.getMaxScaleOnAxis() ?? 1.0) > 1.01;
      if (zoomed != _pagedZoomed) {
        setState(() => _pagedZoomed = zoomed);
      }
    }
    // A slider drag drives this too (jumpToPage fires onPageChanged) —
    // _commitSeek does the preload/save exactly once when the drag ends.
    if (_seeking) return;
    final pages = _pages;
    if (pages != null) _preload(page, pages);
    _saveProgress(flush: false);
  }

  void _refreshTranslationForPageChanges() {
    if (!mounted || (_translatedPages.isEmpty && !_chapterTranslationRunning)) {
      return;
    }
    // Page changes only select which retained result is visible. They must not
    // cancel the chapter queue or discard pages that already finished.
    setState(() {});
  }

  void _onMangaTranslationSelectionChanged(
    String sourceLanguage,
    String targetLanguage,
    MangaTranslationEngine engine,
    MangaOnlineTranslationProvider provider,
  ) {
    _invalidateMangaTranslationRequests();
    setState(() {
      _translatedPages.clear();
      _failedTranslationPages.clear();
      _translationChapterIndex = null;
      _translationSourceLanguage = null;
      _translationTargetLanguage = null;
      _translationEngine = null;
      _translationOnlineProvider = null;
      _translationCompletedPages = 0;
      _translationTotalPages = 0;
      _chapterTranslationRunning = false;
      _chapterTranslationStopRequested = false;
      _chapterTranslationStopped = false;
      _showChapterTranslations = true;
    });
    unawaited(
      _persistMangaTranslationSelection(
        sourceLanguage,
        targetLanguage,
        engine,
        provider,
      ),
    );
  }

  Future<void> _persistMangaTranslationSelection(
    String sourceLanguage,
    String targetLanguage,
    MangaTranslationEngine engine,
    MangaOnlineTranslationProvider provider,
  ) async {
    try {
      final prefs = sl<ReaderPrefs>();
      await prefs.setMangaTranslationSourceLanguage(sourceLanguage);
      await prefs.setMangaTranslationTargetLanguage(targetLanguage);
      await prefs.setMangaTranslationEngine(engine);
      await prefs.setMangaOnlineTranslationProvider(provider);
    } catch (_) {
      // Translation remains usable for this session if a preference write
      // fails; no reader or page-loading behavior depends on these values.
    }
  }

  Future<void> _openMangaTranslationSheet() async {
    try {
      final sourceLanguages = MangaTranslationLanguages.ocrIntersection(
        await _translationService.supportedOcrLanguages(),
      );
      final offlineLanguages = MangaTranslationLanguages.offlineIntersection(
        await _translationService.supportedOfflineLanguages(),
      );
      if (!mounted) return;
      if (sourceLanguages.isEmpty) {
        showAppToast(context, context.l10n.mangaTranslationError);
        return;
      }

      setState(() => _showFloatingMangaTranslation = true);
      final prefs = sl<ReaderPrefs>();
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (context) => MangaPageTranslationSettingsSheet(
          sourceLanguages: sourceLanguages,
          onlineTargetLanguages: MangaTranslationLanguages.online,
          offlineTargetLanguages: offlineLanguages,
          initialSourceLanguage: prefs.mangaTranslationSourceLanguage,
          initialTargetLanguage: prefs.mangaTranslationTargetLanguage,
          initialEngine: prefs.mangaTranslationEngine,
          initialProvider: prefs.mangaOnlineTranslationProvider,
          closeOnSuccess: true,
          onSelectionChanged: _onMangaTranslationSelectionChanged,
          onTranslate: _translateMangaChapter,
          onCheckProviderKey: _translationService.isProviderConfigured,
          onSaveProviderKey: _translationService.saveProviderKey,
          onDeleteProviderKey: _translationService.removeProviderKey,
        ),
      );
    } on Object {
      if (mounted) showAppToast(context, context.l10n.mangaTranslationError);
    }
  }

  Future<MangaPageTranslationResult?> _translateMangaChapter(
    String sourceLanguage,
    String targetLanguage,
    MangaTranslationEngine engine,
    MangaOnlineTranslationProvider provider,
  ) async {
    final pages = _pages;
    final pageIndex = _pageIndex;
    if (pages == null || pageIndex < 0 || pageIndex >= pages.length) {
      throw StateError('There is no visible manga page to translate.');
    }
    final page = pages[pageIndex];
    final chapterIndex = _slotAt(pageIndex)?.chapterIdx ?? _index;
    final orderedTargets = _chapterTranslationTargets(
      pages,
      chapterIndex,
      pageIndex,
    );
    if (orderedTargets.isEmpty) {
      throw StateError('There are no pages in the current manga chapter.');
    }
    if (_chapterTranslationRunning) {
      return _translatedPages[page.url];
    }

    final sameSession =
        _translationChapterIndex == chapterIndex &&
        _translationSourceLanguage == sourceLanguage &&
        _translationTargetLanguage == targetLanguage &&
        _translationEngine == engine &&
        _translationOnlineProvider == provider;
    if (sameSession && _failedTranslationPages.isEmpty) {
      final hasEveryPage = orderedTargets.every(
        (target) => _translatedPages.containsKey(target.page.url),
      );
      if (hasEveryPage) {
        if (!_showChapterTranslations) {
          setState(() => _showChapterTranslations = true);
        }
        return _translatedPages[page.url];
      }
    }

    final targets = sameSession
        ? orderedTargets
              .where((target) => !_translatedPages.containsKey(target.page.url))
              .toList(growable: false)
        : orderedTargets;
    if (targets.isEmpty) return _translatedPages[page.url];

    _invalidateMangaTranslationRequests();
    final requestGeneration = _translationRequestGeneration;
    final status = await _translationService.modelStatus(
      sourceLanguage: sourceLanguage,
      targetLanguage: targetLanguage,
      engine: engine,
    );
    if (!_isCurrentMangaTranslationSetup(requestGeneration)) {
      return null;
    }
    if (status.requiresConsentFor(engine)) {
      final consent = await _confirmMangaTranslationModelDownload(engine);
      if (!_isCurrentMangaTranslationSetup(requestGeneration) ||
          consent != true) {
        return null;
      }
      await _downloadMangaTranslationModels(
        sourceLanguage: sourceLanguage,
        targetLanguage: targetLanguage,
        engine: engine,
      );
    }
    if (!_isCurrentMangaTranslationSetup(requestGeneration)) {
      return null;
    }

    final firstResult = Completer<MangaPageTranslationResult?>();
    setState(() {
      if (!sameSession) {
        _translatedPages.clear();
        _failedTranslationPages.clear();
      }
      _translationChapterIndex = chapterIndex;
      _translationSourceLanguage = sourceLanguage;
      _translationTargetLanguage = targetLanguage;
      _translationEngine = engine;
      _translationOnlineProvider = provider;
      _translationTotalPages = orderedTargets.length;
      _translationCompletedPages = _translatedPages.length;
      _chapterTranslationRunning = true;
      _chapterTranslationStopRequested = false;
      _chapterTranslationStopped = false;
      _showChapterTranslations = true;
    });

    final alreadyTranslated = _translatedPages[page.url];
    if (alreadyTranslated != null) firstResult.complete(alreadyTranslated);
    unawaited(
      _runMangaChapterTranslation(
        targets: targets,
        chapterIndex: chapterIndex,
        sourceLanguage: sourceLanguage,
        targetLanguage: targetLanguage,
        engine: engine,
        provider: provider,
        generation: requestGeneration,
        firstPageResult: firstResult,
      ),
    );
    return firstResult.future;
  }

  List<_MangaTranslationPage> _chapterTranslationTargets(
    List<PageImage> pages,
    int chapterIndex,
    int startingPageIndex,
  ) {
    final pageIndices = [
      for (var index = 0; index < pages.length; index++)
        if ((_slotAt(index)?.chapterIdx ?? _index) == chapterIndex) index,
    ];
    final orderedIndices = [
      ...pageIndices.where((index) => index >= startingPageIndex),
      ...pageIndices.where((index) => index < startingPageIndex),
    ];
    return [
      for (final index in orderedIndices)
        _MangaTranslationPage(index: index, page: pages[index]),
    ];
  }

  Future<void> _runMangaChapterTranslation({
    required List<_MangaTranslationPage> targets,
    required int chapterIndex,
    required String sourceLanguage,
    required String targetLanguage,
    required MangaTranslationEngine engine,
    required MangaOnlineTranslationProvider provider,
    required int generation,
    required Completer<MangaPageTranslationResult?> firstPageResult,
  }) async {
    var stoppedBeforeQueueFinished = false;
    try {
      for (final target in targets) {
        if (!_isCurrentMangaTranslation(generation, chapterIndex)) break;
        if (_chapterTranslationStopRequested) {
          stoppedBeforeQueueFinished = true;
          break;
        }
        try {
          final file = await _translationPageFile(target);
          if (!_isCurrentMangaTranslation(generation, chapterIndex)) break;
          final result = await _translationService.translatePage(
            pageUrl: target.page.url,
            filePath: file.path,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            engine: engine,
            onlineProvider: provider,
          );
          if (!_isCurrentMangaTranslation(generation, chapterIndex)) break;
          if (result == null) {
            throw StateError('Manga page translation was cancelled.');
          }
          setState(() {
            _translatedPages[target.page.url] = result;
            _failedTranslationPages.remove(target.page.url);
            _translationCompletedPages++;
          });
          if (!firstPageResult.isCompleted) firstPageResult.complete(result);
        } on Object catch (error, stackTrace) {
          if (!_isCurrentMangaTranslation(generation, chapterIndex)) break;
          setState(() {
            _failedTranslationPages[target.page.url] = target;
            _translationCompletedPages++;
          });
          if (!firstPageResult.isCompleted) {
            firstPageResult.completeError(error, stackTrace);
          }
        }
      }
    } finally {
      if (!firstPageResult.isCompleted) firstPageResult.complete(null);
      if (_isCurrentMangaTranslation(generation, chapterIndex)) {
        setState(() {
          _chapterTranslationRunning = false;
          _chapterTranslationStopRequested = false;
          _chapterTranslationStopped = stoppedBeforeQueueFinished;
        });
      }
    }
  }

  Future<File> _translationPageFile(_MangaTranslationPage target) async {
    final cachedPath = _pageFile[target.page.url];
    if (cachedPath != null) {
      final cachedFile = File(cachedPath);
      if (await cachedFile.exists()) return cachedFile;
      // PageFileCache trims old files independently from this reader's
      // in-memory path map. Do not hand OCR a path that was evicted; clear it
      // so the normal cache lookup/recovery path below can resolve the page.
      _pageFile.remove(target.page.url);
      if (!mounted) {
        throw StateError('The manga reader closed while resolving a page.');
      }
    }

    final width = _effectiveDirection(sl<ReaderPrefs>()) == 'vertical'
        ? _webtoonDecodeWidth(context)
        : _decodeWidth(context);
    var file = await _pageFiles.fileFor(target.page.url, target.page.headers);
    if (file == null &&
        target.page.url.startsWith('http') &&
        !_drawnLocally(target.page)) {
      // Warm through the same cache manager used by the reader. PageFileCache
      // deliberately does not fetch ordinary network pages itself, because a
      // second independent fetch would download every page twice.
      await _fetchPageBytes(target.page, target.index, width);
      file = await _pageFiles.fileFor(target.page.url, target.page.headers);
    }
    if (file == null) {
      throw StateError('The manga page is not available for OCR.');
    }
    _pageFile[target.page.url] = file.path;
    return file;
  }

  bool _isCurrentMangaTranslationSetup(int generation) =>
      mounted && generation == _translationRequestGeneration;

  bool _isCurrentMangaTranslation(int generation, int chapterIndex) =>
      _isCurrentMangaTranslationSetup(generation) &&
      _translationChapterIndex == chapterIndex;

  void _invalidateMangaTranslationRequests() {
    _translationRequestGeneration++;
    _translationService.invalidatePendingRequests();
  }

  void _requestMangaTranslationStop() {
    if (!_chapterTranslationRunning || _chapterTranslationStopRequested) return;
    setState(() => _chapterTranslationStopRequested = true);
  }

  Future<void> _onFloatingMangaTranslationTap() async {
    if (_chapterTranslationRunning) return;
    final pages = _pages;
    final pageIndex = _pageIndex;
    if (pages == null || pageIndex < 0 || pageIndex >= pages.length) return;

    final chapterIndex = _slotAt(pageIndex)?.chapterIdx ?? _index;
    final hasCurrentChapterSession = _translationChapterIndex == chapterIndex;
    final prefs = sl<ReaderPrefs>();
    if (hasCurrentChapterSession && _chapterTranslationStopped) {
      if (!await _ensureMangaTranslationProviderConfigured(prefs)) return;
      try {
        await _translateMangaChapter(
          prefs.mangaTranslationSourceLanguage,
          prefs.mangaTranslationTargetLanguage,
          prefs.mangaTranslationEngine,
          prefs.mangaOnlineTranslationProvider,
        );
      } on Object {
        if (mounted) showAppToast(context, context.l10n.mangaTranslationError);
      }
      return;
    }
    if (hasCurrentChapterSession && _failedTranslationPages.isNotEmpty) {
      if (!await _ensureMangaTranslationProviderConfigured(prefs)) return;
      try {
        await _retryFailedMangaTranslationPages(
          pages,
          chapterIndex,
          prefs.mangaTranslationSourceLanguage,
          prefs.mangaTranslationTargetLanguage,
          prefs.mangaTranslationEngine,
          prefs.mangaOnlineTranslationProvider,
        );
      } on Object {
        if (mounted) showAppToast(context, context.l10n.mangaTranslationError);
      }
      return;
    }
    if (hasCurrentChapterSession && _translatedPages.isNotEmpty) {
      setState(() => _showChapterTranslations = !_showChapterTranslations);
      return;
    }
    if (!await _ensureMangaTranslationProviderConfigured(prefs)) return;
    try {
      await _translateMangaChapter(
        prefs.mangaTranslationSourceLanguage,
        prefs.mangaTranslationTargetLanguage,
        prefs.mangaTranslationEngine,
        prefs.mangaOnlineTranslationProvider,
      );
    } on Object {
      if (mounted) showAppToast(context, context.l10n.mangaTranslationError);
    }
  }

  Future<bool> _ensureMangaTranslationProviderConfigured(
    ReaderPrefs prefs,
  ) async {
    if (prefs.mangaTranslationEngine == MangaTranslationEngine.offline ||
        prefs.mangaOnlineTranslationProvider ==
            MangaOnlineTranslationProvider.google) {
      return true;
    }
    final configured = await _translationService.isProviderConfigured(
      prefs.mangaOnlineTranslationProvider,
    );
    if (!mounted) return false;
    if (!configured) {
      showAppToast(context, context.l10n.mangaTranslationApiKeyMissing);
      return false;
    }
    return true;
  }

  Future<void> _retryFailedMangaTranslationPages(
    List<PageImage> pages,
    int chapterIndex,
    String sourceLanguage,
    String targetLanguage,
    MangaTranslationEngine engine,
    MangaOnlineTranslationProvider provider,
  ) async {
    if (_translationSourceLanguage != sourceLanguage ||
        _translationTargetLanguage != targetLanguage ||
        _translationEngine != engine ||
        _translationOnlineProvider != provider) {
      return;
    }
    final targets = _failedTranslationPages.values.toList(growable: false);
    if (targets.isEmpty) return;
    _invalidateMangaTranslationRequests();
    final generation = _translationRequestGeneration;
    final firstResult = Completer<MangaPageTranslationResult?>();
    setState(() {
      _translationTotalPages = _chapterTranslationTargets(
        pages,
        chapterIndex,
        _pageIndex,
      ).length;
      _translationCompletedPages = _translatedPages.length;
      _chapterTranslationRunning = true;
      _chapterTranslationStopRequested = false;
      _chapterTranslationStopped = false;
      _showChapterTranslations = true;
    });
    unawaited(
      _runMangaChapterTranslation(
        targets: targets,
        chapterIndex: chapterIndex,
        sourceLanguage: sourceLanguage,
        targetLanguage: targetLanguage,
        engine: engine,
        provider: provider,
        generation: generation,
        firstPageResult: firstResult,
      ),
    );
    await firstResult.future;
  }

  Future<bool> _confirmMangaTranslationModelDownload(
    MangaTranslationEngine engine,
  ) async {
    final l10n = context.l10n;
    final message = switch (engine) {
      MangaTranslationEngine.online => l10n.mangaTranslationOnlineModelConsent,
      MangaTranslationEngine.offline =>
        l10n.mangaTranslationOfflineModelConsent,
    };
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l10n.mangaTranslationModelConsentTitle),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(l10n.download),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _downloadMangaTranslationModels({
    required String sourceLanguage,
    required String targetLanguage,
    required MangaTranslationEngine engine,
  }) async {
    final l10n = context.l10n;
    final navigator = Navigator.of(context, rootNavigator: true);
    final progressRoute = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        final title = switch (engine) {
          MangaTranslationEngine.online => l10n.mangaTranslationDownloadingOcr,
          MangaTranslationEngine.offline =>
            l10n.mangaTranslationDownloadingOfflineModels,
        };
        return AlertDialog(
          key: const ValueKey('manga-translation-download-dialog'),
          title: Text(title),
          content: Row(
            children: [
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 16),
              Expanded(child: Text(l10n.mangaTranslationDownloadingMessage)),
            ],
          ),
        );
      },
    );
    unawaited(navigator.push<void>(progressRoute));
    try {
      await _translationService.downloadModels(
        sourceLanguage: sourceLanguage,
        targetLanguage: targetLanguage,
        engine: engine,
      );
    } finally {
      if (progressRoute.isActive) navigator.removeRoute(progressRoute);
    }
  }

  /// The double-page spread grouping in effect right now, or null when the
  /// reader is on its ordinary one-page-per-view path (portrait, double-page
  /// pref off, or vertical/webtoon mode). Recomputed on demand — a single pass
  /// over the page indices, cheap enough to call from every page-turn/seek —
  /// so the page↔spread mapping in the callbacks can never drift from whatever
  /// the current build produced.
  List<List<int>>? _activeSpreads() {
    if (!mounted) return null;
    final pages = _pages;
    if (pages == null || pages.isEmpty) return null;
    final prefs = sl<ReaderPrefs>();
    if (!prefs.doublePageLandscape) return null;
    final dir = _effectiveDirection(prefs);
    if (dir == 'vertical') return null;
    if (MediaQuery.orientationOf(context) != Orientation.landscape) return null;
    return pairPages(pages.length, rtl: dir == 'rtl', wide: const {});
  }

  /// The index of the spread that contains real page [page]. Falls back to 0
  /// so a stale/out-of-range page never throws while seeking or restoring.
  int _spreadOfPage(List<List<int>> spreads, int page) {
    for (var s = 0; s < spreads.length; s++) {
      if (spreads[s].contains(page)) return s;
    }
    return 0;
  }

  /// index -> how much of that page is on screen, for the pages currently
  /// built. The webtoon page number used to be `pixels / maxExtent`, which
  /// assumes every page is the same height; they are not, so the counter
  /// stuck, jumped and skipped numbers and you could not tell whether you
  /// were reading in order. This is what is actually in front of you.
  final Map<int, double> _visible = {};

  /// Height/width of pages we've laid out, so a page that has been seen once
  /// reserves its real height on the way back. Keyed by index rather than url
  /// because the same url can legitimately repeat within a chapter.
  /// Measured page shapes, keyed by the page's URL — NOT by its index.
  ///
  /// Index keys were a bug: page 5 of this chapter and page 5 of the next one
  /// shared a key, so the map had to be thrown away on every chapter change
  /// and each chapter re-learned every height from scratch. Keyed by URL it
  /// can simply be kept, so a chapter you come back to reserves the right
  /// space on the first frame and nothing shifts as the images arrive.
  final Map<String, double> _aspect = {};

  /// True pixel size, for pages that may be tiled. [_aspect] keeps only the
  /// ratio, but a tile crop is addressed in the file's own pixels.
  final Map<String, Size> _pixelSize = {};
  final Map<String, Size> _decodedSize = {};
  final Set<String> _cropChecked = {};

  /// The on-disk file backing a page, once [PageFileCache] has one. Tiling
  /// needs a file descriptor; most pages do not start with one.
  final Map<String, String> _pageFile = {};

  /// The part of a page that is actually artwork, as fractions of the whole,
  /// for pages whose flat margins are being trimmed. Empty when "crop borders"
  /// is off, and empty for any page we could not inspect.
  ///
  /// Kept beside [_aspect] because the two must agree: the height reserved for
  /// a page is derived from the CROPPED shape, so that trimming a margin makes
  /// the page shorter rather than leaving the same hole with the art moved up
  /// inside it.
  final Map<String, ({double x, double y, double w, double h})> _crop = {};

  /// The first page's real decoded aspect, used for every page not yet seen.
  /// Measured in [_detectWebtoon] from the decoded image — NOT from the laid
  /// out widget, which before an image arrives is the placeholder, whose
  /// height came from this value in the first place.
  double? _chapterAspect;

  /// One first-page resolve per chapter, whatever the auto-webtoon pref says.
  bool _measuredFirstPage = false;

  /// Set once the next chapter's page list has been asked for, so reading
  /// back and forth across the threshold doesn't re-request it. Cleared on
  /// every chapter change.
  bool _warmedNext = false;

  /// Pages whose image has actually drawn. A page still showing its
  /// placeholder has NOT been read, however far past it the list has scrolled.
  final Set<int> _loaded = {};

  void _onVerticalScroll() {
    final pages = _pages;
    if (pages == null || pages.isEmpty || !_verticalController.hasClients) {
      return;
    }
    final pos = _verticalController.position;
    // Bottom of the list is the last page, whatever the visibility says: the
    // end-of-chapter footer rides inside the last item, so the page above it
    // can still be the most visible one there — and a chapter that never
    // reaches its last index is never marked read, so it never scrobbles.
    final current =
        verticalPageIndex(
          atBottom: pos.pixels >= pos.maxScrollExtent - 8,
          lastPageLoaded: _loaded.contains(pages.length - 1),
          pageCount: pages.length,
          visible: _visible,
        ) ??
        _estimateOrKeep(pos, pages.length);
    if (current != _pageIndex) {
      _pageIndex = current; // notifier only — see _onPageChanged
      _followChapter(current);
      if (!_seeking) _preload(current, pages);
    }
    // Same reasoning as _onPageChanged: a slider drag also drives this via
    // ScrollController.jumpTo, and _commitSeek is the single source of
    // truth for the preload/save once the drag ends.
    if (_seeking) return;

    // Deliberately NO idle re-anchor here. Moving the anchor forward changes
    // what offset 0 means, so the frame after the rebuild renders at the old
    // offset — one page out — before the correction lands. That single bad
    // frame is a visible lurch, and measured on device it was a full page:
    //
    //   re-anchor jump: was=1961 want=-221 delta=-2182   (page height 2182)
    //
    // Its job — stopping a page above from shoving you — is done earlier and
    // better now: [_measureFromFile] and [_measureFromProvider] size a page
    // before you ever reach it, so it does not resize under you at all.

    // Throttle routine in-chapter saves to ~once/second, same as the novel
    // reader's scroll listener.
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastScrollSaveMs < 1000) return;
    _lastScrollSaveMs = now;
    _saveProgress(flush: false);
  }

  /// The scroll-derived page, or the one we already had when the strip has no
  /// extent to derive it FROM.
  ///
  /// On the first frame after a chapter loads, nothing has been laid out yet
  /// and maxScrollExtent is still 0 — and `estimateIndexFromScroll(0, 0, n)`
  /// answers `n - 1`, the LAST page (it is pinned that way by its own test, so
  /// a chapter scrolled to a zero-height bottom still counts as finished).
  ///
  /// Harmless when a scroll position was the source of truth. Not harmless now
  /// that the anchor follows `_pageIndex`: the reader took that answer, moved
  /// the anchor to the final page, and opened the chapter on its
  /// end-of-chapter card over a page that had not loaded — a black screen
  /// saying "End of Chapter 8" on page 1 of 36.
  int _estimateOrKeep(ScrollPosition pos, int pageCount) {
    final span = pos.maxScrollExtent - pos.minScrollExtent;
    if (span <= 0) return clampPageIndex(_pageIndex, pageCount);
    return estimateIndexFromScroll(
      pos.pixels - pos.minScrollExtent,
      span,
      pageCount,
    );
  }

  /// Re-derives `_pageIndex` from the live ScrollController — called from
  /// [dispose] only, and only meaningful in vertical mode (paged mode keeps
  /// `_pageIndex` current via [_onPageChanged] on every settled page turn).
  /// MUST run before `_verticalController.dispose()`.
  void _captureFinalVerticalIndex() {
    final pages = _pages;
    if (pages == null || pages.isEmpty || !_verticalController.hasClients) {
      return;
    }
    final pos = _verticalController.position;
    _pageIndex =
        verticalPageIndex(
          atBottom: pos.pixels >= pos.maxScrollExtent - 8,
          lastPageLoaded: _loaded.contains(pages.length - 1),
          pageCount: pages.length,
          visible: _visible,
        ) ??
        _estimateOrKeep(pos, pages.length);
  }

  /// Persists the current chapter's position. `ReadStore.save`/
  /// `ReadHistory.save` both already start with `if (IncognitoMode.on)
  /// return;` internally, so no extra guard belongs here — adding one would
  /// duplicate that check for no behavioral change.
  /// [complete] forces the mark to the last page regardless of where the user
  /// actually scrolled — used when they explicitly move ON to the next chapter,
  /// which is a "done with this one" signal even if they skipped the tail.
  void _saveProgress({required bool flush, bool complete = false}) {
    if (widget.peek) return; // just looking — leave saved progress alone
    final pages = _pages;
    if (pages == null || pages.isEmpty) return; // nothing loaded yet
    // The strip can hold several chapters, so progress belongs to the chapter
    // under the reading position — NOT to the strip as a whole, and not to
    // whichever chapter happened to be opened first.
    final slot = _slotAt(_pageIndex) ?? _slotAt(pages.length - 1);
    if (slot == null) return;
    final ep = _chapters[slot.chapterIdx];
    final total = slot.chapterPages;
    final pos = complete ? total - 1 : slot.pageInChapter;
    sl<ReadStore>().save(
      widget.sourceId,
      widget.showId,
      ep.id,
      pos: pos,
      total: total,
    );
    sl<ReadHistory>().save(
      ReadEntry(
        sourceId: widget.sourceId,
        showId: widget.showId,
        // Metadata link when the title has one, so the Continue Reading
        // card reopens the metadata detail like streaming cards do —
        // otherwise it reopens whichever source page the session began on.
        showUrl: preferredHistoryUrl(
          ProviderType.manga,
          malId: widget.malId,
          showId: widget.showId,
          showUrl: widget.showUrl,
        ),
        title: widget.showTitle,
        cover: widget.cover,
        chapterId: ep.id,
        chapterNumber: ep.number,
        chapterUrl: ep.url,
        pos: pos,
        total: total,
        updatedMs: DateTime.now().millisecondsSinceEpoch,
        type: ProviderType.manga,
      ),
      flush: flush,
    );
    if (sl<ReadStore>().finished(widget.sourceId, widget.showId, ep.id)) {
      _maybeScrobble(ep);
    }
  }

  /// Chapter scrobble on completion — mirrors player_controller.dart's
  /// _maybeScrobble guard structure exactly (TrackerHub registration check,
  /// a dedupe set, then TrackerHub.scrobble). TrackerHub already gates
  /// incognito internally, so no extra check belongs here.
  void _maybeScrobble(Episode ep) {
    if (_scrobbled.contains(ep.id)) return;
    final n = ep.number;
    if (n == null || n <= 0 || n != n.truncateToDouble()) return;
    if (!sl.isRegistered<TrackerHub>()) return;
    _scrobbled.add(ep.id);
    sl<TrackerHub>().scrobble(
      malId: widget.malId,
      title: widget.showTitle,
      episode: n.toInt(),
      kind: MediaKind.manga,
    );
  }

  void _flushProgress() => _saveProgress(flush: true);

  void _goToChapter(int? newIndex) {
    if (newIndex == null || newIndex < 0 || newIndex >= _chapters.length) {
      return;
    }
    if (newIndex == _index) return;
    // The next chapter starts at the top with nothing laid out yet; carrying a
    // live auto-scroll across would race the load and creep through a blank.
    _autoScroll.stop();
    // Moving ON to a later chapter means the user is done with this one — mark
    // it read and let it scrobble even if they never scrolled the tail (the
    // context.l10n.nextChapter2 footer button is the common path). Going BACKWARDS is
    // not completion, so it just saves the real position.
    _saveProgress(flush: true, complete: newIndex > _index);
    _cancelDoubleTapZoom();
    for (final c in _zoomControllers.values) {
      c.dispose();
    }
    _zoomControllers.clear();
    _pagedPointerPositions.clear();
    _pagedGestureStartPosition = null;
    _pagedGestureController = null;
    _pagedPinchStart = null;
    _pagedPanStart = null;
    setState(() {
      _index = newIndex;
      _pages = null;
      // Shapes and visibility belong to the chapter that was open.
      _visible.clear();
      _loaded.clear();
      _chapterAspect = null;
      _measuredFirstPage = false;
      _error = null;
      _looksLikeWebtoon = null;
      _warmedNext = false;
      _pageIndex = 0;
      // Back to the top, or the next chapter opens centred on the page number
      // the last one was left on.
      _anchorIndex = 0;
      _centerKey = const ValueKey('manga-center-0');
      _lastScrollSaveMs = 0;
      // A new chapter starts un-zoomed — don't carry the last one's pinch over.
      _wScale = 1.0;
      _wOffset = Offset.zero;
      _wZooming = false;
      _pagedPinchActive = false;
      _pagedZoomed = false;
    });
    _load();
  }

  /// Slider drag tick — just moves the visible page and updates the label.
  /// Preloading and progress-saving are deferred to [_commitSeek]
  /// (`onChangeEnd`): dragging across a long chapter fires this on every
  /// tick, and doing the image-fetch/Hive-write work there would queue
  /// hundreds of preload requests for one drag.
  void _seekToPage(int page) {
    final pages = _pages;
    if (pages == null || pages.isEmpty) return;
    final clamped = clampPageIndex(page, pages.length);
    setState(() => _pageIndex = clamped);
    if (_pageController.hasClients) {
      // The slider seeks in real page numbers; map to the containing spread
      // when the double-page view is active.
      final spreads = _activeSpreads();
      _pageController.jumpToPage(
        spreads == null ? clamped : _spreadOfPage(spreads, clamped),
      );
    }
    if (pages.length > 1) _anchorToPage(clamped);
  }

  /// Slider drag settled — preload around the page it landed on and persist
  /// it, exactly once per drag. Clears [_seeking] first so this is the only
  /// preload/save that fires for the whole drag.
  void _commitSeek(int page) {
    _seeking = false;
    final pages = _pages;
    if (pages == null || pages.isEmpty) return;
    final clamped = clampPageIndex(page, pages.length);
    _preload(clamped, pages);
    _saveProgress(flush: false);
  }

  void _toggleChrome() => setState(() => _chromeVisible = !_chromeVisible);

  /// The direction this chapter is actually shown with, in priority order:
  /// this series' own override (set from the settings sheet's Direction
  /// chips), then auto-webtoon if the chapter turned out to be a long strip,
  /// then the global `prefs.direction`. An explicit per-series choice wins —
  /// auto never second-guesses one.
  ///
  /// Called from build() and a handful of callbacks, so it only ever reads
  /// state that's already computed — see [_detectWebtoon] for the work.
  ///
  /// The `isRegistered` guard matters for tests: most build this reader with
  /// a GetIt that never registers `ReaderOverrideStore`, and this simply
  /// falls back to the global pref there rather than throwing — same fallback
  /// the app itself would never need, since the injector always registers it.
  String _effectiveDirection(ReaderPrefs prefs) {
    final override = sl.isRegistered<ReaderOverrideStore>()
        ? sl<ReaderOverrideStore>().modeOverride(widget.sourceId, widget.showId)
        : null;
    if (override != null) return override;
    if (prefs.autoWebtoon && _looksLikeWebtoon == true) return 'vertical';
    return prefs.direction;
  }

  /// Same idea as [_effectiveDirection], for fit.
  String _effectiveFit(ReaderPrefs prefs) =>
      sl.isRegistered<ReaderOverrideStore>()
      ? sl<ReaderOverrideStore>().effectiveFit(
          widget.sourceId,
          widget.showId,
          prefs,
        )
      : prefs.fitMode;

  /// Best-effort continuity when the direction pref changes mid-chapter from
  /// the settings sheet: jumps whichever view becomes active to the page the
  /// reader was already on, instead of snapping back to the top.
  void _syncControllersAfterDirectionChange() {
    final pages = _pages;
    if (pages == null || pages.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_pageController.hasClients) {
        // Reused when the double-page toggle flips too (itemCount goes
        // page-count↔spread-count under the same controller): re-anchor on the
        // spread holding the current page instead of trusting the stale index.
        final spreads = _activeSpreads();
        _pageController.jumpToPage(
          spreads == null ? _pageIndex : _spreadOfPage(spreads, _pageIndex),
        );
      }
      if (pages.length > 1) _anchorToPage(_pageIndex);
    });
  }

  /// Run whatever the current reading mode's tap zones say for a tap at
  /// [global].
  ///
  /// Screen coordinates on purpose: in webtoon mode the tap lands on a page
  /// widget that can be several screens tall, so a position local to that
  /// widget says nothing about where on the SCREEN the finger went. Zones are
  /// normalised, so this is the one measurement that works in every mode.
  void _dispatchTap(Offset global) {
    final size = MediaQuery.sizeOf(context);
    if (size.width <= 0 || size.height <= 0) return;
    final prefs = sl<ReaderPrefs>();
    final mode = _effectiveDirection(prefs);
    final layout = prefs.tapZonesForMode(mode);
    final action = layout.actionAt(
      Offset(
        (global.dx / size.width).clamp(0.0, 1.0),
        (global.dy / size.height).clamp(0.0, 1.0),
      ),
      rtl: mode == 'rtl',
    );
    _runReaderAction(action);
  }

  void _runReaderAction(ReaderAction action) {
    const dur = Duration(milliseconds: 200);
    switch (action) {
      case ReaderAction.none:
        return;
      case ReaderAction.toggleMenu:
        _toggleChrome();
      case ReaderAction.nextPage:
        _pageController.nextPage(duration: dur, curve: Curves.easeOut);
      case ReaderAction.prevPage:
        _pageController.previousPage(duration: dur, curve: Curves.easeOut);
      case ReaderAction.scrollUp:
        _scrollStrip(-1);
      case ReaderAction.scrollDown:
        _scrollStrip(1);
      case ReaderAction.nextChapter:
        _goToChapter(_nextIndex);
      case ReaderAction.prevChapter:
        _goToChapter(_prevIndex);
    }
  }

  /// One screenful, less a sliver of overlap so the line you were on is still
  /// visible after the jump.
  void _scrollStrip(int direction) {
    if (!_verticalController.hasClients) return;
    final pos = _verticalController.position;
    final step = pos.viewportDimension * 0.85 * direction;
    _verticalController.animateTo(
      (pos.pixels + step).clamp(pos.minScrollExtent, pos.maxScrollExtent),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _toggleZoom(TransformationController ctrl) {
    _cancelDoubleTapZoom();
    if (ctrl.value.getMaxScaleOnAxis() > 1.01) {
      _animateDoubleTapZoom(ctrl.value, Matrix4.identity(), controller: ctrl);
      return;
    }
    final pos = _lastDoubleTapPos;
    late final Matrix4 target;
    if (pos == null) {
      target = Matrix4.identity()..scaleByDouble(2.0, 2.0, 2.0, 1.0);
    } else {
      target = Matrix4.identity()
        ..translateByDouble(-pos.dx, -pos.dy, 0, 1.0)
        ..scaleByDouble(2.0, 2.0, 2.0, 1.0);
    }
    if (mounted && !_pagedZoomed) setState(() => _pagedZoomed = true);
    _animateDoubleTapZoom(ctrl.value, target, controller: ctrl);
  }

  void _animateDoubleTapZoom(
    Matrix4 begin,
    Matrix4 end, {
    TransformationController? controller,
  }) {
    _animatedZoomTarget = controller;
    _doubleTapZoomAnimation = Matrix4Tween(begin: Matrix4.copy(begin), end: end)
        .chain(CurveTween(curve: Curves.easeInOutCubic))
        .animate(_doubleTapZoomController);
    _doubleTapZoomController
      ..value = 0
      ..forward();
  }

  void _tickDoubleTapZoom() {
    final ctrl = _animatedZoomTarget;
    final animation = _doubleTapZoomAnimation;
    if (animation == null) return;
    if (ctrl == null) {
      final transform = animation.value;
      if (_doubleTapZoomController.isCompleted) {
        _doubleTapZoomAnimation = null;
      }
      _setWebtoonTransform(transform);
      return;
    }
    final tracked = _zoomControllers.values.any(
      (candidate) => identical(candidate, ctrl),
    );
    if (!tracked) {
      _cancelDoubleTapZoom();
      return;
    }

    ctrl.value = animation.value;
    if (!_doubleTapZoomController.isCompleted) return;

    _animatedZoomTarget = null;
    _doubleTapZoomAnimation = null;
    final remainsZoomed = ctrl.value.getMaxScaleOnAxis() > 1.01;
    if (mounted && _pagedZoomed != remainsZoomed) {
      setState(() => _pagedZoomed = remainsZoomed);
    }
  }

  void _cancelDoubleTapZoom([TransformationController? ctrl]) {
    if (ctrl != null && !identical(ctrl, _animatedZoomTarget)) return;
    _doubleTapZoomController.stop();
    _animatedZoomTarget = null;
    _doubleTapZoomAnimation = null;
  }

  @override
  Widget build(BuildContext context) {
    final prefs = sl<ReaderPrefs>();
    final pageTotal = _activeSpreads()?.length ?? _pages?.length ?? 0;
    return Scaffold(
      backgroundColor: readerBgColor(prefs.mangaBackground),
      body: Stack(
        children: [
          Positioned.fill(
            child: NotificationListener<ScrollNotification>(
              // ScrollUpdate covers drags, flings and programmatic moves
              // in both modes. Bubbles up from the deep PageView/ListView
              // — returning false so nothing else is affected.
              onNotification: (n) {
                if (n is ScrollUpdateNotification) _scrollTickVN.value++;
                return false;
              },
              child: _buildBody(prefs),
            ),
          ),
          // Both bars stay in the tree at all times now (an AnimatedOpacity
          // fade instead of the old conditional if (_chromeVisible) build) so
          // the fade can actually animate — see the IgnorePointer below for
          // why that doesn't let a hidden bar eat page taps.
          _buildTopBar(),
          _buildBottomBar(),
          // Mihon-style page pill ("08/26"): pops up on every page turn in
          // both modes and fades 1.5s after the last one. Hidden while the
          // chrome (which carries its own counter) is up.
          if (prefs.showPageNumber)
            _ScrollPagePill(
              key: const ValueKey('reader-scroll-page-number'),
              pageIndex: _pageIndexVN,
              activity: _scrollTickVN,
              total: pageTotal,
              visible: !_chromeVisible,
            ),
          if (_showFloatingMangaTranslation &&
              _pages != null &&
              _pages!.isNotEmpty)
            _buildFloatingMangaTranslationControl(),
          if (prefs.autoScrollButton)
            ReaderAutoScrollButton(
              autoScroll: _autoScroll,
              onTap: _openAutoScrollSheet,
              initialX: prefs.autoScrollButtonX,
              initialY: prefs.autoScrollButtonY,
              onMoved: prefs.setAutoScrollButtonPos,
            ),
        ],
      ),
    );
  }

  /// Volume-key paging, driven by the native `dispatchKeyEvent` hook (see
  /// [VolumeKeys] for why it can't be done in Dart).
  ///
  /// Down = forward by default; the invert pref swaps that. Vertical/webtoon
  /// mode scrolls a viewport instead of stepping pages, so the keys nudge the
  /// strip rather than doing nothing.
  void _onVolumeKey(bool up) {
    if (!mounted) return;
    final prefs = sl<ReaderPrefs>();
    final forward = up == prefs.invertVolumeKeys;

    if (_effectiveDirection(prefs) == 'vertical') {
      if (!_verticalController.hasClients) return;
      final page = _verticalController.position.viewportDimension * 0.85;
      final pos = _verticalController.position;
      final target = (_verticalController.offset + (forward ? page : -page))
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      _verticalController.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
      return;
    }

    // Same controller calls a tap makes, so paging, progress saving and the
    // last-page next-chapter overlay all behave identically either way.
    const dur = Duration(milliseconds: 180);
    if (forward) {
      _pageController.nextPage(duration: dur, curve: Curves.easeOut);
    } else {
      _pageController.previousPage(duration: dur, curve: Curves.easeOut);
    }
  }

  /// Re-applies the volume-key pref — called on init and whenever the settings
  /// sheet changes it, so toggling it takes effect without leaving the reader.
  void _syncVolumeKeys() {
    if (sl<ReaderPrefs>().volumeKeyPaging) {
      VolumeKeys.enable(_onVolumeKey);
    } else {
      VolumeKeys.disable();
    }
  }

  /// Display name for a neighbouring chapter, for the pull indicator. Null
  /// when the index is out of range, which the indicator treats as "no label".
  String? _chapterLabel(int? i) {
    if (i == null || i < 0 || i >= _chapters.length) return null;
    final t = _chapters[i].title.trim();
    return t.isNotEmpty ? t : 'Chapter ${chapterNumberLabel(_chapters, i)}';
  }

  Widget _buildBody(ReaderPrefs prefs) {
    if (_loading) {
      // A spinner and the chapter's name, and nothing else.
      //
      // This used to draw a full screen of shimmering page slots. The problem
      // was that they looked EXACTLY like the placeholder a real page shows
      // while its image downloads — so you couldn't tell "the chapter list is
      // still being fetched" from "page 3 is still coming", and the whole
      // thing read as one long loading screen you were never getting out of.
      //
      // The two states are now different on sight: a spinner means the chapter
      // hasn't arrived, a shimmering slot with a page number on it means that
      // page hasn't. Reopening a chapter usually skips this entirely now —
      // see SourceRepository's page-list cache.
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleChrome,
        child: _ChapterLoadingBar(label: _chapterLabel(_index)),
      );
    }
    if (_error != null) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleChrome,
        child: _buildError(),
      );
    }
    final pages = _pages;
    if (pages == null || pages.isEmpty) {
      // A source answering with an EMPTY list isn't an exception, so this
      // never set _error and the reader drew an empty box: a black screen with
      // no message and no way out. Opening the same chapter again often works,
      // which is exactly what the retry button does.
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleChrome,
        child: _buildMessage(kChapterLoadFailedMessage),
      );
    }
    final direction = _effectiveDirection(prefs);
    // Touching PAUSES auto-scroll; lifting resumes it after a short grace.
    // The first version stopped it outright on any drag, so nudging the page
    // to re-read a line killed the whole thing and you had to go and switch it
    // back on. Listener rather than scroll notifications: this needs to know
    // about a finger resting on the page, not only one that moved it.
    Widget content = Listener(
      onPointerDown: (_) => _autoScroll.pauseForTouch(),
      onPointerUp: (_) => _autoScroll.resumeAfterTouch(),
      onPointerCancel: (_) => _autoScroll.resumeAfterTouch(),
      child: ReaderPullChapter(
        enabled: prefs.overscrollChapter,
        // Past the END OF THE STRIP, not past the chapter being read. The
        // strip can already hold the next chapter or two, so pulling at its
        // bottom means "the one after everything loaded" — offering the one
        // after the CURRENT chapter would have jumped backwards into pages
        // already sitting below.
        hasPrev: _prevIndex != null,
        hasNext: _afterStrip != null,
        prevLabel: _chapterLabel(_prevIndex),
        nextLabel: _chapterLabel(_afterStrip),
        onChangeChapter: (d) => _goToChapter(d > 0 ? _afterStrip : _prevIndex),
        child: direction == 'vertical'
            ? _buildVertical(pages)
            : _buildPaged(pages, direction),
      ),
    );
    if (!_stripReady) {
      content = Stack(
        children: [
          content,
          Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(
                color: readerBgColor(prefs.mangaBackground),
                child: _ChapterLoadingBar(label: _chapterLabel(_index)),
              ),
            ),
          ),
        ],
      );
    }
    // Only wrap in ColorFiltered when a filter is actually chosen — 'none'
    // (the default) must leave this widget out of the tree entirely so the
    // default reading path is byte-for-byte what it was before this feature.
    // A custom tint wins over the preset when both are set.
    final colorFilter = prefs.customColorFilter
        ? ColorFilter.mode(
            Color(prefs.customFilterColor),
            readerCustomBlendMode(prefs.customFilterBlend),
          )
        : readerColorFilter(prefs.colorFilter);
    if (colorFilter != null) {
      content = ColorFiltered(colorFilter: colorFilter, child: content);
    }
    return Stack(
      children: [
        Positioned.fill(child: content),

        // _pageIndex no longer setState()s on every page/scroll tick (see
        // _pageIndexVN), so the overlay has to watch it directly to still
        // appear/disappear exactly at the last page, same as before.
      ],
    );
  }

  /// One extra swipeable page after the last, when there's a chapter to go to.
  /// The old floating context.l10n.nextChapter button sat on top of the artwork; this
  /// gets out of the way instead. Webtoon does the same thing with a footer
  /// under the strip.
  bool get _hasTransitionPage => _index < _chapters.length - 1;

  Widget _buildPaged(List<PageImage> pages, String direction) {
    final spreads = _activeSpreads();
    final extra = _hasTransitionPage ? 1 : 0;
    if (spreads == null) {
      return _pagedGestureLayer(
        PaperTurnPager(
          pageViewKey: const ValueKey('manga-pageview'),
          controller: _pageController,
          enabled: sl<ReaderPrefs>().paperPageTurn &&
              !MediaQuery.disableAnimationsOf(context),
          reverse: direction == 'rtl',
          physics: _lockPagedScroll ? const _PagedPinchLockPhysics() : null,
          pageCount: pages.length,
          itemCount: pages.length + extra,
          onPageChanged: _onPageChanged,
          itemBuilder: (context, index) => index >= pages.length
              ? _chapterEndPage()
              : _pagedItem(pages[index], index),
        ),
      );
    }
    // Double-page landscape: each PageView page is a spread. `onPageChanged`
    // still maps the spread index back to a real page (see there).
    return _pagedGestureLayer(
      PageView.builder(
        key: const ValueKey('manga-pageview'),
        controller: _pageController,
        reverse: direction == 'rtl',
        physics: _lockPagedScroll ? const _PagedPinchLockPhysics() : null,
        itemCount: spreads.length + extra,
        onPageChanged: _onPageChanged,
        itemBuilder: (context, index) => index >= spreads.length
            ? _chapterEndPage()
            : _spreadItem(spreads[index], pages),
      ),
    );
  }

  Widget _pagedGestureLayer(Widget pageView) => SizedBox.expand(
    key: _pagedViewportKey,
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPagedPointerDown,
      onPointerMove: _onPagedPointerMove,
      onPointerUp: _onPagedPointerEnd,
      onPointerCancel: _onPagedPointerEnd,
      child: pageView,
    ),
  );

  void _capturePagedGestureStart() {
    _pagedGestureStartPosition = _pageController.hasClients
        ? _pageController.page?.round()
        : null;
  }

  void _onPagedItemPointerDown(
    TransformationController controller,
    Size viewport,
    PointerDownEvent event,
  ) {
    if (event.kind != PointerDeviceKind.touch) return;
    _cancelDoubleTapZoom(controller);

    final viewportObject = _pagedViewportKey.currentContext?.findRenderObject();
    final viewportPosition = viewportObject is RenderBox
        ? viewportObject.globalToLocal(event.position)
        : event.localPosition;
    if (_pagedPointerPositions.isEmpty) _capturePagedGestureStart();
    _pagedPointerPositions[event.pointer] = viewportPosition;

    if (_pagedGestureController == null) {
      _pagedGestureController = controller;
      _pagedGestureViewport = viewport;
      _pagedGestureViewportOrigin = viewportPosition - event.localPosition;
      final zoomed = controller.value.getMaxScaleOnAxis() > 1.01;
      if (zoomed != _pagedZoomed) {
        setState(() => _pagedZoomed = zoomed);
      }
    }

    _tryBeginPagedPinch();
    _tryBeginPagedPan();
  }

  void _onPagedPointerDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.touch) return;
    if (_pagedPointerPositions.isEmpty) _capturePagedGestureStart();
    _pagedPointerPositions[event.pointer] = event.localPosition;
    _tryBeginPagedPinch();
    _tryBeginPagedPan();
  }

  void _onPagedPointerMove(PointerMoveEvent event) {
    if (event.kind != PointerDeviceKind.touch ||
        !_pagedPointerPositions.containsKey(event.pointer)) {
      return;
    }
    _pagedPointerPositions[event.pointer] = event.localPosition;
    if (_pagedPointerPositions.length >= 2) {
      _tryBeginPagedPinch();
      _updatePagedPinch();
    } else {
      _tryBeginPagedPan();
      _updatePagedPan();
    }
  }

  void _onPagedPointerEnd(PointerEvent event) {
    if (event.kind != PointerDeviceKind.touch ||
        !_pagedPointerPositions.containsKey(event.pointer)) {
      return;
    }
    _pagedPointerPositions.remove(event.pointer);
    if (_pagedPinchActive && _pagedPointerPositions.length < 2) {
      final scale = _pagedGestureController?.value.getMaxScaleOnAxis() ?? 1.0;
      setState(() {
        _pagedPinchActive = false;
        _pagedZoomed = scale > 1.01;
      });
      _pagedPinchStart = null;
      _pagedPanStart = null;
      _tryBeginPagedPan();
    }
    if (_pagedPointerPositions.isEmpty) {
      _pagedGestureStartPosition = null;
      _pagedGestureController = null;
      _pagedGestureViewport = Size.zero;
      _pagedGestureViewportOrigin = Offset.zero;
      _pagedPinchStart = null;
      _pagedPanStart = null;
    }
  }

  void _tryBeginPagedPinch() {
    if (_pagedPinchActive ||
        _pagedPointerPositions.length < 2 ||
        _pagedGestureController == null) {
      return;
    }
    final points = _pagedPointerPositions.values.take(2).toList();
    final first = points[0] - _pagedGestureViewportOrigin;
    final second = points[1] - _pagedGestureViewportOrigin;
    final span = (first - second).distance;
    if (span <= 0) return;

    final focal = (first + second) / 2;
    final controller = _pagedGestureController!;
    _pagedPinchStart = _PagedPinchStart(
      scale: controller.value.getMaxScaleOnAxis(),
      span: span,
      focalScene: controller.toScene(focal),
      viewport: _pagedGestureViewport,
    );
    _pagedPanStart = null;
    setState(() => _pagedPinchActive = true);

    final startPosition = _pagedGestureStartPosition;
    if (startPosition != null && _pageController.hasClients) {
      final currentPosition = _pageController.page;
      if (currentPosition == null ||
          (currentPosition - startPosition).abs() > 0.001) {
        // A drag may already have moved the current page partway through the
        // viewport. Return to the page where finger one began before scaling.
        _pageController.jumpToPage(startPosition);
      }
    }
  }

  void _tryBeginPagedPan() {
    final controller = _pagedGestureController;
    if (_pagedPanStart != null ||
        _pagedPinchActive ||
        _pagedPointerPositions.length != 1 ||
        !_pagedZoomed ||
        controller == null) {
      return;
    }
    final pointer = _pagedPointerPositions.entries.first;
    final position = pointer.value - _pagedGestureViewportOrigin;
    final matrix = controller.value;
    _pagedPanStart = _PagedPanStart(
      pointer: position,
      translation: Offset(matrix.storage[12], matrix.storage[13]),
    );
  }

  void _updatePagedPinch() {
    final controller = _pagedGestureController;
    final start = _pagedPinchStart;
    if (controller == null ||
        start == null ||
        _pagedPointerPositions.length < 2) {
      return;
    }
    final points = _pagedPointerPositions.values.take(2).toList();
    final first = points[0] - _pagedGestureViewportOrigin;
    final second = points[1] - _pagedGestureViewportOrigin;
    final span = (first - second).distance;
    final scale = (start.scale * span / start.span).clamp(1.0, 4.0).toDouble();
    final focal = (first + second) / 2;
    final translation = _clampPagedTranslation(
      focal - start.focalScene * scale,
      start.viewport,
      scale,
    );
    controller.value = Matrix4.identity()
      ..translateByDouble(translation.dx, translation.dy, 0, 1.0)
      ..scaleByDouble(scale, scale, scale, 1.0);
  }

  void _updatePagedPan() {
    final controller = _pagedGestureController;
    final start = _pagedPanStart;
    if (controller == null ||
        start == null ||
        _pagedPointerPositions.length != 1) {
      return;
    }
    final scale = controller.value.getMaxScaleOnAxis();
    if (scale <= 1.01) return;
    final pointer =
        _pagedPointerPositions.values.first - _pagedGestureViewportOrigin;
    final translation = _clampPagedTranslation(
      start.translation + pointer - start.pointer,
      _pagedGestureViewport,
      scale,
    );
    controller.value = Matrix4.identity()
      ..translateByDouble(translation.dx, translation.dy, 0, 1.0)
      ..scaleByDouble(scale, scale, scale, 1.0);
  }

  Offset _clampPagedTranslation(
    Offset translation,
    Size viewport,
    double scale,
  ) {
    if (scale <= 1.0) return Offset.zero;
    return Offset(
      translation.dx.clamp(viewport.width * (1 - scale), 0.0).toDouble(),
      translation.dy.clamp(viewport.height * (1 - scale), 0.0).toDouble(),
    );
  }

  /// Full-screen end-of-chapter page, same card the webtoon strip ends with.
  Widget _chapterEndPage() =>
      Center(child: SingleChildScrollView(child: _chapterEndFooter(_index)));

  /// One PageView page in double-page mode: a lone page renders exactly like
  /// the single-page path, a two-page spread lays the two page images side by
  /// side. Reusing [_pagedItem] per side keeps each page's own fit, pinch-zoom,
  /// RepaintBoundary, decode width and tap zones (a tap still turns a whole
  /// spread — the tap advances the PageController one page, i.e. one spread).
  Widget _spreadItem(List<int> spread, List<PageImage> pages) {
    if (spread.length == 1) {
      return _pagedItem(pages[spread.first], spread.first);
    }
    return Row(
      children: [
        for (final i in spread) Expanded(child: _pagedItem(pages[i], i)),
      ],
    );
  }

  Widget _fitCroppedPage(Widget image, String url, BoxFit fit) {
    final crop = sl<ReaderPrefs>().cropBorders ? _crop[url] : null;
    final size = _decodedSize[url];
    if (crop == null || size == null) return image;
    return FittedBox(
      fit: fit,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: size.width * crop.w,
        height: size.height * crop.h,
        child: ClipRect(
          child: Stack(
            children: [
              Positioned(
                left: -size.width * crop.x,
                top: -size.height * crop.y,
                width: size.width,
                height: size.height,
                child: image,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Webtoon pinch-zoom. The strip stays a lazy `ListView.builder` (one-finger
  /// scroll, controller, mark-read-on-bottom all untouched); zoom rides on top
  /// of it via a [_TwoFingerScaleRecognizer] that only enters the play once a
  /// *second* finger lands. That's the whole fix: the old
  /// `InteractiveViewer(panEnabled:false)` sat above the ListView and lost the
  /// gesture arena — the Scrollable's own vertical-drag recognizer claimed any
  /// two-finger gesture that carried the slightest net drag before the scale
  /// recognizer could, so the pinch never fired. This recognizer instead grabs
  /// the arena the instant the 2nd pointer goes down, before the drag
  /// recognizer can cross its slop, so the pinch reliably wins while a lone
  /// finger is still left entirely to the ListView.
  ///
  /// The scale/offset it produces feed a `Transform` wrapping the list, and the
  /// list is frozen ([NeverScrollableScrollPhysics]) only while a pinch is
  /// live so it can't scroll out from under the zoom. Two-finger drag pans a
  /// zoomed strip sideways; the offset is clamped so the content can't be
  /// pushed past its own edges.
  Widget _buildVertical(List<PageImage> pages) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        return RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            DoubleTapGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  DoubleTapGestureRecognizer
                >(() => DoubleTapGestureRecognizer(), (r) {
                  r.onDoubleTapDown = (d) =>
                      _lastDoubleTapPos = d.localPosition;
                  r.onDoubleTap = () => _toggleWebtoonZoom(viewport);
                }),
            _TwoFingerScaleRecognizer:
                GestureRecognizerFactoryWithHandlers<_TwoFingerScaleRecognizer>(
                  () => _TwoFingerScaleRecognizer(),
                  (r) {
                    r.onStart = _onWebtoonScaleStart;
                    r.onUpdate = (d) => _onWebtoonScaleUpdate(d, viewport);
                    r.onEnd = _onWebtoonScaleEnd;
                  },
                ),
          },
          child: Transform(
            transform: _webtoonTransform(_wScale, _wOffset),
            // Two slivers around [_anchorIndex] rather than one flat list.
            // Everything before the centre key lays out UPWARD into negative
            // offsets, so offset 0 is always the top of the anchor page and a
            // page above it finishing its decode — changing height — extends
            // the strip upward instead of shoving the page being read.
            //
            // A plain ListView pinned the viewport to a pixel offset computed
            // from placeholder heights, so every real height that arrived
            // moved the content under the reader. That is the scrambling.
            child: CustomScrollView(
              key: const ValueKey('manga-listview'),
              controller: _verticalController,
              center: _centerKey,
              physics: _wZooming ? const NeverScrollableScrollPhysics() : null,
              // Build and decode well past the viewport. Flutter's default is
              // 250 logical pixels, which on a strip whose pages run THOUSANDS
              // of pixels tall means a page only starts decoding as its top
              // edge arrives — so it arrives blank and fills in late, which is
              // what "pages don't load properly" is.
              //
              // Three quarters of a viewport in each direction — the same
              // reserve the reference Android readers use, for the same
              // reason. Bigger is not better: every laid-out page holds a
              // decoded bitmap, and this reader already fights the image
              // cache (see [_preload]).
              scrollCacheExtent: const ScrollCacheExtent.viewport(0.75),
              slivers: [
                // Pages above the anchor, nearest first — a sliver before the
                // centre is built in reverse, so item 0 here is the page
                // directly above the anchor.
                // Wrap-content, NOT a declared extent.
                //
                // Declaring each page's height let the sliver size the strip
                // without building it, which fixed a collapse — but it forces
                // every child to the height it was promised, and any page
                // whose promise was wrong drew with black around it. A page
                // with no measured aspect of its own falls back to the
                // CHAPTER's aspect, so every page shorter than page one got a
                // black band: caught on device with a speech bubble sliced in
                // half, the same letters continuing below the gap.
                //
                // A page is now exactly as tall as its image, which is the one
                // arrangement in which a gap cannot happen.
                SliverList.builder(
                  itemCount: _anchorIndex,
                  itemBuilder: (context, i) =>
                      _verticalStripItem(context, pages, _anchorIndex - 1 - i),
                ),
                SliverList.builder(
                  key: _centerKey,
                  itemCount: pages.length - _anchorIndex,
                  itemBuilder: (context, i) =>
                      _verticalStripItem(context, pages, _anchorIndex + i),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// One page of the webtoon strip, by ABSOLUTE page index — shared by both
  /// slivers so a page builds identically whichever side of the anchor it
  /// falls on.
  ///
  /// The end-of-chapter footer rides along INSIDE the last item rather than
  /// being an extra one, so the item count stays == the page count and the
  /// slider's page mapping needs no adjustment for a phantom page.
  Widget _verticalStripItem(
    BuildContext context,
    List<PageImage> pages,
    int index,
  ) {
    // The transition card rides with the LAST page of each chapter — which,
    // in a strip that holds several chapters, happens more than once. Its
    // height is declared in [_extentOf] so nothing is clipped.
    final page = _verticalItem(context, pages[index], index);
    final slot = _slotAt(index);
    final body = (slot?.isChapterEnd ?? false)
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [page, _chapterEndFooter(slot!.chapterIdx)],
          )
        : page;
    // What the page counter reads. Cheap — the detector only fires when a
    // page's visible fraction actually changes.
    return VisibilityDetector(
      key: ValueKey('manga-page-$index'),
      onVisibilityChanged: (info) {
        if (!mounted) return;
        if (info.visibleFraction <= 0) {
          _visible.remove(index);
        } else {
          _visible[index] = info.visibleFraction;
        }
        // Learn the page's real shape from the same callback, so scrolling
        // back reserves what it actually takes.
        //
        // Only once the image has DRAWN. Before that the item is the
        // placeholder, whose height was computed from the aspect — measuring
        // it reads back our own guess and locks it in. The chapter-wide
        // aspect comes from the decoded first page instead (see
        // _detectWebtoon).
        //
        if (!_loaded.contains(index)) return;
        final size = info.size;
        if (size.width <= 0 || size.height <= 0) return;
        _aspect[pages[index].url] = size.height / size.width;
      },
      child: body,
    );
  }

  /// Holds the chapter's spinner over the strip until the strip is actually
  /// worth looking at.
  ///
  /// For a frame or two after the pages arrive, nothing has been laid out and
  /// maxScrollExtent is still 0 — measured on device, exactly that. With no
  /// extent the whole strip collapses and the LAST item surfaces, footer and
  /// all, so a chapter you just opened flashed its own "End of Chapter N" card
  /// over a page that had not loaded. On a slow source that flash lasted
  /// seconds and read as a black screen.
  ///
  /// The strip is still built and still loading underneath — this only covers
  /// it — so nothing is delayed by waiting.
  void _armStripReady() {
    _stripReadyTimer?.cancel();
    _stripReady = false;
    // Whichever comes first: the first page drawn, or a short grace period so
    // a source that never answers cannot leave a spinner up forever.
    _stripReadyTimer = Timer.periodic(const Duration(milliseconds: 50), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      final laid =
          _verticalController.hasClients &&
          _verticalController.position.maxScrollExtent > 0;
      if (laid || _loaded.contains(0) || t.tick > 24) {
        t.cancel();
        _stripReadyTimer = null;
        setState(() => _stripReady = true);
      }
    });
  }

  /// Re-centres the strip on [index]. This is what replaces a `jumpTo` in
  /// webtoon mode.
  ///
  /// The anchor is structural — it decides which sliver a page is built into —
  /// so moving it is a setState, and the offset is zeroed on the next frame
  /// because offset 0 means "top of the anchor page" under the new layout.
  /// Unlike a pixel jump this needs no page heights, so it is exact on a
  /// chapter where nothing has loaded yet.
  void _anchorToPage(int index) {
    final target = index < 0 ? 0 : index;
    if (_anchorIndex != target) {
      setState(() {
        _anchorIndex = target;
        _centerKey = ValueKey('manga-center-$target');
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_verticalController.hasClients) return;
      _verticalController.jumpTo(0);
    });
  }

  Matrix4 _webtoonTransform(double scale, Offset offset) => Matrix4.identity()
    ..translateByDouble(offset.dx, offset.dy, 0, 1.0)
    ..scaleByDouble(scale, scale, 1.0, 1.0);

  void _setWebtoonTransform(Matrix4 transform) {
    final translation = transform.getTranslation();
    setState(() {
      _wScale = transform.getMaxScaleOnAxis();
      _wOffset = Offset(translation.x, translation.y);
    });
  }

  void _toggleWebtoonZoom(Size viewport) {
    if (_wZooming) return;
    final scale = _wScale > 1.01 ? 1.0 : 2.0;
    final point = _lastDoubleTapPos ?? viewport.center(Offset.zero);
    final childPoint = (point - _wOffset) / _wScale;
    final offset = _clampWebtoonOffset(
      point - childPoint * scale,
      viewport,
      scale,
    );
    final target = _webtoonTransform(scale, offset);
    _cancelDoubleTapZoom();
    if (MediaQuery.disableAnimationsOf(context)) {
      _setWebtoonTransform(target);
      return;
    }
    _animateDoubleTapZoom(_webtoonTransform(_wScale, _wOffset), target);
  }

  Offset _clampWebtoonOffset(Offset offset, Size viewport, double scale) =>
      Offset(
        offset.dx.clamp(viewport.width * (1 - scale), 0.0),
        offset.dy.clamp(viewport.height * (1 - scale), 0.0),
      );

  void _onWebtoonScaleStart(ScaleStartDetails d) {
    _cancelDoubleTapZoom();
    _wStartScale = _wScale;
    // The child-space point currently under the focal — held fixed for the
    // gesture so the zoom stays under the fingers and a two-finger drag pans.
    _wStartFocalChild = (d.localFocalPoint - _wOffset) / _wStartScale;
    setState(() => _wZooming = true);
  }

  void _onWebtoonScaleUpdate(ScaleUpdateDetails d, Size viewport) {
    final s = (_wStartScale * d.scale).clamp(1.0, 4.0);
    // Solve the translation that keeps the grabbed child point under the
    // current focal: screen = s * child + offset.
    setState(() {
      _wScale = s;
      _wOffset = _clampWebtoonOffset(
        d.localFocalPoint - _wStartFocalChild * s,
        viewport,
        s,
      );
    });
  }

  void _onWebtoonScaleEnd(ScaleEndDetails d) {
    // Leaving _wZooming clears the hold on [_webtoonDecodeWidth], so the pages
    // on screen re-resolve at the zoomed resolution — soft during the pinch,
    // sharp the moment it settles. Same bargain a subsampling view makes.
    setState(() => _wZooming = false);
  }

  /// Bounds `_zoomControllers` so a long chapter doesn't retain one
  /// `TransformationController` per page ever visited (they're only ever
  /// added via `_pagedItem`'s `putIfAbsent`, never removed on their own) —
  /// disposes/drops any controller more than 3 pages from wherever the
  /// reader actually is right now. A page revisited after being evicted just
  /// gets a fresh, non-zoomed controller via `putIfAbsent`, same as a page
  /// that was never visited.
  void _evictFarZoomControllers(int current) {
    final stale = _zoomControllers.keys
        .where((k) => (k - current).abs() > 3)
        .toList();
    for (final k in stale) {
      final controller = _zoomControllers.remove(k);
      if (controller == null) continue;
      _cancelDoubleTapZoom(controller);
      controller.dispose();
    }
  }

  Widget _pagedItem(PageImage page, int index) {
    final ctrl = _zoomControllers.putIfAbsent(
      index,
      () => TransformationController(),
    );
    _evictFarZoomControllers(_pageIndex);
    // RepaintBoundary: a page's own raster is expensive (a decoded bitmap up
    // to readerDecodeWidth), and without this it can get swept into the same
    // repaint as chrome/slider changes above it in the Stack — this pins it
    // to its own compositor layer so those don't re-raster the page. Purely
    // a compositing boundary: it sizes to its child exactly, no layout
    // change.
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = _decodeWidth(context);
          final viewport = constraints.biggest;
          final size = _decodedSize[page.url] ?? _pixelSize[page.url];
          final crop = sl<ReaderPrefs>().cropBorders ? _crop[page.url] : null;
          final fit = _pageBoxFit(
            _effectiveFit(sl<ReaderPrefs>()),
            pageAspect: size == null
                ? null
                : size.aspectRatio * (crop == null ? 1 : crop.w / crop.h),
            screenAspect: viewport.aspectRatio,
          );
          final innerFit = crop == null ? fit : BoxFit.fill;
          final fittedPage = _fitCroppedPage(
            _withPageTranslation(
              ReaderPageImage(
                pageUrl: page.url,
                image: _pageProvider(page, width),
                fit: innerFit,
                onLoaded: () => _loaded.add(index),
                placeholderBuilder: (context, progress) => _drawnLocally(page)
                    ? Center(
                        child: _shimmerSlot(
                          context,
                          label: '${index + 1}',
                          progress: progress,
                        ),
                      )
                    : SizedBox.expand(
                        child: ColoredBox(color: AppColors.surface2),
                      ),
                errorBuilder: (_, _, _) => const Icon(
                  Icons.broken_image_outlined,
                  color: Colors.white38,
                  size: 48,
                ),
              ),
              page: page,
              index: index,
              fit: innerFit,
            ),
            page.url,
            fit,
          );
          // A loose Center lets the image shrink to its intrinsic aspect
          // before BoxFit runs. Explicit width/height modes need the viewport
          // as their fitting box, including when the page was cropped.
          final image = fit == BoxFit.fitWidth || fit == BoxFit.fitHeight
              ? SizedBox.expand(child: fittedPage)
              : Center(child: fittedPage);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => _dispatchTap(d.globalPosition),
            onDoubleTapDown: (d) => _lastDoubleTapPos = d.localPosition,
            onDoubleTap: () => _toggleZoom(ctrl),
            onLongPress: () => _showPageActions(page),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) =>
                  _onPagedItemPointerDown(ctrl, viewport, event),
              child: AnimatedBuilder(
                animation: ctrl,
                builder: (context, child) => ClipRect(
                  child: Transform(
                    key: ValueKey('manga-page-transform-$index'),
                    alignment: Alignment.topLeft,
                    transform: ctrl.value,
                    child: child,
                  ),
                ),
                child: image,
              ),
            ),
          );
        },
      ),
    );
  }

  /// Webtoon mode has its own zones: top and bottom scroll a screenful, the
  /// middle opens the controls. There are no pages to turn in a continuous
  /// strip, so tapping used to do nothing here but toggle chrome.
  /// The slot for strip position [i], or null when the strip has not caught up
  /// (a frame between the pages landing and the slots being filled).
  _PageSlot? _slotAt(int i) => (i >= 0 && i < _slots.length) ? _slots[i] : null;

  /// Height to hold for a page that hasn't drawn yet.
  ///
  /// It used to be a flat 200px against a page that renders at fifteen hundred
  /// or more, so every load grew the list by most of a screen: the page you
  /// were reading slid away under you, and `maxScrollExtent` moved so much
  /// that anything derived from it was noise. Reserving the real shape is what
  /// makes the list stop moving.
  double _reservedHeight(BuildContext context, int index) {
    final pages = _pages;
    final url = (pages != null && index >= 0 && index < pages.length)
        ? pages[index].url
        : null;
    return reservedPageHeight(
      MediaQuery.sizeOf(context).width,
      measured: url == null ? null : _aspect[url],
      chapter: _chapterAspect,
    );
  }

  Widget _verticalItem(BuildContext context, PageImage page, int index) {
    final fitMode = _effectiveFit(sl<ReaderPrefs>());
    final fit = _verticalBoxFit(fitMode);
    final cropped =
        sl<ReaderPrefs>().cropBorders && _crop.containsKey(page.url);
    final viewportFit = fitMode == 'height' || fitMode == 'original';
    final image = _withPageTranslation(
      cropped || viewportFit
          ? _plainPageImage(
              context,
              page,
              index,
              fit: cropped ? BoxFit.fill : fit,
            )
          : _verticalPageImage(context, page, index),
      page: page,
      index: index,
      fit: cropped ? BoxFit.fill : fit,
    );
    final fitted = _fitCroppedPage(image, page.url, fit);
    final crop = cropped ? _crop[page.url] : null;
    final size = _decodedSize[page.url] ?? _pixelSize[page.url];
    final pageBody = size == null || (!viewportFit && crop == null)
        ? fitted
        : LayoutBuilder(
            builder: (context, constraints) {
              final pixels = Size(
                size.width * (crop?.w ?? 1),
                size.height * (crop?.h ?? 1),
              );
              final height = viewportFit
                  ? applyBoxFit(
                      fit,
                      pixels,
                      Size(
                        constraints.maxWidth,
                        MediaQuery.sizeOf(context).height,
                      ),
                    ).destination.height
                  : constraints.maxWidth / pixels.aspectRatio;
              return SizedBox(height: height, child: fitted);
            },
          );
    return RepaintBoundary(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) => _dispatchTap(d.globalPosition),
        onLongPress: () => _showPageActions(page),
        child: pageBody,
      ),
    );
  }

  /// Adds the translated text as a sibling of the exact image widget, inside
  /// the same page, crop and zoom transforms. The default reader path returns
  /// [image] unchanged when no translation was explicitly requested.
  Widget _withPageTranslation(
    Widget image, {
    required PageImage page,
    required int index,
    required BoxFit fit,
  }) {
    final chapterIndex = _slotAt(index)?.chapterIdx ?? _index;
    final result = _translatedPages[page.url];
    if (!_showChapterTranslations ||
        _translationChapterIndex != chapterIndex ||
        result == null ||
        result.regions.isEmpty) {
      return image;
    }
    final translationAppearance = sl<ReaderPrefs>();
    return Stack(
      fit: StackFit.passthrough,
      children: [
        image,
        Positioned.fill(
          child: MangaPageTranslationOverlay(
            result: result,
            fit: fit,
            textStyle: TextStyle(
              color: translationAppearance.mangaTranslationTextColor,
              fontSize: translationAppearance.mangaTranslationFontSize,
              fontWeight: FontWeight.w600,
            ),
            backgroundColor: translationAppearance
                .mangaTranslationBackgroundColor
                .withValues(
                  alpha:
                      translationAppearance.mangaTranslationBackgroundOpacity,
                ),
          ),
        ),
      ],
    );
  }

  /// Tiles the page when tiling is on and everything it needs is in hand;
  /// otherwise draws it whole, exactly as before. Every null check below is
  /// load-bearing — a page with no recorded file or no true pixel size takes
  /// the plain path, not a guessed one.
  Widget _verticalPageImage(BuildContext context, PageImage page, int index) {
    final pixels = _pixelSize[page.url];
    final file = _pageFile[page.url];
    final canTile =
        !sl<ReaderPrefs>().cropBorders &&
        pixels != null &&
        file != null &&
        // Below about two screens there is nothing to win and the plain path
        // is simpler and faster.
        (pixels.height / pixels.width * _webtoonDecodeWidth(context)) >
            MediaQuery.sizeOf(context).height * 2;

    if (canTile) {
      return TiledPageImage(
        path: file,
        imageWidth: pixels.width.round(),
        imageHeight: pixels.height.round(),
        decoder: _tileDecoder,
        fallbackBuilder: () => _plainPageImage(context, page, index),
      );
    }
    return _plainPageImage(context, page, index);
  }

  /// The old, untiled page draw — used directly when tiling is off or not
  /// possible for this page, and as [TiledPageImage]'s fallback.
  Widget _plainPageImage(
    BuildContext context,
    PageImage page,
    int index, {
    BoxFit? fit,
  }) {
    final width = _webtoonDecodeWidth(context);
    return ReaderPageImage(
      pageUrl: page.url,
      image: _pageProvider(page, width),
      width: double.infinity,
      fit: fit ?? _verticalBoxFit(_effectiveFit(sl<ReaderPrefs>())),
      onLoaded: () => _loaded.add(index),
      placeholderBuilder: (context, progress) =>
          _pagePlaceholder(context, index, progress),
      errorBuilder: (_, _, _) => const SizedBox(
        height: 200,
        child: Icon(
          Icons.broken_image_outlined,
          color: Colors.white38,
          size: 48,
        ),
      ),
    );
  }

  /// The strip, before there are any pages to put in it.
  ///
  /// Deliberately the same slots [_pagePlaceholder] draws, so the moment the
  /// page list lands the screen does not change character — the skeletons are
  /// simply replaced one by one by the art.
  /// The shimmering surface a page shows in its own place until its image
  /// arrives. Only pages use it — see the `_loading` branch of [_buildBody]
  /// for why the chapter fetch deliberately looks like something else.
  /// What a page shows while it is still coming: a progress ring, and nothing
  /// else.
  ///
  /// It used to be a shimmering slab with "Page 7 · 45%" written across it,
  /// which on a page several screens tall reads as a loading SCREEN rather
  /// than a page that has not arrived. A ring on the reader's own background
  /// says the same thing and gets out of the way.
  ///
  /// Determinate as soon as the download reports a total, so a page that is
  /// nearly there looks nearly there.
  Widget _shimmerSlot(
    BuildContext context, {
    required String label,
    double? progress,
    double? band,
  }) {
    return _repeatDown(
      band,
      SizedBox(
        width: 36,
        height: 36,
        child: CircularProgressIndicator(
          value: progress,
          // The current Material 3 drawing, set property by property. The
          // `year2023: false` shorthand does the same thing but is deprecated.
          strokeWidth: 3,
          strokeCap: StrokeCap.round,
          trackGap: 4,
          color: AppColors.accent,
          backgroundColor: AppColors.textSecondary.withValues(alpha: 0.16),
        ),
      ),
    );
  }

  /// Repeats [child] roughly once per screenful down a tall slot.
  ///
  /// A manhwa page runs several screens tall, and now that the slot is sized
  /// correctly BEFORE the image arrives (see [_measureFromFile]) a single
  /// centred spinner sits thousands of pixels away — off screen. What you got
  /// instead was a black slab with nothing on it, which is exactly the "it
  /// just shows black" report. Measuring ahead made that worse, not better,
  /// because the slots got bigger.
  ///
  /// So the indicator appears about once per screen: wherever you are in a
  /// page that has not arrived, one is in view telling you which page it is
  /// and how far along it is. Capped, because a very tall page must not turn
  /// into a hundred widgets.
  Widget _repeatDown(double? band, Widget child) {
    if (band == null || band <= 0) return Center(child: child);
    return LayoutBuilder(
      builder: (context, c) {
        final h = c.maxHeight;
        if (!h.isFinite || h <= band) return Center(child: child);
        final n = math.min((h / band).ceil(), 10);
        return Column(
          children: [
            for (var i = 0; i < n; i++) Expanded(child: Center(child: child)),
          ],
        );
      },
    );
  }

  /// Shown in a page's place until its image arrives.
  ///
  /// Holds the page's real height (see [_reservedHeight]) so nothing shifts
  /// when the image lands, and sweeps a soft highlight across itself so the
  /// wait reads as loading rather than as a dead grey slab. The page number
  /// sits in the middle: on a slow source it is the only evidence the reader
  /// is where you think it is.
  ///
  /// A sweeping gradient rather than a pulsing block — a pulse dims the whole
  /// screen at once when several placeholders are visible, which is precisely
  /// the "broken app" look it was meant to avoid.
  Widget _pagePlaceholder(BuildContext context, int index, [double? progress]) {
    return SizedBox(
      height: _reservedHeight(context, index),
      width: double.infinity,
      child: _shimmerSlot(
        context,
        label: '${index + 1}',
        progress: progress,
        band: MediaQuery.sizeOf(context).height,
      ),
    );
  }

  /// End-of-chapter card, shown under the last page of the webtoon strip.
  ///
  /// Part of the scrolling content rather than floating over it, so it can
  /// never sit on top of the art. Reading the last page now ends the way it
  /// should: the page finishes, then the card, then a pull opens the next
  /// chapter — the three line up instead of overlapping.
  /// The marker between two chapters that are BOTH already in the strip.
  ///
  /// Reading here is continuous — the next chapter's pages are directly below
  /// — so this has nothing to ask and nothing to load. It only says which
  /// chapter you are crossing into, so the hand-off is not silent.
  ///
  /// Deliberately quiet: no button, because there is nothing to press that
  /// scrolling would not do for you, and tapping one used to tear the strip
  /// down to rebuild a chapter already an inch below.
  Widget _chapterDivider(int fromIdx, int toIdx) {
    final rule = Expanded(
      child: Container(
        height: 1,
        color: AppColors.textSecondary.withValues(alpha: 0.18),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 30, 24, 30),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              rule,
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Icon(
                  Icons.south_rounded,
                  size: 15,
                  color: AppColors.textSecondary.withValues(alpha: 0.55),
                ),
              ),
              rule,
            ],
          ),
          const SizedBox(height: 14),
          Text(
            'UP NEXT',
            style: AppText.caption.copyWith(
              color: AppColors.textSecondary.withValues(alpha: 0.55),
              fontSize: 10,
              letterSpacing: 1.4,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            _chapterLabel(toIdx) ?? '',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.body.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
              fontSize: 14.5,
            ),
          ),
        ],
      ),
    );
  }

  /// The card between two chapters, for the chapter ENDING at this point —
  /// [chapterIdx], not necessarily the one being read. The strip can hold
  /// several chapters, so there can be several of these in it.
  Widget _chapterEndFooter(int chapterIdx) {
    final nextIdx = adjacentChapterIndex(_chapters, chapterIdx, step: 1);

    // The next chapter is already sitting below this card — so this is a
    // divider between two chapters in one strip, not the end of the road.
    //
    // Offering "Chapter 2 →" here was wrong twice over: it appeared in the
    // MIDDLE of a scroll with nothing ended, and tapping it tore the strip
    // down and rebuilt it for a chapter already loaded two inches below. A
    // quiet marker is all this position wants; keep scrolling and you are
    // there.
    if (nextIdx != null && _stripChapters.contains(nextIdx)) {
      return _chapterDivider(chapterIdx, nextIdx);
    }

    final hasNext = nextIdx != null;
    final next = _chapterLabel(nextIdx);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 34, 20, 48),
      child: Column(
        children: [
          Text(
            'FINISHED',
            style: AppText.caption.copyWith(
              color: AppColors.textSecondary.withValues(alpha: 0.5),
              fontSize: 10,
              letterSpacing: 1.4,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            _chapterLabel(chapterIdx) ?? 'this chapter',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.body.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
              fontSize: 14.5,
            ),
          ),
          if (hasNext) ...[
            const SizedBox(height: 20),
            // The next chapter is being pulled onto the strip right now — say
            // so, rather than offering a button that races the fetch.
            if (_appending)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      strokeCap: StrokeCap.round,
                      trackGap: 4,
                      color: AppColors.accent,
                      backgroundColor: AppColors.textSecondary.withValues(
                        alpha: 0.16,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    next ?? context.l10n.nextChapter,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              )
            else ...[
              Text(
                'UP NEXT',
                style: AppText.caption.copyWith(
                  color: AppColors.textSecondary.withValues(alpha: 0.5),
                  fontSize: 10,
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              ReaderPillSurface(
                radius: 22,
                onTap: () => _goToChapter(nextIdx),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 11,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        next ?? context.l10n.nextChapter,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.body.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.arrow_forward_rounded,
                      size: 17,
                      color: AppColors.accent,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                context.l10n.orKeepPulling,
                style: AppText.caption.copyWith(
                  color: AppColors.textSecondary.withValues(alpha: 0.7),
                  fontSize: 10.5,
                ),
              ),
            ],
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(
                context.l10n.thatSTheLastChapter,
                style: AppText.caption.copyWith(color: AppColors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildError() {
    final url = _cloudflareUrl;
    if (url == null) return _buildMessage(_error!);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.shield_outlined,
              size: 40,
              color: AppColors.textTertiary,
            ),
            const SizedBox(height: 12),
            Text(
              'This Mangayomi chapter is protected by Cloudflare.',
              style: AppText.body.copyWith(color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _solvingCloudflare
                  ? null
                  : () => unawaited(_solveMangayomiCloudflare(url)),
              icon: _solvingCloudflare
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.shield_rounded),
              label: Text(context.l10n.solveCloudflare),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _solveMangayomiCloudflare(String url) async {
    setState(() => _solvingCloudflare = true);
    await MangayomiCloudflare.solve(url);
    if (!mounted) return;
    setState(() => _solvingCloudflare = false);
    await _load();
  }

  /// Icon, message, and a Retry that re-runs [_load]. Shared by the failure
  /// and the empty-chapter cases — both leave the reader with nothing to show
  /// and both are worth another attempt.
  Widget _buildMessage(String text) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.error_outline,
              size: 40,
              color: AppColors.textTertiary,
            ),
            const SizedBox(height: 12),
            Text(
              text,
              style: AppText.body.copyWith(color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            // Retry alone was a dead end: when a chapter won't render, the
            // thing you actually want is the page on the source's own site.
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton(
                  onPressed: _load,
                  child: Text(
                    context.l10n.retry,
                    style: AppText.body.copyWith(color: AppColors.accent),
                  ),
                ),
                if (source_actions.canOpenInBrowser(
                  widget.sourceId,
                  _chapter.url,
                ))
                  TextButton(
                    onPressed: () => unawaited(() async {
                      // Ask the source, same as the overflow menu — a stored
                      // chapter key is not always the page (resolveChapterWebUrl).
                      final url = await source_actions.resolveChapterWebUrl(
                        widget.sourceId,
                        _chapter.url,
                      );
                      await source_actions.openUrlInSourceWebView(
                        url ?? '',
                        title: widget.showTitle,
                      );
                    }()),
                    child: Text(
                      // The WebView, not the browser — this button has always
                      // opened it in-app, and that is the right choice here:
                      // a Cloudflare challenge can be solved in the WebView,
                      // which is often exactly why the chapter would not load.
                      context.l10n.webView,
                      style: AppText.body.copyWith(color: AppColors.accent),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    final pages = _pages;
    // IgnorePointer, not the old `if (_chromeVisible) build it at all` — the
    // bar is always in the tree so AnimatedOpacity has something to fade,
    // but that means it'd otherwise sit invisible on top of the page
    // catching taps meant for page-turn/chrome-toggle underneath. Ignoring
    // while hidden keeps every tap zone in `_handleTap`/`_toggleChrome`
    // working exactly as before.
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        ignoring: !_chromeVisible,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: _chromeVisible ? 1 : 0,
          // Floating pills, no scrim: back · title (tap for chapters) ·
          // settings. The settings button moved up here from the bottom row,
          // which the bottom pill needed the width for.
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 16, 10, 0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  ReaderPillIconButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: context.l10n.back,
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 9),
                  Flexible(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _pageIndexVN,
                      builder: (context, pageIndex, _) => ReaderTitlePill(
                        title: widget.showTitle,
                        subtitle: pages == null || pages.isEmpty
                            ? 'Chapter ${chapterNumberLabel(_chapters, _index)}'
                                  ' / ${chapterCountLabel(_chapters)}'
                            // Read off the slot, not the strip: once reading
                            // has run on into the next chapter the strip holds
                            // both, and "pg 30/22" is not a thing.
                            : 'ch ${chapterNumberLabel(_chapters, _slotAt(pageIndex)?.chapterIdx ?? _index)}'
                                  ' · pg ${(_slotAt(pageIndex)?.pageInChapter ?? pageIndex) + 1}'
                                  '/${_slotAt(pageIndex)?.chapterPages ?? pages.length}',
                        onTap: _openChapterSheet,
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  ReaderPillIconButton(
                    key: _menuButtonKey,
                    icon: Icons.more_vert_rounded,
                    tooltip: context.l10n.readerSettings,
                    onTap: () => unawaited(_openReaderMenu()),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar() {
    final pages = _pages;
    final pageCount = pages?.length ?? 0;
    final hasPrev = _prevIndex != null;
    final hasNext = _nextIndex != null;
    // Same IgnorePointer-while-hidden reasoning as _buildTopBar.
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        ignoring: !_chromeVisible,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: _chromeVisible ? 1 : 0,
          // One floating pill: prev chapter · page slider · next chapter.
          // The page counter that used to flank the slider now lives in the
          // title pill's subtitle, so the numbers aren't lost.
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
              child: ReaderBottomPill(
                children: [
                  readerBarButton(
                    Icons.skip_previous_rounded,
                    () => _goToChapter(_prevIndex),
                    enabled: hasPrev,
                  ),
                  Expanded(
                    // A chapter with one page has nothing to scrub, so the
                    // slider is replaced by empty space rather than a dead
                    // control pinned at both ends.
                    child: pageCount > 1
                        ? ValueListenableBuilder<int>(
                            valueListenable: _pageIndexVN,
                            builder: (context, pageIndex, _) {
                              // Scrub the CHAPTER, not the strip. The strip
                              // grows as reading runs on into the next
                              // chapter, and a slider that silently got longer
                              // under your thumb would be nonsense.
                              final slot = _slotAt(pageIndex);
                              final inChapter =
                                  slot?.pageInChapter ?? pageIndex;
                              final count = slot?.chapterPages ?? pageCount;
                              final start = pageIndex - inChapter;
                              if (count < 2) return const SizedBox(height: 40);
                              return ReaderSlider(
                                value: inChapter.toDouble().clamp(
                                  0,
                                  (count - 1).toDouble(),
                                ),
                                min: 0,
                                max: (count - 1).toDouble(),
                                divisions: count - 1,
                                onChangeStart: (_) => _seeking = true,
                                onChanged: (v) =>
                                    _seekToPage(start + v.round()),
                                onChangeEnd: (v) =>
                                    _commitSeek(start + v.round()),
                              );
                            },
                          )
                        : const SizedBox(height: 40),
                  ),
                  readerBarButton(
                    Icons.skip_next_rounded,
                    () => _goToChapter(_nextIndex),
                    enabled: hasNext,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingMangaTranslationControl() {
    final pages = _pages;
    if (pages == null || pages.isEmpty) return const SizedBox.shrink();

    final pageIndex = _pageIndex;
    if (pageIndex < 0 || pageIndex >= pages.length) {
      return const SizedBox.shrink();
    }
    final chapterIndex = _slotAt(pageIndex)?.chapterIdx ?? _index;
    final hasCurrentChapterResults =
        _translationChapterIndex == chapterIndex && _translatedPages.isNotEmpty;
    final shouldRetryFailedPages =
        !_chapterTranslationRunning &&
        _translationChapterIndex == chapterIndex &&
        _failedTranslationPages.isNotEmpty;
    final shouldContinueStoppedTranslation =
        !_chapterTranslationRunning &&
        _translationChapterIndex == chapterIndex &&
        _chapterTranslationStopped;
    final label = _chapterTranslationRunning
        ? '${context.l10n.mangaTranslationInProgress} '
              '$_translationCompletedPages/$_translationTotalPages'
        : shouldContinueStoppedTranslation
        ? context.l10n.mangaTranslationContinue
        : shouldRetryFailedPages
        ? context.l10n.mangaTranslationRetryFailed
        : hasCurrentChapterResults && _showChapterTranslations
        ? context.l10n.mangaTranslationTurnOff
        : hasCurrentChapterResults
        ? '${context.l10n.mangaTranslationSuccess} · '
              '${context.l10n.mangaTranslationAction}'
        : context.l10n.mangaTranslationAction;
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      right: 16,
      bottom: MediaQuery.paddingOf(context).bottom + (_chromeVisible ? 82 : 16),
      child: MangaTranslationFloatingControl(
        key: const ValueKey('manga-translation-floating-control'),
        label: label,
        stopLabel: context.l10n.mangaTranslationStop,
        showTranslations: _showChapterTranslations,
        showOriginalLabel: context.l10n.mangaTranslationShowOriginal,
        showTranslationsLabel: context.l10n.mangaTranslationShowTranslations,
        active:
            _chapterTranslationRunning ||
            (hasCurrentChapterResults && _showChapterTranslations),
        running: _chapterTranslationRunning,
        stopRequested: _chapterTranslationStopRequested,
        onTap: () => unawaited(_onFloatingMangaTranslationTap()),
        onToggleVisibility: () => setState(
          () => _showChapterTranslations = !_showChapterTranslations,
        ),
        onStop: _requestMangaTranslationStop,
      ),
    );
  }

  /// Start/stop hands-free reading. Works in every mode: the webtoon strip
  /// creeps, the paged views turn a page every so often — a mode where the
  /// feature simply doesn't exist is what made the first attempt feel broken.
  void _setAutoScroll(bool on) {
    final prefs = sl<ReaderPrefs>();
    _autoScroll.speed = prefs.autoScrollSpeed;
    if (!on) {
      _autoScroll.stop();
      return;
    }
    if (_effectiveDirection(prefs) == 'vertical') {
      if (!_verticalController.hasClients) return;
      _autoScroll.start(controller: _verticalController);
    } else {
      _autoScroll.start(
        advancePage: () => _pageController.nextPage(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        ),
      );
    }
    if (_chromeVisible) setState(() => _chromeVisible = false);
  }

  void _openAutoScrollSheet() {
    final prefs = sl<ReaderPrefs>();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => ReaderAutoScrollSheet(
        running: _autoScroll.running.value,
        speed: prefs.autoScrollSpeed,
        showButton: prefs.autoScrollButton,
        onToggle: _setAutoScroll,
        onSpeed: (v) {
          prefs.setAutoScrollSpeed(v);
          _autoScroll.speed = v; // live while running
        },
        onShowButton: (v) {
          prefs.setAutoScrollButton(v);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  /// Chapter list, opened by tapping the title pill. Jumping goes through the
  /// same [_goToChapter] the prev/next buttons use, so progress is saved and
  /// the chapter marked read on the way out exactly as it always was.
  ///
  /// Opens scrolled to the current chapter: these lists run to hundreds of
  /// entries, and landing at the top would mean scrolling to find where you
  /// already are.
  void _openChapterSheet() {
    // A resume opened with a one-chapter placeholder hasn't widened yet (see
    // _maybeResolveChapters) — a sheet listing only the chapter you're on is
    // a dead end, so say so instead of opening it.
    if (_chapters.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.noOtherChaptersLoadedYet)),
      );
      return;
    }
    const rowHeight = 52.0;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      // Not readerSheetBody: that wraps its children in a SingleChildScrollView,
      // and a lazy ListView inside one has no bounded height — it would try to
      // build all 100+ rows at once. Same grabber and title, own scrolling.
      builder: (ctx) => ReaderSheetShell(
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.fromLTRB(0, 8, 0, 4),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.textTertiary.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
                child: Text(context.l10n.chapters, style: AppText.headline),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Text(
                  '${chapterNumberLabel(_chapters, _index)}'
                  ' of ${chapterCountLabel(_chapters)}',
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              // Capped at half the screen: a long list would otherwise let the
              // shrink-wrapped ListView grow the sheet to full height, which
              // reads as a new page rather than a sheet over the reader.
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.5,
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    controller: ScrollController(
                      // Centre-ish rather than pinned to the top edge, so the
                      // chapters either side are visible too.
                      initialScrollOffset: ((_index - 2) * rowHeight).clamp(
                        0,
                        double.infinity,
                      ),
                    ),
                    itemCount: _chapters.length,
                    itemExtent: rowHeight,
                    itemBuilder: (context, i) {
                      final current = i == _index;
                      return InkWell(
                        onTap: () {
                          Navigator.of(ctx).pop();
                          if (i != _index) _goToChapter(i);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 46,
                                child: Text(
                                  chapterNumberLabel(_chapters, i),
                                  style: AppText.caption.copyWith(
                                    color: current
                                        ? AppColors.accent
                                        : AppColors.textSecondary,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  _chapters[i].title.trim().isNotEmpty
                                      ? _chapters[i].title
                                      : 'Chapter '
                                            '${chapterNumberLabel(_chapters, i)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppText.body.copyWith(
                                    color: current
                                        ? AppColors.accent
                                        : Colors.white,
                                    fontWeight: current
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                              if (current)
                                Icon(
                                  Icons.play_arrow_rounded,
                                  size: 18,
                                  color: AppColors.accent,
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// True for a saved page — those come back from the repository as a file
  /// path, not a URL, and CachedNetworkImage can't load one.
  static bool _isLocal(String url) => !url.startsWith('http');

  /// Pages whose shape must be measured through their image provider.
  static bool _drawnLocally(PageImage page) =>
      _isLocal(page.url) ||
      CbzImage.tryParse(page.url) != null ||
      nativePageProvider(page.url, page.headers) != null;

  /// Uses the same provider and proportional decode bounds for display and measurement.
  static ImageProvider _pageProvider(PageImage page, int width) {
    final cbz = CbzImage.tryParse(page.url);
    // A source that serves its pages scrambled puts the descrambler on its own
    // OkHttp client, and fetching the url ourselves never touches that client —
    // the reader drew the raw scrambled bytes and the page looked torn into
    // squares. The bridge marks those pages, and the fix is the one covers have
    // used all along: go and get them natively instead.
    final native = nativePageProvider(page.url, page.headers);
    final provider =
        cbz ??
        (_isLocal(page.url) ? FileImage(File(page.url)) : native) ??
        CachedNetworkImageProvider(page.url, headers: page.headers);
    // Bound both dimensions before GPU upload; width-only decoding squashes tall strips.
    return ResizeImage(
      provider,
      width: width,
      height: 8192,
      policy: ResizeImagePolicy.fit,
    );
  }

  /// Direction/Fit/Background/Filter/Comfort, live-applied — mirrors the
  /// shape of NovelReaderScreen's settings sheet (StatefulBuilder + an
  /// `apply` helper that writes to prefs and rebuilds both the sheet and the
  /// reader). Every row is built from reader_chrome.dart's shared
  /// readerSheetRow/ReaderSegmentedControl/readerSheetGroup pieces, so this
  /// sheet, the novel reader's, and Settings -> Reader all read as one
  /// design instead of three different layouts.

  /// The ⋮ menu — a popup anchored to the button, not a bottom sheet.
  ///
  /// A sheet climbing up over the page you're reading is a lot of motion for
  /// three short rows. Reader settings still gets a sheet, because it IS a
  /// panel; this is just the way in.
  Future<void> _openReaderMenu() async {
    final chapter = _chapter;
    final pages = _pages;
    final canTranslatePage =
        pages != null && pages.isNotEmpty && _pageIndex < pages.length;
    final canBrowse = source_actions.canOpenInBrowser(
      widget.sourceId,
      chapter.url,
    );
    final box = _menuButtonKey.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    // Anchored under the button it came from, which is what makes it read as
    // that button's menu rather than a new screen.
    final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
    final position = RelativeRect.fromLTRB(
      origin.dx,
      origin.dy + box.size.height + 4,
      overlay.size.width - origin.dx - box.size.width,
      0,
    );

    final picked = await showMenu<_ReaderMenuAction>(
      context: context,
      position: position,
      color: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      items: [
        // Hidden rather than greyed when the source has no page for this
        // chapter — see source_actions.chapterWebUrl.
        if (canBrowse) ...[
          PopupMenuItem(
            value: _ReaderMenuAction.openInWebView,
            child: _menuRow(Icons.public_rounded, context.l10n.webView),
          ),
          PopupMenuItem(
            value: _ReaderMenuAction.openInBrowser,
            child: _menuRow(
              Icons.open_in_new_rounded,
              context.l10n.openInBrowser,
            ),
          ),
        ],
        if (canTranslatePage)
          PopupMenuItem(
            key: const ValueKey('reader-menu-translate-page'),
            value: _ReaderMenuAction.translatePage,
            child: _menuRow(
              Icons.translate_rounded,
              context.l10n.mangaPageTranslationTitle,
            ),
          ),
        PopupMenuItem(
          value: _ReaderMenuAction.toggleRead,
          child: _menuRow(
            _markedRead
                ? Icons.remove_done_rounded
                : Icons.check_circle_outline_rounded,
            _markedRead ? context.l10n.markedUnread : context.l10n.markAsRead,
          ),
        ),
        PopupMenuItem(
          key: const ValueKey('reader-menu-settings'),
          value: _ReaderMenuAction.settings,
          child: _menuRow(Icons.tune_rounded, context.l10n.readingSettings),
        ),
      ],
    );
    if (!mounted || picked == null) return;

    switch (picked) {
      case _ReaderMenuAction.openInWebView:
        await source_actions.openUrlInSourceWebView(
          await source_actions.resolveChapterWebUrl(
                widget.sourceId,
                chapter.url,
              ) ??
              '',
          title: widget.showTitle,
        );
      case _ReaderMenuAction.openInBrowser:
        await _openChapterInBrowser(chapter);
      case _ReaderMenuAction.toggleRead:
        await _toggleReadFromMenu();
      case _ReaderMenuAction.settings:
        await _openSettingsSheet();
      case _ReaderMenuAction.translatePage:
        await _openMangaTranslationSheet();
    }
  }

  Widget _menuRow(IconData icon, String label) => Row(
    children: [
      Icon(icon, size: 20, color: AppColors.textSecondary),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.body,
        ),
      ),
    ],
  );

  bool get _markedRead =>
      sl<ReadStore>().finished(widget.sourceId, widget.showId, _chapter.id);

  Future<void> _toggleReadFromMenu() async {
    final now = !_markedRead;
    await sl<ReadStore>().setRead(
      widget.sourceId,
      widget.showId,
      _chapter.id,
      read: now,
    );
    if (!mounted) return;
    setState(() {});
    showAppToast(
      context,
      now ? context.l10n.markedAsRead : context.l10n.markedUnread,
    );
  }

  Future<void> _openSettingsSheet() async {
    var openTranslationSettings = false;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final prefs = sl<ReaderPrefs>();
          // Guarded the same way as the reader body — see _effectiveDirection's
          // doc. Null only in a test harness that never registered the store;
          // the app itself always does (injector.dart).
          final overrides = sl.isRegistered<ReaderOverrideStore>()
              ? sl<ReaderOverrideStore>()
              : null;
          final modeOverride = overrides?.modeOverride(
            widget.sourceId,
            widget.showId,
          );
          final fitOverride = overrides?.fitOverride(
            widget.sourceId,
            widget.showId,
          );
          void apply(VoidCallback change) {
            change();
            setSheetState(() {});
            if (mounted) setState(() {});
          }

          // 'default' is a sentinel segment, not a real direction/fit value —
          // picking it clears the per-series override (same
          // setModeOverride/setFitOverride(..., null) the old null-chip did).
          final directionOptions = <({String value, String label})>[
            (value: 'default', label: context.l10n.defaultLabel),
            for (final d in const ['ltr', 'rtl', 'vertical'])
              (value: d, label: _directionLabel(d)),
          ];
          final fitOptions = <({String value, String label})>[
            (value: 'default', label: context.l10n.defaultLabel),
            for (final f in const [
              'contain',
              'width',
              'height',
              'original',
              'smart',
            ])
              (value: f, label: _fitLabel(f)),
          ];
          final backgroundOptions = <({String value, String label})>[
            for (final b in const ['black', 'white', 'gray', 'system'])
              (value: b, label: _backgroundLabel(b)),
          ];
          final filterOptions = <({String value, String label})>[
            for (final f in const ['none', 'grayscale', 'invert', 'sepia'])
              (value: f, label: _filterLabel(f)),
          ];

          return ReaderSheetShell(
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.85,
                ),
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 4),
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: AppColors.textTertiary.withValues(
                                alpha: 0.5,
                              ),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        Text(
                          context.l10n.readerSettings,
                          style: AppText.headline,
                        ),
                        readerSheetSection(
                          context.l10n.mangaTranslationSection,
                        ),
                        readerSheetGroup([
                          KeyedSubtree(
                            key: const ValueKey(
                              'reader-settings-manga-translation',
                            ),
                            child: readerSheetRow(
                              icon: Icons.translate_rounded,
                              label: context.l10n.mangaTranslationSettings,
                              trailing: const Icon(
                                Icons.chevron_right_rounded,
                                color: AppColors.textSecondary,
                                size: 20,
                              ),
                              onTap: () {
                                openTranslationSettings = true;
                                Navigator.of(ctx).pop();
                              },
                            ),
                          ),
                        ]),
                        readerSheetSection(context.l10n.statusReading),
                        readerSheetGroup([
                          readerSheetRow(
                            icon: Icons.swap_horiz_rounded,
                            label: context.l10n.direction,
                            trailing: modeOverride != null
                                ? readerOverrideTag(context)
                                : null,
                            child: ReaderSegmentedControl(
                              options: directionOptions,
                              selected: modeOverride ?? 'default',
                              onSelect: (v) => apply(() {
                                overrides?.setModeOverride(
                                  widget.sourceId,
                                  widget.showId,
                                  v == 'default' ? null : v,
                                );
                                _syncControllersAfterDirectionChange();
                              }),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.auto_stories_outlined,
                            label: context.l10n.paperPageTurn,
                            trailing: Switch(
                              value: prefs.paperPageTurn,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) =>
                                  apply(() => prefs.setPaperPageTurn(v)),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.view_day_outlined,
                            label: context.l10n.autoWebtoonMode,
                            trailing: Switch(
                              value: prefs.autoWebtoon,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) => apply(() {
                                prefs.setAutoWebtoon(v);
                                _detectWebtoon(); // no-op once off
                                _syncControllersAfterDirectionChange();
                              }),
                            ),
                          ),
                        ]),
                        readerSheetSection(context.l10n.display),
                        readerSheetGroup([
                          readerSheetRow(
                            icon: Icons.format_list_numbered_rounded,
                            label: context.l10n.showPageNumber,
                            trailing: Switch(
                              key: const ValueKey('reader-show-page-number'),
                              value: prefs.showPageNumber,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) =>
                                  apply(() => prefs.setShowPageNumber(v)),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.fit_screen_outlined,
                            label: context.l10n.fit,
                            trailing: fitOverride != null
                                ? readerOverrideTag(context)
                                : null,
                            child: ReaderSegmentedControl(
                              options: fitOptions,
                              selected: fitOverride ?? 'default',
                              onSelect: (v) => apply(() {
                                overrides?.setFitOverride(
                                  widget.sourceId,
                                  widget.showId,
                                  v == 'default' ? null : v,
                                );
                                final pages = _pages;
                                if (pages != null) {
                                  _preload(_pageIndex, pages);
                                }
                              }),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.palette_outlined,
                            label: context.l10n.background,
                            child: ReaderSegmentedControl(
                              options: backgroundOptions,
                              selected: prefs.mangaBackground,
                              onSelect: (v) =>
                                  apply(() => prefs.setMangaBackground(v)),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.tune_rounded,
                            label: context.l10n.filter,
                            child: ReaderSegmentedControl(
                              options: filterOptions,
                              selected: prefs.colorFilter,
                              onSelect: (v) =>
                                  apply(() => prefs.setColorFilter(v)),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.palette_outlined,
                            label: 'Custom color filter',
                            trailing: Switch(
                              value: prefs.customColorFilter,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) =>
                                  apply(() => prefs.setCustomColorFilter(v)),
                            ),
                          ),
                          if (prefs.customColorFilter) ...[
                            for (final ch in const ['r', 'g', 'b', 'a'])
                              readerSheetRow(
                                icon: Icons.circle,
                                label: _channelLabel(ch),
                                trailing: _channelPill(
                                  _channelValue(prefs.customFilterColor, ch),
                                ),
                                child: Slider(
                                  value: _channelValue(
                                    prefs.customFilterColor,
                                    ch,
                                  ).toDouble(),
                                  min: 0,
                                  max: 255,
                                  divisions: 255,
                                  activeColor: AppColors.accent,
                                  onChanged: (v) => apply(
                                    () => prefs.setCustomFilterColor(
                                      _channelSet(
                                        prefs.customFilterColor,
                                        ch,
                                        v.round().clamp(0, 255),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            readerSheetRow(
                              icon: Icons.layers_outlined,
                              label: 'Color filter blend mode',
                              child: ReaderSegmentedControl(
                                options: const [
                                  (value: 'default', label: 'Default'),
                                  (value: 'multiply', label: 'Multiply'),
                                  (value: 'screen', label: 'Screen'),
                                  (value: 'overlay', label: 'Overlay'),
                                  (value: 'dodge', label: 'Dodge'),
                                  (value: 'lighten', label: 'Lighten'),
                                ],
                                selected: prefs.customFilterBlend,
                                onSelect: (v) =>
                                    apply(() => prefs.setCustomFilterBlend(v)),
                              ),
                            ),
                          ],
                          readerSheetRow(
                            icon: Icons.auto_stories_outlined,
                            label: context.l10n.doublePageLandscape,
                            trailing: Switch(
                              value: prefs.doublePageLandscape,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) => apply(() {
                                prefs.setDoublePageLandscape(v);
                                // itemCount flips page-count↔spread-count under
                                // the same controller — re-anchor on the page
                                // we're already reading.
                                _syncControllersAfterDirectionChange();
                              }),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.crop_outlined,
                            label: context.l10n.cropBorders,
                            trailing: Switch(
                              value: prefs.cropBorders,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) => apply(() {
                                unawaited(prefs.setCropBorders(v));
                                final pages = _pages;
                                if (pages != null) _preload(_pageIndex, pages);
                              }),
                            ),
                          ),
                        ]),
                        readerSheetSection('Navigation'),
                        readerSheetGroup([
                          readerSheetRow(
                            icon: Icons.swipe_vertical_rounded,
                            label: context.l10n.pullToChangeChapter,
                            trailing: Switch(
                              value: prefs.overscrollChapter,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) =>
                                  apply(() => prefs.setOverscrollChapter(v)),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.play_circle_outline_rounded,
                            label: context.l10n.autoScroll,
                            trailing: Icon(
                              Icons.chevron_right_rounded,
                              color: AppColors.textSecondary,
                              size: 20,
                            ),
                            onTap: () {
                              Navigator.of(ctx).pop();
                              _openAutoScrollSheet();
                            },
                          ),
                          readerSheetRow(
                            icon: Icons.volume_up_rounded,
                            label: context.l10n.volumeKeysTurnPages,
                            trailing: Switch(
                              value: prefs.volumeKeyPaging,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) => apply(() {
                                prefs.setVolumeKeyPaging(v);
                                _syncVolumeKeys();
                              }),
                            ),
                          ),
                          // Only worth showing once the keys actually do
                          // something — a lone "invert" switch above a feature
                          // that's off reads as broken.
                          if (prefs.volumeKeyPaging)
                            readerSheetRow(
                              icon: Icons.swap_vert_rounded,
                              label: context.l10n.invertVolumeKeys,
                              trailing: Switch(
                                value: prefs.invertVolumeKeys,
                                activeThumbColor: AppColors.accent,
                                onChanged: (v) =>
                                    apply(() => prefs.setInvertVolumeKeys(v)),
                              ),
                            ),
                        ]),
                        readerSheetSection('Comfort'),
                        readerSheetGroup([
                          readerSheetRow(
                            icon: Icons.visibility_outlined,
                            label: context.l10n.keepScreenOn,
                            trailing: Switch(
                              value: prefs.keepScreenOn,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) => apply(() {
                                prefs.setKeepScreenOn(v);
                                applyReaderComfort();
                              }),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.fullscreen_rounded,
                            label: context.l10n.readerFullscreen,
                            trailing: Switch(
                              value: prefs.fullscreen,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) => apply(() {
                                prefs.setFullscreen(v);
                                applyReaderComfort();
                              }),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.brightness_6_rounded,
                            label: context.l10n.brightness,
                            trailing: _systemBrightnessTag(
                              prefs.brightness < 0,
                              () => apply(() {
                                prefs.setBrightness(-1.0);
                                applyReaderComfort();
                              }),
                            ),
                            child: Slider(
                              value: prefs.brightness.clamp(-1.0, 1.0),
                              min: -1.0,
                              max: 1.0,
                              activeColor: AppColors.accent,
                              onChanged: (v) => apply(() {
                                prefs.setBrightness(v);
                                applyReaderComfort();
                              }),
                            ),
                          ),
                        ]),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
    if (openTranslationSettings && mounted) {
      await _openMangaTranslationSheet();
    }
  }

  String _directionLabel(String d) => switch (d) {
    'rtl' => 'Right to left',
    'vertical' => context.l10n.vertical,
    _ => 'Left to right',
  };

  String _fitLabel(String f) => switch (f) {
    'width' => 'Width',
    'height' => 'Height',
    'original' => 'Original',
    'smart' => 'Smart',
    _ => 'Contain',
  };

  String _backgroundLabel(String b) => switch (b) {
    'white' => context.l10n.colourWhite,
    'gray' => 'Gray',
    'system' => context.l10n.theme,
    _ => context.l10n.colourBlack,
  };

  String _filterLabel(String f) => switch (f) {
    'grayscale' => 'Grayscale',
    'invert' => 'Invert',
    'sepia' => 'Sepia',
    _ => context.l10n.subtitleOutlineNone,
  };

  /// Custom tint channel helpers (ARGB int like 0xFFFFBA55).
  static String _channelLabel(String ch) => switch (ch) {
    'r' => 'Red',
    'g' => 'Green',
    'b' => 'Blue',
    _ => 'Alpha',
  };

  static int _channelValue(int color, String ch) => switch (ch) {
    'r' => (color >> 16) & 0xFF,
    'g' => (color >> 8) & 0xFF,
    'b' => color & 0xFF,
    _ => (color >> 24) & 0xFF,
  };

  static int _channelSet(int color, String ch, int v) => switch (ch) {
    'r' => (color & 0xFF00FFFF) | ((v & 0xFF) << 16),
    'g' => (color & 0xFFFF00FF) | ((v & 0xFF) << 8),
    'b' => (color & 0xFFFFFF00) | (v & 0xFF),
    _ => (color & 0x00FFFFFF) | ((v & 0xFF) << 24),
  };

  static Widget _channelPill(int value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    decoration: BoxDecoration(
      color: AppColors.surface2,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      '$value',
      style: AppText.body.copyWith(fontWeight: FontWeight.w600),
    ),
  );

  /// Small tappable pill next to the Brightness row — jumps straight to the
  /// OS-managed brightness. Calls the exact same `setBrightness(-1.0)` +
  /// `applyReaderComfort()` pair the old inline context.l10n.system chip did; only the
  /// styling moved (from a chip in the row to a tag beside its label).
  Widget _systemBrightnessTag(bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.18)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? AppColors.accent : AppColors.hairline,
          ),
        ),
        child: Text(
          context.l10n.system,
          style: AppText.caption.copyWith(
            color: active ? AppColors.accent : AppColors.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  /// Long-press on a page — a small sheet offering Save/Share. Both actions
  /// read the page's bytes from the disk cache the visible `CachedNetworkImage`
  /// already populated (`DefaultCacheManager().getSingleFile`, with the
  /// page's own CF headers so a protected source resolves the same way the
  /// reader itself does) rather than issuing a second download.
  Future<void> _showPageActions(PageImage page) async {
    final action = await showModalBottomSheet<_PageAction>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ReaderSheetShell(
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.textTertiary.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                _pageActionRow(
                  Icons.download_rounded,
                  'Save to gallery',
                  () => Navigator.pop(ctx, _PageAction.save),
                ),
                _pageActionRow(
                  Icons.ios_share_rounded,
                  context.l10n.share,
                  () => Navigator.pop(ctx, _PageAction.share),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (action == null) return;
    switch (action) {
      case _PageAction.save:
        await _savePage(page);
      case _PageAction.share:
        await _sharePage(page);
    }
  }

  Widget _pageActionRow(IconData icon, String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        child: Row(
          children: [
            Icon(icon, color: AppColors.textPrimary, size: 22),
            const SizedBox(width: 16),
            Text(label, style: AppText.body),
          ],
        ),
      ),
    );
  }

  /// Saves the page to the device gallery — same `gal` call/retry shape as
  /// the player's own screenshot save (`player_controller.dart`'s
  /// `captureScreenshot`): try the write, and only request the runtime
  /// permission on the older-Android/iOS path where it throws.
  Future<void> _savePage(PageImage page) async {
    try {
      final file = await DefaultCacheManager().getSingleFile(
        page.url,
        headers: page.headers ?? const {},
      );
      final bytes = await file.readAsBytes();
      final name = 'Zangetsu_${DateTime.now().millisecondsSinceEpoch}';
      try {
        await Gal.putImageBytes(bytes, name: name);
      } on GalException {
        await Gal.requestAccess();
        await Gal.putImageBytes(bytes, name: name);
      }
      _toast('Saved to gallery');
    } catch (_) {
      _toast('Save failed');
    }
  }

  Future<void> _sharePage(PageImage page) async {
    try {
      final file = await DefaultCacheManager().getSingleFile(
        page.url,
        headers: page.headers ?? const {},
      );
      await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
    } catch (_) {
      _toast('Share failed');
    }
  }

  /// Hand the chapter's page to the system browser.
  ///
  /// `launchUrl` returns false rather than throwing when nothing can open the
  /// link — no browser installed, which is normal on a TV box — so say so
  /// instead of looking like the tap did nothing.
  Future<void> _openChapterInBrowser(Episode chapter) async {
    // Ask the source where this chapter actually lives; falls back to the
    // plain join when it can't say (see resolveChapterWebUrl).
    final url = await source_actions.resolveChapterWebUrl(
      widget.sourceId,
      chapter.url,
    );
    if (url == null || url.isEmpty) return;
    if (!mounted) return;
    final l10n = context.l10n;
    final ok = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
    if (!ok) _toast(l10n.couldNotOpenSourceSite);
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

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

/// Mihon-style page pill ("08/26"), floating bottom-centre. Appears on every
/// page turn in both modes and fades 1.5s after the last one. Listens to the
/// index notifier itself so page turns never rebuild the reader, and stays
/// hidden while the chrome (which carries its own counter) is up.
class _ScrollPagePill extends StatefulWidget {
  const _ScrollPagePill({
    super.key,
    required this.pageIndex,
    required this.activity,
    required this.total,
    required this.visible,
  });

  final ValueListenable<int> pageIndex;

  /// Bumped every scroll frame — wakes the pill while scrolling.
  final ValueListenable<int> activity;
  final int total;
  final bool visible;

  @override
  State<_ScrollPagePill> createState() => _ScrollPagePillState();
}

class _ScrollPagePillState extends State<_ScrollPagePill> {
  bool _show = false;
  Timer? _hideTimer;
  int? _lastSeen;

  @override
  void initState() {
    super.initState();
    _lastSeen = widget.pageIndex.value;
    widget.pageIndex.addListener(_onPage);
    widget.activity.addListener(_poke);
  }

  @override
  void didUpdateWidget(_ScrollPagePill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pageIndex, widget.pageIndex)) {
      oldWidget.pageIndex.removeListener(_onPage);
      widget.pageIndex.addListener(_onPage);
    }
    if (!identical(oldWidget.activity, widget.activity)) {
      oldWidget.activity.removeListener(_poke);
      widget.activity.addListener(_poke);
    }
  }

  void _onPage() {
    if (_lastSeen == widget.pageIndex.value) return;
    _lastSeen = widget.pageIndex.value;
    _poke();
  }

  /// Show (or keep shown) and restart the 1.5s fade-out timer.
  void _poke() {
    _hideTimer?.cancel();
    if (mounted && !_show) setState(() => _show = true);
    if (!mounted) return;
    _hideTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _show = false);
    });
  }

  @override
  void dispose() {
    widget.pageIndex.removeListener(_onPage);
    widget.activity.removeListener(_poke);
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.total;
    final show = _show && widget.visible && total > 0;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 36,
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: show ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 250),
          child: Center(
            child: ValueListenableBuilder<int>(
              valueListenable: widget.pageIndex,
              builder: (context, index, _) {
                final width = math.max(2, total.toString().length);
                final cur = (index + 1).toString().padLeft(width, '0');
                final tot = total.toString().padLeft(width, '0');
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '$cur/$tot',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
