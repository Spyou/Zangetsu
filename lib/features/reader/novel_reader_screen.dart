import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';

import '../../core/share/local_video_link.dart';
import '../../core/di/injector.dart';
import '../../core/models/episode.dart';
import '../../core/reading/chapter_nav.dart';
import '../../core/models/page_content.dart';
import '../../core/models/provider_info.dart';
import '../../core/reading/read_history.dart';
import '../../core/reading/read_store.dart';
import '../../core/reading/reader_prefs.dart';
import '../../core/reading/tap_zones.dart';
import '../../core/repository/source_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tracker/tracker.dart';
import '../../core/tracker/tracker_hub.dart';
import '../tts/novel_html_tokens.dart';
import '../tts/novel_speech_text.dart';
import '../tts/system_tts.dart';
import '../tts/tts_cubit.dart';
import '../tts/tts_view.dart';
import 'novel_paginator.dart';
import 'paper_turn_pager.dart';
import 'reader_chrome.dart';
import 'reader_comments.dart';
import 'reader_auto_scroll.dart';
import 'reader_auto_scroll_ui.dart';
import 'reader_comfort.dart';
import 'reader_pull_chapter.dart';
import '../../l10n/l10n.dart';

/// Text reader for manga/novel chapters — the reading counterpart of the
/// video player. Phone-only (no TV twin, no TV focus handling needed).
///
/// Nothing routes here yet; Task 11 wires the Detail screen to push it.
class NovelReaderScreen extends StatefulWidget {
  const NovelReaderScreen({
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
    this.createTts = SystemTts.instance,
  });

  final String sourceId;
  final String showId;
  final String? showUrl;
  final String showTitle;
  final String? cover;
  final List<Episode> chapters;
  final int startIndex;
  final Future<SystemTts> Function() createTts;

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

  @override
  State<NovelReaderScreen> createState() => _NovelReaderScreenState();
}

class _NovelReaderScreenState extends State<NovelReaderScreen>
    with ReaderComfortMixin<NovelReaderScreen>, TickerProviderStateMixin {
  /// Hands-free scrolling — scroll mode only; paged mode turns whole pages.
  late final ReaderAutoScroll _autoScroll;
  late int _index;
  // Mutable so a Continue Reading resume (opened with just the one chapter)
  // can widen to the show's full list in the background — see
  // `_maybeResolveChapters`. Every read of the chapter list goes through
  // this, never `widget.chapters` directly.
  late List<Episode> _chapters = widget.chapters;
  late final ScrollController _scrollController;
  late final PageController _pageController;

  bool _loading = true;
  String? _error;
  ChapterText? _text;
  final _chromeVisible = ValueNotifier(false);
  int _lastScrollSaveMs = 0;
  // Last scroll permille computed while the controller was still attached.
  // `dispose()` flushes progress AFTER the Scrollable has detached, so
  // `_currentPermille()` can't read the live position then — it falls back to
  // this instead of saving 0, which would blank the Continue-Reading progress
  // bar and make the chapter reopen at the top. Manga keeps its position in a
  // retained field for the same reason.
  int _lastScrollPermille = 0;

  SystemTts? _voice;
  TtsCubit? _tts;
  StreamSubscription<TtsState>? _ttsSubscription;
  bool _startingTts = false;
  bool _cancelledTtsStart = false;
  bool _listening = false;
  String? _ttsChapterId;
  TtsState? _previousSpeech;
  int _loadRequest = 0;

  // Paged (book) mode state — only used when `prefs.novelPaginated` is true.
  // The scroll path above is left completely untouched so the default reader
  // stays byte-for-byte today's behavior. `_paginationKey` fingerprints the
  // inputs (chapter + text style + page size) so we only re-paginate when one
  // of them actually changes, not on every LayoutBuilder tick.
  List<TextSpan> _pages = const [];
  int _pageIndex = 0;
  String? _paginationKey;

  // Chapter ids already scrobbled this session — dedupes a repeated
  // "finished" save (throttled scroll ticks + the flush on chapter
  // change/dispose can all observe the same finished chapter).
  final Set<String> _scrobbled = {};

  @override
  void initState() {
    super.initState();
    _index = widget.startIndex;
    _scrollController = ScrollController()..addListener(_onScroll);
    _pageController = PageController();
    // Built here, NOT lazily: createTicker reads TickerMode off the
    // context, and a `late final` initialiser would run that on first
    // access — which, if auto-scroll was never used, is dispose(), where
    // the element is already deactivated and the lookup throws.
    _autoScroll = ReaderAutoScroll(vsync: this);
    // Wakelock/brightness/orientation — see ReaderComfortMixin. The novel
    // reader never held a wakelock before this; it now does, same as manga.
    applyReaderComfort();
    _load();
    _maybeResolveChapters();
  }

  @override
  void dispose() {
    final cubit = _tts;
    unawaited(_ttsSubscription?.cancel());
    if (cubit != null) {
      unawaited(cubit.close().whenComplete(() => _voice?.detach(cubit)));
    }
    _flushProgress(); // reader close: don't lose the last-read position
    _autoScroll.dispose();
    _chromeVisible.dispose();
    restoreReaderComfort();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  Episode get _chapter => _chapters[_index];

  /// Background upgrade for a Continue Reading resume: opened with just the
  /// one already-read chapter, this fetches the show's real chapter list
  /// (same repo call the Detail screen uses) and — once it lands — widens
  /// `_chapters` and corrects `_index` to the same chapter's new position,
  /// so prev/next light up without disturbing whatever's already on screen.
  /// Never touches `_load()`/scroll state itself. Silent no-op on any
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
    final request = ++_loadRequest;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final text = await sl<SourceRepository>().chapterText(
        _chapter.url,
        sourceId: widget.sourceId,
      );
      if (!mounted || request != _loadRequest) return;
      setState(() {
        _text = text;
        _loading = false;
      });
      if (_listening) {
        final cubit = _tts!;
        final shouldPlay = cubit.state.continueChapter;
        final loaded = await _loadSpeech(text, index: 0);
        if (loaded && mounted && request == _loadRequest && shouldPlay) {
          await cubit.play();
        }
      } else {
        _restoreScrollPosition();
      }
    } catch (_) {
      if (!mounted || request != _loadRequest) return;
      if (_listening) unawaited(_tts?.stop());
      setState(() {
        _error = "Couldn't load this chapter.";
        _loading = false;
      });
    }
  }

  Future<void> _startListening() async {
    final text = _text;
    if (text == null || _startingTts) return;
    _autoScroll.stop();
    _lastScrollPermille = _currentPermille();
    setState(() {
      _startingTts = true;
      _cancelledTtsStart = false;
    });
    try {
      // Paint the listening screen before waking the audio service or Piper.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || _cancelledTtsStart || !identical(text, _text)) return;
      final voice = _voice ??= await widget.createTts();
      if (!mounted || _cancelledTtsStart || !identical(text, _text)) return;
      final cubit = _tts ??= TtsCubit(voice);
      _ttsSubscription ??= cubit.stream.listen(_onSpeechChanged);
      await voice.attach(cubit);
      // The saved voice; falls back to the phone's own if it can't start.
      await voice.useVoice(sl<ReaderPrefs>().novelVoice);
      if (!mounted || _cancelledTtsStart || !identical(text, _text)) return;
      final saved = sl<ReadStore>().sentenceIndex(
        widget.sourceId,
        widget.showId,
        _chapter.id,
      );
      if (await _loadSpeech(text, index: saved ?? 0) &&
          mounted &&
          !_cancelledTtsStart) {
        await cubit.play();
      }
    } catch (_) {
      if (mounted && !_cancelledTtsStart) {
        _showListenMessage(context.l10n.ttsVoiceFailed);
      }
    } finally {
      if (mounted) {
        setState(() => _startingTts = false);
        if (!_listening && !_cancelledTtsStart) _restoreScrollPosition();
      }
    }
  }

  void _leaveListening() {
    if (_listening) _flushProgress();
    setState(() {
      _cancelledTtsStart = _startingTts;
      _listening = false;
    });
    unawaited(_tts?.stop());
    _restoreScrollPosition();
  }

  Future<bool> _loadSpeech(ChapterText text, {required int index}) async {
    final cubit = _tts!;
    final chapter = _chapter;
    final paragraphs = novelSpeechParagraphs(
      text.html,
      names: sl<ReaderPrefs>().novelPronunciations,
    );
    if (paragraphs.isEmpty) {
      await cubit.stop();
      if (mounted) {
        _showListenMessage(context.l10n.ttsNoText);
      }
      return false;
    }
    _ttsChapterId = null;
    _previousSpeech = null;
    await cubit.load(paragraphs, index: index);
    if (!mounted ||
        (_startingTts && _cancelledTtsStart) ||
        !identical(_text, text) ||
        cubit.state.stopped) {
      return false;
    }
    _voice?.setChapter(chapter.id, widget.showTitle, _chapterLabel(_index)!);
    setState(() {
      _ttsChapterId = chapter.id;
      _listening = true;
    });
    return true;
  }

  void _showListenMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  void _onSpeechChanged(TtsState state) {
    if (!mounted || !_listening) return;
    if (state.stopped) {
      setState(() => _listening = false);
      _restoreScrollPosition();
      return;
    }
    if (_ttsChapterId != _chapter.id || _text == null) return;
    final previous = _previousSpeech;
    _previousSpeech = state;
    if (state.continueChapter && previous?.continueChapter != true) {
      final next = _nextIndex;
      if (next != null) {
        _goToChapter(next); // This flushes progress for the completed chapter.
        return;
      }
      unawaited(_tts?.pause());
    }
    if (state.index != previous?.index ||
        state.completed != previous?.completed ||
        state.playing != previous?.playing) {
      _saveProgress(flush: !state.playing);
    }
  }

  Future<void> _changePronunciations(Map<String, String> names) async {
    final cubit = _tts!;
    final text = _text;
    if (text == null) return;
    final wasPlaying = cubit.state.playing;
    await sl<ReaderPrefs>().setNovelPronunciations(names);
    if (!mounted || !_listening || !identical(text, _text)) return;
    final loaded = await _loadSpeech(text, index: cubit.state.index);
    if (loaded && mounted && wasPlaying) await cubit.play();
  }

  /// Jumps to the chapter's saved scroll permille once the fresh content has
  /// laid out. No-op for a never-read chapter (nothing saved, or saved 0).
  ///
  /// The scroll body is now a lazy `SliverList` (see `_buildBody`), so unlike
  /// the old shrink-wrapped `Text.rich`, `maxScrollExtent` is only an
  /// ESTIMATE until enough items have actually laid out — a single
  /// post-frame `jumpTo` lands short. Poll instead: re-jump to the same
  /// target FRACTION every tick, so each tick corrects the previous one's
  /// guess against the current (better) estimate. Stops once the estimate
  /// stops moving, the user grabs the scrollbar themselves (don't yank
  /// them), or a ~3s ceiling either way.
  void _restoreScrollPosition() {
    final saved = sl<ReadStore>().get(
      widget.sourceId,
      widget.showId,
      _chapter.id,
    );
    if (saved == null || saved.pos <= 0) return;
    // Set now, not after the poll lands — a dispose before the poll settles
    // must not fall back to 0 (see `_lastScrollPermille`'s own doc).
    _lastScrollPermille = saved.pos;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _pollRestoreScroll(saved.pos / 1000),
    );
  }

  Future<void> _pollRestoreScroll(double fraction) async {
    // Bounded by a fixed tick count, NOT a DateTime.now() deadline: widget
    // tests run on a faked clock where wall-time barely advances, so a
    // real-clock deadline would never trip and this loop would spin forever
    // (hanging pumpAndSettle). 60 ticks × 50ms ≈ 3s of lazy layout to catch up.
    double? lastMax;
    for (
      var tick = 0;
      tick < 60 && mounted && _scrollController.hasClients;
      tick++
    ) {
      final pos = _scrollController.position;
      // A jump already landed and the user has since dragged away from it —
      // leave them alone instead of yanking them back mid-read.
      if (lastMax != null && (pos.pixels - fraction * lastMax).abs() > 8) {
        return;
      }
      final max = pos.maxScrollExtent;
      if (max > 0) {
        _scrollController.jumpTo((fraction * max).clamp(0, max));
        if (lastMax != null && (max - lastMax).abs() < 1) return; // settled
        lastMax = max;
      }
      await Future.delayed(const Duration(milliseconds: 50));
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    // Throttle routine in-chapter saves to ~once/second.
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastScrollSaveMs < 1000) return;
    _lastScrollSaveMs = now;
    _saveProgress(flush: false);
  }

  int _currentPermille() {
    // Both modes speak the same 0–1000 permille scale, so ReadStore/scrobble/
    // resume semantics are identical — only the source of the number differs.
    if (sl<ReaderPrefs>().novelPaginated) return _pagedPermille();
    // Controller already detached (e.g. inside dispose's flush) — reuse the
    // last value captured while scrolling instead of clobbering progress with 0.
    if (!_scrollController.hasClients) return _lastScrollPermille;
    final pos = _scrollController.position;
    // Nothing to scroll means "the whole chapter fits on screen" — finished —
    // but ONLY when there's actually a chapter there. A blank page (a source
    // that returned no text) is unscrollable too, and counting that as read
    // would mark it finished and scrobble it to the user's tracker.
    if (pos.maxScrollExtent <= 0) {
      final hasText = (_text?.html.trim().isNotEmpty ?? false);
      return _lastScrollPermille = hasText ? 1000 : 0;
    }
    final raw = (pos.pixels / pos.maxScrollExtent * 1000).round();
    return _lastScrollPermille = raw.clamp(0, 1000);
  }

  /// Paged-mode permille: the last page is 1000 (= finished, ≥ ReadStore's 950
  /// novel rule), so mark-read + scrobble fire at the end of a paged chapter
  /// exactly like they do when scrolling to the bottom.
  int _pagedPermille() {
    final count = _pages.length;
    if (count <= 1) return 1000; // single page = whole chapter on screen
    final raw = (_pageIndex / (count - 1) * 1000).round();
    if (raw < 0) return 0;
    if (raw > 1000) return 1000;
    return raw;
  }

  /// The chapter's saved permille (0 when never read) — the paged analogue of
  /// what `_restoreScrollPosition` reads.
  int _savedPermille() {
    final saved = sl<ReadStore>().get(
      widget.sourceId,
      widget.showId,
      _chapter.id,
    );
    if (saved == null) return 0;
    final p = saved.pos;
    if (p < 0) return 0;
    if (p > 1000) return 1000;
    return p;
  }

  /// Converts a saved permille to a starting page, so resuming lands on the
  /// same spot the scroll mode would — and switching modes mid-chapter keeps
  /// the reader at roughly the same place.
  int _pageForPermille(int permille, int count) {
    if (count <= 1) return 0;
    final page = (permille / 1000 * (count - 1)).round();
    if (page < 0) return 0;
    if (page >= count) return count - 1;
    return page;
  }

  /// Persists the current chapter's position. `ReadStore.save`/
  /// `ReadHistory.save` both already start with `if (IncognitoMode.on)
  /// return;` internally, so no extra guard belongs here — adding one would
  /// duplicate that check for no behavioral change.
  ///
  /// Fire-and-forget by design: page turns and dispose must not block on
  /// disk/network I/O, and both call sites (`dispose`, chapter change) are
  /// sync anyway.
  void _saveProgress({required bool flush}) {
    if (widget.peek) return; // just looking — leave saved progress alone
    if (_text == null) return; // nothing loaded for this chapter yet
    final ep = _chapter;
    final speech = _listening && _ttsChapterId == ep.id ? _tts : null;
    final permille = speech == null
        ? _currentPermille()
        : speech.state.completed
        ? 1000
        : (speech.state.index / speech.sentenceCount * 1000).floor();
    sl<ReadStore>().save(
      widget.sourceId,
      widget.showId,
      ep.id,
      pos: permille,
      total: 1000,
      sentenceIndex: speech?.state.index,
    );
    sl<ReadHistory>().save(
      ReadEntry(
        sourceId: widget.sourceId,
        showId: widget.showId,
        // Metadata link when the title has one, so the Continue Reading
        // card reopens the metadata detail like streaming cards do —
        // otherwise it reopens whichever source page the session began on.
        showUrl: preferredHistoryUrl(
          ProviderType.novel,
          malId: widget.malId,
          showId: widget.showId,
          showUrl: widget.showUrl,
        ),
        title: widget.showTitle,
        malId: widget.malId,
        cover: widget.cover,
        chapterId: ep.id,
        chapterNumber: ep.number,
        chapterUrl: ep.url,
        pos: permille,
        total: 1000,
        updatedMs: DateTime.now().millisecondsSinceEpoch,
        type: ProviderType.novel,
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
      novel: true, // AniList files this under manga+format:NOVEL, not manga
    );
  }

  void _flushProgress() => _saveProgress(flush: true);

  /// Where next/prev actually go — same multi-group rule the manga reader
  /// uses, so a source that lists several groups doesn't send the reader to
  /// the chapter it just finished under a different name.
  int? get _nextIndex => adjacentChapterIndex(_chapters, _index, step: 1);
  int? get _prevIndex => adjacentChapterIndex(_chapters, _index, step: -1);

  void _goToChapter(int? newIndex) {
    // See the manga reader: a live auto-scroll must not survive into a chapter
    // that hasn't laid out yet.
    _autoScroll.stop();
    if (newIndex == null || newIndex < 0 || newIndex >= _chapters.length) {
      return;
    }
    if (newIndex == _index) return;
    _flushProgress(); // chapter change: push the chapter we're leaving now
    setState(() {
      _index = newIndex;
      _text = null;
      _error = null;
      _lastScrollSaveMs = 0;
      _lastScrollPermille = 0; // don't carry the old chapter's progress over
      // Drop the old chapter's pages so paged mode re-paginates the new one
      // and restores from ITS saved permille (empty pages → use saved, below).
      _pages = const [];
      _paginationKey = null;
      _pageIndex = 0;
    });
    _load();
  }

  void _toggleChrome() => _chromeVisible.value = !_chromeVisible.value;

  @override
  Widget build(BuildContext context) {
    final prefs = sl<ReaderPrefs>();
    final theme = _readerTheme(prefs.theme);
    final listening = _listening || (_startingTts && !_cancelledTtsStart);
    return PopScope(
      canPop: !listening,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && listening) _leaveListening();
      },
      child: Scaffold(
        backgroundColor: _dimmedBg(theme, prefs.novelBgOpacity),
        body: Stack(
          children: [
            Positioned.fill(
              child: listening
                  ? SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.only(
                          top: 16 + kReaderPillHeight,
                        ),
                        child: _buildListeningBody(theme, prefs),
                      ),
                    )
                  : GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (d) => _dispatchTap(d.globalPosition),
                      // Touch pauses; lifting resumes after a grace. See the manga
                      // reader — stopping outright on a drag made a nudge fatal.
                      child: Listener(
                        onPointerDown: (_) => _autoScroll.pauseForTouch(),
                        onPointerUp: (_) => _autoScroll.resumeAfterTouch(),
                        onPointerCancel: (_) => _autoScroll.resumeAfterTouch(),
                        child: ReaderPullChapter(
                          enabled: prefs.overscrollChapter,
                          hasPrev: _prevIndex != null,
                          hasNext: _nextIndex != null,
                          prevLabel: _chapterLabel(_prevIndex),
                          nextLabel: _chapterLabel(_nextIndex),
                          onChangeChapter: (d) =>
                              _goToChapter(d > 0 ? _nextIndex : _prevIndex),
                          child: RepaintBoundary(
                            child: _buildBody(theme, prefs),
                          ),
                        ),
                      ),
                    ),
            ),
            // Always mounted now (fade instead of build-if-visible) — see the
            // IgnorePointer inside each for why that doesn't eat page taps.
            Positioned.fill(
              child: ValueListenableBuilder(
                valueListenable: _chromeVisible,
                builder: (_, visible, _) => Stack(
                  children: [
                    _buildTopBar(visible || listening, listening: listening),
                    if (!listening) _buildBottomBar(visible),
                  ],
                ),
              ),
            ),
            if (!listening && prefs.autoScrollButton)
              ReaderAutoScrollButton(
                autoScroll: _autoScroll,
                onTap: _openAutoScrollSheet,
                initialX: prefs.autoScrollButtonX,
                initialY: prefs.autoScrollButtonY,
                onMoved: prefs.setAutoScrollButtonPos,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildListeningBody(_ReaderTheme theme, ReaderPrefs prefs) {
    final chapterText = _text;
    return chapterText == null || _ttsChapterId != _chapter.id
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                if (_startingTts) ...[
                  const SizedBox(height: 16),
                  Text(
                    context.l10n.ttsStartingVoice,
                    style: TextStyle(color: theme.text),
                  ),
                ],
              ],
            ),
          )
        : TtsView(
            textDirection: resolveNovelDirection(prefs, chapterText.html),
            key: ValueKey(_ttsChapterId),
            cubit: _tts!,
            voice: _voice!,
            names: prefs.novelPronunciations,
            onNamesChanged: _changePronunciations,
            style: TextStyle(
              fontFamily: novelFontFamily(prefs.fontFamily),
              fontSize: prefs.fontSize,
              height: prefs.lineHeight,
              letterSpacing: prefs.letterSpacing,
              wordSpacing: prefs.wordSpacing,
              color: theme.text,
            ),
          );
  }

  /// Display name for a neighbouring chapter, for the pull indicator.
  String? _chapterLabel(int? i) {
    if (i == null || i < 0 || i >= _chapters.length) return null;
    final t = _chapters[i].title.trim();
    return t.isNotEmpty ? t : 'Chapter ${chapterNumberLabel(_chapters, i)}';
  }

  Widget _buildBody(_ReaderTheme theme, ReaderPrefs prefs) {
    if (_loading) {
      return Center(
        child: CircularProgressIndicator(
          color: theme.text.withValues(alpha: 0.6),
        ),
      );
    }
    if (_error != null) return _buildError(theme);
    final text = _text;
    if (text == null) return const SizedBox.shrink();

    // Optional page-flip mode. When off (the default) the scroll path below is
    // left exactly as it was — same widgets, same restore, same behavior.
    if (prefs.novelPaginated) return _buildPaged(theme, prefs, text);

    final base = TextStyle(
      fontFamily: novelFontFamily(prefs.fontFamily),
      fontSize: prefs.fontSize,
      height: prefs.lineHeight,
      letterSpacing: prefs.letterSpacing,
      wordSpacing: prefs.wordSpacing,
      color: theme.text,
    );
    // Keep the footer in the scroll extent so reaching the bottom does not
    // move it away from the reader or trigger a rebuild from the scroll listener.
    final hasNext = _nextIndex != null;
    final direction = resolveNovelDirection(prefs, text.html);

    // Lazy sliver HTML instead of a paragraph-per-ListView-item — a long
    // chapter with a few huge paragraphs used to still lay those out (and
    // repaint) whole; `flutter_widget_from_html`'s sliverList mode only
    // builds the blocks actually on screen. Same `_scrollController`, so
    // progress/resume/mark-read (all pixels/maxScrollExtent based) are
    // untouched — <img> tags render via the package's own bundled
    // cached-network-image support, no wiring needed here.
    //
    // Wrapped in [Directionality] so Arabic (and other RTL-script) chapters
    // read right-to-left: 'text-align: start' below then resolves to right
    // instead of left, and HtmlWidget mirrors block layout to match.
    return SafeArea(
      child: Directionality(
        textDirection: direction,
        child: CustomScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.symmetric(
                horizontal: prefs.marginWidth,
                vertical: 32,
              ),
              sliver: HtmlWidget(
                cleanNovelHtml(text.html),
                renderMode: RenderMode.sliverList,
                // Only a downloaded chapter carries a folder — resolves an
                // image's relative `src` (the download saves them bare, e.g.
                // `img_0.jpg`) to the local file next to the saved HTML.
                // Null for anything read live, same as before this existed.
                baseUrl: text.folder == null
                    ? null
                    : Uri.file('${text.folder}/'),
                textStyle: base,
                // HtmlWidget caches its built tree and only re-renders when the
                // HTML or one of these triggers changes — a changed `textStyle`
                // alone does NOT re-render it. So every setting that feeds `base`
                // (font size/family/line height/colour) or `customStylesBuilder`
                // (spacing/alignment/direction) has to be listed here, or the
                // slider moves but the text doesn't.
                rebuildTriggers: [
                  prefs.fontSize,
                  prefs.fontFamily,
                  prefs.lineHeight,
                  theme.text,
                  prefs.paragraphSpacing,
                  prefs.textAlignJustify,
                  direction,
                ],
                customStylesBuilder: (element) {
                  // Force font size + line height as CSS on every element so a
                  // source that baked its own sizing in can't win over the
                  // reader's setting (textStyle alone loses to inline CSS).
                  final styles = <String, String>{
                    'font-size': '${prefs.fontSize}px',
                    'line-height': '${prefs.lineHeight}',
                    'direction': direction == TextDirection.rtl ? 'rtl' : 'ltr',
                  };
                  if (element.localName == 'p' || element.localName == 'div') {
                    styles['margin'] = '0 0 ${prefs.paragraphSpacing}px 0';
                    styles['text-align'] = prefs.textAlignJustify
                        ? 'justify'
                        : 'start';
                  }
                  return styles;
                },
              ),
            ),
            if (hasNext)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: 28, bottom: 40),
                  child: Center(
                    child: TextButton(
                      onPressed: () => _goToChapter(_nextIndex),
                      child: Text(
                        context.l10n.nextChapter2,
                        style: AppText.body.copyWith(color: AppColors.accent),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildError(_ReaderTheme theme) {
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
              _error!,
              style: AppText.body.copyWith(color: theme.text),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            TextButton(
              onPressed: _load,
              child: Text(
                context.l10n.retry,
                style: AppText.body.copyWith(color: AppColors.accent),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Page-flip (book) mode: the same styled text split into page-sized
  /// [TextSpan]s by [paginateSpans] and shown in a horizontal [PageView].
  /// Left/right thirds turn the page, the center toggles chrome — the novel's
  /// analogue of the manga reader's tap zones. The scroll reader is untouched
  /// by this path; `prefs.novelPaginated` picks between them in `_buildBody`.
  Widget _buildPaged(_ReaderTheme theme, ReaderPrefs prefs, ChapterText text) {
    final base = TextStyle(
      fontFamily: novelFontFamily(prefs.fontFamily),
      fontSize: prefs.fontSize,
      height: prefs.lineHeight,
      letterSpacing: prefs.letterSpacing,
      wordSpacing: prefs.wordSpacing,
      color: theme.text,
    );
    final direction = resolveNovelDirection(prefs, text.html);
    return SafeArea(
      child: Directionality(
        // Same auto/user-forced direction as the scroll reader. `textAlign:
        // start` and `AlignmentDirectional.topStart` below then resolve
        // against it, so an RTL chapter's pages read right-to-left.
        textDirection: direction,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The page's text area, matching the item padding below exactly
            // (horizontal margin each side, 32 top + 32 bottom) so a paginated
            // page fills the view without ever overflowing it.
            final pageSize = Size(
              (constraints.maxWidth - prefs.marginWidth * 2).clamp(
                1.0,
                double.infinity,
              ),
              (constraints.maxHeight - 64).clamp(1.0, double.infinity),
            );
            _ensurePaginated(text.html, base, pageSize);
            final pages = _pages;
            final paperTurn =
                prefs.novelPaperPageTurn &&
                !MediaQuery.disableAnimationsOf(context);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) => _dispatchTap(d.globalPosition),
              child: PaperTurnPager(
                controller: _pageController,
                enabled: paperTurn,
                pageCount: pages.length,
                itemCount: pages.isEmpty ? 1 : pages.length,
                onPageChanged: _onPageChanged,
                itemBuilder: (context, index) {
                  if (pages.isEmpty) return const SizedBox.shrink();
                  final page = Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: prefs.marginWidth,
                      vertical: 32,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.topStart,
                      child: Text.rich(
                        pages[index],
                        textAlign: prefs.textAlignJustify
                            ? TextAlign.justify
                            : TextAlign.start,
                      ),
                    ),
                  );
                  return paperTurn
                      ? ColoredBox(
                          color: _dimmedBg(theme, prefs.novelBgOpacity),
                          child: page,
                        )
                      : page;
                },
              ),
            );
          },
        ),
      ),
    );
  }

  /// Recomputes pagination only when the chapter, text style, or page size
  /// changes (not on every rebuild), then jumps the [PageController] to the
  /// resume/carry-over page. A never-read chapter with empty `_pages` uses its
  /// saved permille (0 → page 0); a re-paginate (font/size/rotation) carries
  /// the live position so the reader stays roughly in place.
  void _ensurePaginated(String html, TextStyle base, Size pageSize) {
    final key =
        '${identityHashCode(_text)}|${base.fontSize}|${base.fontFamily}'
        '|${base.height}|${base.letterSpacing}|${base.wordSpacing}'
        '|${pageSize.width.toStringAsFixed(1)}'
        '|${pageSize.height.toStringAsFixed(1)}';
    if (key == _paginationKey) return;
    final carry = _pages.isEmpty ? _savedPermille() : _pagedPermille();
    _paginationKey = key;
    final spans = novelSpans(html, base); // paragraphSpacing 0 → pure TextSpans
    _pages = paginateSpans(
      TextSpan(style: base, children: spans),
      pageSize: pageSize,
      style: base,
    );
    final target = _pageForPermille(carry, _pages.length);
    _pageIndex = target;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients) return;
      if (_pageController.page?.round() != target) {
        _pageController.jumpToPage(target);
      }
    });
  }

  void _onPageChanged(int index) {
    if (index == _pageIndex) return; // e.g. the restore jump landing on target
    setState(() => _pageIndex = index); // refresh the page x / y indicator
    _saveProgress(flush: false); // same save/scrobble path as scroll mode
  }

  /// Run whatever the reader's tap zones say for a tap at [global].
  ///
  /// Paged and scroll mode use different layouts: turning a page means nothing
  /// in a continuous scroll, and scrolling means nothing on a fixed page.
  void _dispatchTap(Offset global) {
    final size = MediaQuery.sizeOf(context);
    if (size.width <= 0 || size.height <= 0) return;
    final prefs = sl<ReaderPrefs>();
    // Novels are laid out left-to-right whichever manga mode is set, so the
    // paged layout is read directly rather than through the reading mode.
    final layout = prefs.tapZones(
      prefs.novelPaginated ? TapZoneLayout.paged : TapZoneLayout.webtoon,
    );
    _runReaderAction(
      layout.actionAt(
        Offset(
          (global.dx / size.width).clamp(0.0, 1.0),
          (global.dy / size.height).clamp(0.0, 1.0),
        ),
      ),
    );
  }

  void _runReaderAction(ReaderAction action) {
    const dur = Duration(milliseconds: 200);
    switch (action) {
      case ReaderAction.none:
        return;
      case ReaderAction.toggleMenu:
        _toggleChrome();
      case ReaderAction.nextPage:
        if (_pageController.hasClients) {
          _pageController.nextPage(duration: dur, curve: Curves.easeOut);
        }
      case ReaderAction.prevPage:
        if (_pageController.hasClients) {
          _pageController.previousPage(duration: dur, curve: Curves.easeOut);
        }
      case ReaderAction.scrollUp:
        _scrollBy(-1);
      case ReaderAction.scrollDown:
        _scrollBy(1);
      case ReaderAction.nextChapter:
        _goToChapter(_nextIndex);
      case ReaderAction.prevChapter:
        _goToChapter(_prevIndex);
    }
  }

  /// One screenful, less a sliver of overlap so the line you were on is still
  /// on screen after the jump.
  void _scrollBy(int direction) {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final step = pos.viewportDimension * 0.85 * direction;
    _scrollController.animateTo(
      (pos.pixels + step).clamp(pos.minScrollExtent, pos.maxScrollExtent),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  // Chrome bars are always white-on-scrim now, matching the manga reader —
  // a shared dark overlay reads over any of the three page themes (dark/
  // black/sepia) the same way the player's own control bars read over any
  // video, so these no longer take the page theme as a parameter.
  Widget _buildTopBar(bool visible, {required bool listening}) {
    // IgnorePointer, not the old `if (_chromeVisible) build it at all` — the
    // bar is always in the tree so AnimatedOpacity has something to fade,
    // but that means it'd otherwise sit invisible on top of the page
    // catching taps meant for chrome-toggle underneath. Ignoring while
    // hidden keeps that tap zone working exactly as before.
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: visible ? 1 : 0,
          // Same floating pills as the manga reader: back · title (tap for
          // chapters) · settings.
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 16, 10, 0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  ReaderPillIconButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: listening
                        ? context.l10n.ttsBackToReading
                        : context.l10n.back,
                    onTap: listening
                        ? _leaveListening
                        : () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 9),
                  Flexible(
                    child: ReaderTitlePill(
                      title: widget.showTitle,
                      subtitle:
                          'Chapter ${chapterNumberLabel(_chapters, _index)}'
                          ' / ${chapterCountLabel(_chapters)}',
                      onTap: _openChapterSheet,
                    ),
                  ),
                  if (supportsNovelTts && (_text != null || _listening)) ...[
                    const SizedBox(width: 9),
                    ReaderPillIconButton(
                      icon: _listening
                          ? Icons.headphones_rounded
                          : Icons.headphones_outlined,
                      tooltip: _listening
                          ? context.l10n.ttsBackToReading
                          : context.l10n.ttsListen,
                      onTap: listening ? _leaveListening : _startListening,
                    ),
                  ],
                  const SizedBox(width: 9),
                  if (!LocalVideoLink.isLocal(widget.sourceId)) ...[
                    ReaderPillIconButton(
                      icon: CupertinoIcons.chat_bubble_2,
                      tooltip: context.l10n.watchComments,
                      onTap: _openComments,
                    ),
                    const SizedBox(width: 9),
                  ],
                  ReaderPillIconButton(
                    icon: Icons.more_vert_rounded,
                    tooltip: context.l10n.readerSettings,
                    onTap: _openSettingsSheet,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Start/stop hands-free reading. Both modes: scroll mode creeps, paged mode
  /// turns a page every so often.
  void _setAutoScroll(bool on) {
    final prefs = sl<ReaderPrefs>();
    _autoScroll.speed = prefs.autoScrollSpeed;
    if (!on) {
      _autoScroll.stop();
      return;
    }
    if (prefs.novelPaginated) {
      _autoScroll.start(
        advancePage: () => _pageController.nextPage(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        ),
      );
    } else {
      if (!_scrollController.hasClients) return;
      _autoScroll.start(controller: _scrollController);
    }
    _chromeVisible.value = false;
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
          _autoScroll.speed = v;
        },
        onShowButton: (v) {
          prefs.setAutoScrollButton(v);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _buildBottomBar(bool visible) {
    final hasPrev = _prevIndex != null;
    final hasNext = _nextIndex != null;
    final paged = sl<ReaderPrefs>().novelPaginated;
    // Same IgnorePointer-while-hidden reasoning as _buildTopBar.
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: visible ? 1 : 0,
          // One floating pill: prev · page slider · text size · next.
          // The slider only exists in PAGED mode, where pages are discrete and
          // a PageController can jump to one. Scrolling mode has no page to
          // seek to — its position is a scroll fraction that only settles after
          // layout — so it gets the plain label instead of a slider that would
          // fight the resume logic.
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
                    child: paged && _pages.length > 1
                        ? ReaderSlider(
                            value: _pageIndex.toDouble().clamp(
                              0,
                              (_pages.length - 1).toDouble(),
                            ),
                            min: 0,
                            max: (_pages.length - 1).toDouble(),
                            divisions: _pages.length - 1,
                            onChanged: (v) {
                              final i = v.round();
                              if (i == _pageIndex) return;
                              setState(() => _pageIndex = i);
                              if (_pageController.hasClients) {
                                _pageController.jumpToPage(i);
                              }
                            },
                            onChangeEnd: (_) => _saveProgress(flush: true),
                          )
                        : Center(
                            child: Text(
                              paged
                                  ? 'Page ${_pageIndex + 1} / ${_pages.length}'
                                  : 'Chapter '
                                        '${chapterNumberLabel(_chapters, _index)}'
                                        ' / ${chapterCountLabel(_chapters)}',
                              style: AppText.caption.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                  ),
                  // Novel-only: the one setting people change mid-read.
                  IconButton(
                    tooltip: context.l10n.textSize,
                    icon: const Icon(
                      Icons.format_size_rounded,
                      color: Colors.white,
                    ),
                    onPressed: _openTextSizeSheet,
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

  /// The novel prefs, live-applied: each change writes straight to
  /// [ReaderPrefs] and calls `setState` on both the sheet and the reader
  /// body so the text underneath re-styles immediately. Every row is built
  /// from reader_chrome.dart's shared readerSheetRow/ReaderSegmentedControl/
  /// readerSheetGroup pieces, so this sheet, the manga reader's, and
  /// Settings -> Reader all read as one design.
  /// Chapter list, opened by tapping the title pill. Same [_goToChapter] the
  /// prev/next buttons use, so progress saving and scrobbling are unchanged.
  void _openComments() => showReaderComments(
    context,
    title: widget.showTitle,
    malId: widget.malId,
    novel: true,
    chapterNumber: _index >= 0 && _index < _chapters.length
        ? _chapters[_index].number
        : null,
  );

  void _openChapterSheet() {
    if (_chapters.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.noOtherChaptersLoadedYet)),
      );
      return;
    }
    const rowHeight = 52.0;
    final contentHeight = _chapters.length * rowHeight;
    final listHeight = contentHeight.clamp(
      0.0,
      MediaQuery.sizeOf(context).height * 0.5,
    );
    final controller = ScrollController(
      initialScrollOffset: ((_index - 2) * rowHeight).clamp(
        0.0,
        contentHeight - listHeight,
      ),
    );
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
                child: SizedBox(
                  height: listHeight,
                  child: ListView.builder(
                    controller: controller,
                    padding: EdgeInsets.zero,
                    itemCount: _chapters.length,
                    itemExtent: rowHeight,
                    itemBuilder: (context, i) {
                      final current = i == _index;
                      return InkWell(
                        onTap: () {
                          Navigator.of(ctx).pop();
                          if (i != _index) {
                            if (_listening) unawaited(_tts?.pause());
                            _goToChapter(i);
                          }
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
    ).whenComplete(controller.dispose);
  }

  /// Font size + line height only — the two things people reach for mid-read.
  /// Everything else (theme, font family, paged mode) stays in the full
  /// settings sheet rather than being duplicated here.
  ///
  /// Writes through the same prefs setters the settings sheet uses, so paged
  /// mode re-paginates through its usual path (`_paginationKey` notices the
  /// text style changed) instead of needing anything special here.
  void _openTextSizeSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final prefs = sl<ReaderPrefs>();
          void preview(VoidCallback change) {
            change();
            setSheetState(() {});
          }

          return readerSheetBody(
            context: ctx,
            title: context.l10n.textSize,
            children: [
              readerSheetSection('Text'),
              readerSheetGroup([
                readerSheetRow(
                  icon: Icons.format_size_rounded,
                  label: context.l10n.fontSize,
                  trailing: Text(
                    prefs.fontSize.round().toString(),
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  child: Slider(
                    value: prefs.fontSize.clamp(12, 28),
                    min: 12,
                    max: 28,
                    activeColor: AppColors.accent,
                    onChangeEnd: (_) => _refreshReader(),
                    onChanged: (v) => preview(() => prefs.setFontSize(v)),
                  ),
                ),
                readerSheetRow(
                  icon: Icons.format_line_spacing_rounded,
                  label: context.l10n.lineHeight,
                  trailing: Text(
                    prefs.lineHeight.toStringAsFixed(1),
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  child: Slider(
                    value: prefs.lineHeight.clamp(1.2, 2.4),
                    min: 1.2,
                    max: 2.4,
                    activeColor: AppColors.accent,
                    onChangeEnd: (_) => _refreshReader(),
                    onChanged: (v) => preview(() => prefs.setLineHeight(v)),
                  ),
                ),
              ]),
            ],
          );
        },
      ),
    );
  }

  void _refreshReader() {
    if (mounted) setState(() {});
  }

  void _openSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final prefs = sl<ReaderPrefs>();
          void apply(VoidCallback change) {
            change();
            setSheetState(() {});
            if (mounted) setState(() {});
          }

          final fontOptions = <({String value, String label})>[
            for (final f in const ['inter', 'serif', 'system'])
              (value: f, label: _fontLabel(f)),
          ];
          final alignmentOptions = <({String value, String label})>[
            (value: 'left', label: context.l10n.left),
            (value: 'justify', label: context.l10n.justify),
          ];
          final directionOptions = <({String value, String label})>[
            (value: 'auto', label: context.l10n.auto),
            (value: 'ltr', label: context.l10n.ltr),
            (value: 'rtl', label: context.l10n.rtl),
          ];
          // Recomputed on every sheet rebuild, so picking a light theme pulls
          // the slider (and the page) back up to that theme's floor.
          final bgFloor = _bgOpacityFloor(_readerTheme(prefs.theme));
          final bgOpacity = prefs.novelBgOpacity.clamp(bgFloor, 1.0);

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
                        readerSheetSection('Text'),
                        readerSheetGroup([
                          readerSheetRow(
                            icon: Icons.text_fields_rounded,
                            label: context.l10n.font,
                            child: ReaderSegmentedControl(
                              options: fontOptions,
                              selected: prefs.fontFamily,
                              onSelect: (v) =>
                                  apply(() => prefs.setFontFamily(v)),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.format_size_rounded,
                            label: context.l10n.fontSize,
                            child: Slider(
                              value: prefs.fontSize.clamp(12, 28),
                              min: 12,
                              max: 28,
                              activeColor: AppColors.accent,
                              onChangeEnd: (_) => _refreshReader(),
                              onChanged: (v) {
                                prefs.setFontSize(v);
                                setSheetState(() {});
                              },
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.format_line_spacing_rounded,
                            label: context.l10n.lineHeight,
                            child: Slider(
                              value: prefs.lineHeight.clamp(1.2, 2.4),
                              min: 1.2,
                              max: 2.4,
                              activeColor: AppColors.accent,
                              onChangeEnd: (_) => _refreshReader(),
                              onChanged: (v) {
                                prefs.setLineHeight(v);
                                setSheetState(() {});
                              },
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.text_fields_rounded,
                            label: context.l10n.letterSpacing,
                            trailing: Text(
                              prefs.letterSpacing.toStringAsFixed(1),
                              style: AppText.caption.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                            child: Slider(
                              value: prefs.letterSpacing.clamp(-0.5, 3),
                              min: -0.5,
                              max: 3,
                              activeColor: AppColors.accent,
                              onChangeEnd: (_) => _refreshReader(),
                              onChanged: (v) {
                                prefs.setLetterSpacing(v);
                                setSheetState(() {});
                              },
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.space_bar_rounded,
                            label: context.l10n.wordSpacing,
                            trailing: Text(
                              prefs.wordSpacing.toStringAsFixed(1),
                              style: AppText.caption.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                            child: Slider(
                              value: prefs.wordSpacing.clamp(0, 10),
                              min: 0,
                              max: 10,
                              activeColor: AppColors.accent,
                              onChangeEnd: (_) => _refreshReader(),
                              onChanged: (v) {
                                prefs.setWordSpacing(v);
                                setSheetState(() {});
                              },
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.format_align_justify_rounded,
                            label: context.l10n.alignment,
                            child: ReaderSegmentedControl(
                              options: alignmentOptions,
                              selected: prefs.textAlignJustify
                                  ? 'justify'
                                  : 'left',
                              onSelect: (v) => apply(
                                () => prefs.setTextAlignJustify(v == 'justify'),
                              ),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.format_textdirection_r_to_l_rounded,
                            label: context.l10n.direction,
                            child: ReaderSegmentedControl(
                              options: directionOptions,
                              selected: prefs.textDirection,
                              onSelect: (v) =>
                                  apply(() => prefs.setTextDirection(v)),
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.view_stream_outlined,
                            label: context.l10n.paragraphSpacing,
                            child: Slider(
                              value: prefs.paragraphSpacing.clamp(0, 24),
                              min: 0,
                              max: 24,
                              activeColor: AppColors.accent,
                              onChangeEnd: (_) => _refreshReader(),
                              onChanged: (v) {
                                prefs.setParagraphSpacing(v);
                                setSheetState(() {});
                              },
                            ),
                          ),
                        ]),
                        readerSheetSection('Page'),
                        readerSheetGroup([
                          readerSheetRow(
                            icon: Icons.format_indent_increase_rounded,
                            label: context.l10n.margin,
                            child: Slider(
                              value: prefs.marginWidth.clamp(0, 48),
                              min: 0,
                              max: 48,
                              activeColor: AppColors.accent,
                              onChangeEnd: (_) => _refreshReader(),
                              onChanged: (v) {
                                prefs.setMarginWidth(v);
                                setSheetState(() {});
                              },
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.menu_book_rounded,
                            label: context.l10n.paginated,
                            trailing: Switch(
                              value: prefs.novelPaginated,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) => apply(() {
                                // Persist the spot in the CURRENT mode first,
                                // then switch — so the other mode resumes from
                                // the same permille (see _ensurePaginated /
                                // _restoreScrollPosition).
                                _saveProgress(flush: false);
                                prefs.setNovelPaginated(v);
                                _paginationKey = null;
                                _pages = const [];
                                _pageIndex = 0;
                                if (!v) {
                                  WidgetsBinding.instance.addPostFrameCallback((
                                    _,
                                  ) {
                                    if (mounted) _restoreScrollPosition();
                                  });
                                }
                              }),
                            ),
                          ),
                          if (prefs.novelPaginated)
                            readerSheetRow(
                              icon: Icons.auto_stories_outlined,
                              label: context.l10n.paperPageTurn,
                              trailing: Switch(
                                value: prefs.novelPaperPageTurn,
                                activeThumbColor: AppColors.accent,
                                onChanged: (v) =>
                                    apply(() => prefs.setNovelPaperPageTurn(v)),
                              ),
                            ),
                        ]),
                        readerSheetSection(context.l10n.theme),
                        readerSheetGroup([
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 10,
                              horizontal: 12,
                            ),
                            child: Wrap(
                              spacing: 12,
                              runSpacing: 10,
                              children: [
                                for (final t in const [
                                  'dark',
                                  'black',
                                  'sepia',
                                  'gray',
                                  'paper',
                                ])
                                  _themeSwatch(
                                    t,
                                    prefs.theme == t,
                                    () => apply(() => prefs.setTheme(t)),
                                  ),
                              ],
                            ),
                          ),
                          readerSheetRow(
                            icon: Icons.brightness_2_outlined,
                            label: context.l10n.background,
                            trailing: Text(
                              '${(bgOpacity * 100).round()}%',
                              style: AppText.caption.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                            child: Slider(
                              value: bgOpacity,
                              min: bgFloor,
                              max: 1,
                              activeColor: AppColors.accent,
                              onChanged: (v) =>
                                  apply(() => prefs.setNovelBgOpacity(v)),
                            ),
                          ),
                        ]),
                        readerSheetSection('Navigation'),
                        readerSheetGroup([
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
                            icon: Icons.swipe_vertical_rounded,
                            label: context.l10n.pullToChangeChapter,
                            trailing: Switch(
                              value: prefs.overscrollChapter,
                              activeThumbColor: AppColors.accent,
                              onChanged: (v) =>
                                  apply(() => prefs.setOverscrollChapter(v)),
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
  }

  String _fontLabel(String f) => switch (f) {
    'serif' => 'Serif',
    'system' => context.l10n.system,
    _ => 'Inter',
  };

  Widget _themeSwatch(String id, bool selected, VoidCallback onTap) {
    final theme = _readerTheme(id);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: theme.bg,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? AppColors.accent
                : Colors.white.withValues(alpha: 0.16),
            width: selected ? 2 : 1,
          ),
        ),
        child: Center(
          child: Text(
            'A',
            style: TextStyle(color: theme.text, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }
}

class _ReaderTheme {
  const _ReaderTheme(this.bg, this.text);
  final Color bg;
  final Color text;
}

/// The theme's page colour blended toward black by the `novelBgOpacity` pref.
/// At 1.0 (the default) this hands back the theme colour untouched. Blending
/// rather than an alpha so the page stays opaque — a translucent Scaffold would
/// show the route underneath.
Color _dimmedBg(_ReaderTheme theme, double opacity) => Color.lerp(
  Colors.black,
  theme.bg,
  opacity.clamp(_bgOpacityFloor(theme), 1.0),
)!;

/// How far down a theme may be dimmed. A light theme's text is dark, so taking
/// its page to black would leave the text unreadable — those stop at 0.75,
/// which still clears WCAG AA on sepia (~4.9:1).
double _bgOpacityFloor(_ReaderTheme theme) =>
    theme.bg.computeLuminance() > 0.5 ? 0.75 : 0.0;

_ReaderTheme _readerTheme(String theme) {
  switch (theme) {
    case 'black':
      return const _ReaderTheme(Colors.black, Color(0xFFDDDDDD));
    case 'sepia':
      return const _ReaderTheme(Color(0xFFF0E6D2), Color(0xFF4A3B2A));
    // Soft charcoal — easier on the eyes than true black at night without
    // going all the way to the app's own (near-black) 'dark' background.
    case 'gray':
      return const _ReaderTheme(Color(0xFF2B2B2E), Color(0xFFD6D6D6));
    // Warm off-white "paper" — lighter and more neutral than 'sepia', for
    // readers who want something closer to a printed page than a screen.
    case 'paper':
      return const _ReaderTheme(Color(0xFFFAF6EE), Color(0xFF2B2B2B));
    default: // 'dark'
      return _ReaderTheme(AppColors.bg, AppColors.textPrimary);
  }
}

/// Maps the `fontFamily` pref to a [TextStyle.fontFamily]. 'inter' uses the
/// bundled Inter family (same one the rest of the app's UI text uses);
/// 'serif' hands the engine the generic 'serif' name, which the Android
/// engine resolves to a real system serif font — no bundled asset needed;
/// 'system' returns null so the platform's default text font renders
/// untouched.
String? novelFontFamily(String key) => switch (key) {
  'serif' => 'serif',
  'system' => null,
  _ => 'Inter',
};

/// HTML → styled spans for the novel body. Pure and top-level so it's
/// unit-testable without pumping a widget.
///
/// `<p>`/`<br>` become paragraph/line breaks, `<b>`/`<strong>` and
/// `<i>`/`<em>` become bold/italic spans, everything else (including
/// `<script>`/`<style>` and their contents) is stripped. A closed `<p>`
/// (not a bare `<br>` line break) additionally gets [paragraphSpacing] of
/// vertical gap via a full-width `WidgetSpan` — the standard way to get a
/// precise pixel gap between blocks inside one `Text.rich` without leaving
/// span-land for a widget-per-paragraph layout. Default 0 reproduces the
/// reader's original spacing exactly (just the `\n`), so every existing
/// caller is unaffected. What the page-flip paginator consumes — the scroll
/// reader renders its HTML directly via `HtmlWidget` instead (see
/// `_buildBody`).
/// Strips a chapter's own inline styling before it's handed to `HtmlWidget`,
/// so the source's baked-in font size / family / line height can't override
/// the reader's settings. Removes `<style>` blocks, `style="…"` attributes,
/// and `<font>` tags (keeping their text). Only the scroll reader's HTML path
/// uses this; the paginator keeps parsing the raw HTML via `novelSpans`.
String cleanNovelHtml(String html) {
  return html
      .replaceAll(
        RegExp(r'<style[^>]*>.*?</style>', dotAll: true, caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp('''\\sstyle\\s*=\\s*("[^"]*"|'[^']*')''', caseSensitive: false),
        '',
      )
      .replaceAll(RegExp(r'</?font[^>]*>', caseSensitive: false), '');
}

/// Matches characters from RTL scripts (Arabic + its supplement/presentation
/// blocks, plus Hebrew) so [resolveNovelDirection] can auto-detect direction
/// straight from chapter text — no per-source configuration needed.
final RegExp _rtlChar = RegExp(
  r'[\u0590-\u05FF\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
);

/// True if at least a third of a sample of the chapter's letters are from an
/// RTL script. A ratio (not "any match") avoids false positives on chapters
/// that are mostly Latin text with the odd Arabic name or quote embedded.
bool _looksRtl(String html) {
  // Clamp against the stripped text, not the html it came from: each tag
  // collapses to a single space, so `plain` is the shorter of the two, and
  // slicing it to the html's length overran the end on any chapter shorter
  // than the sample size.
  final stripped = html.replaceAll(RegExp(r'<[^>]*>'), ' ');
  final plain = stripped.substring(
    0,
    stripped.length < 4000 ? stripped.length : 4000,
  );
  final letters = plain.replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
  if (letters.isEmpty) return false;
  final rtlCount = _rtlChar.allMatches(letters).length;
  return rtlCount / letters.length > 0.33;
}

/// Resolves the effective [TextDirection] for a chapter: an explicit user
/// choice in Settings wins outright, otherwise it's auto-detected from the
/// chapter's own text so Arabic (and other RTL) novels default to reading
/// right-to-left without a manual per-source toggle.
TextDirection resolveNovelDirection(ReaderPrefs prefs, String html) {
  switch (prefs.textDirection) {
    case 'rtl':
      return TextDirection.rtl;
    case 'ltr':
      return TextDirection.ltr;
    default:
      return _looksRtl(html) ? TextDirection.rtl : TextDirection.ltr;
  }
}

List<InlineSpan> novelSpans(
  String html,
  TextStyle base, {
  double paragraphSpacing = 0,
}) {
  final spans = <InlineSpan>[];
  for (final t in tokenizeNovelHtml(html)) {
    if (t.isBreak) {
      spans.add(const TextSpan(text: '\n'));
      if (t.paragraphBreak && paragraphSpacing > 0) {
        spans.add(
          WidgetSpan(
            child: SizedBox(height: paragraphSpacing, width: double.infinity),
          ),
        );
      }
      continue;
    }
    spans.add(
      TextSpan(
        text: t.text,
        style: base.copyWith(
          fontWeight: t.bold ? FontWeight.bold : null,
          fontStyle: t.italic ? FontStyle.italic : null,
        ),
      ),
    );
  }
  return spans;
}
