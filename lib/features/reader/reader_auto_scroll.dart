import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Hands-free reading, for the strip and the paged views alike.
///
/// Touching pauses rather than stops, and the rate eases in and out — a first
/// version that hard-stopped on any drag and snapped to full speed felt
/// broken. Speed is a 1-10 feel, not px/s.
class ReaderAutoScroll {
  ReaderAutoScroll({required TickerProvider vsync}) {
    _ticker = vsync.createTicker(_onTick);
  }

  late final Ticker _ticker;

  /// 1 (slowest) … 10 (fastest).
  double speed = 3;

  /// Continuous-mode rate at each end of the speed scale.
  static const double _minPixelsPerSecond = 15;
  static const double _maxPixelsPerSecond = 260;

  /// Paged-mode dwell per page at each end of the scale.
  static const double _slowestPageSeconds = 14;
  static const double _fastestPageSeconds = 1.5;

  /// Per-frame change in the ease factor — ~0.3s to reach full speed at 60fps.
  static const double _easeStep = 0.05;

  /// How long after the finger lifts before it picks up again. Short enough to
  /// feel automatic, long enough that a flick-and-release isn't instantly
  /// fought by the scroller.
  static const Duration _resumeGrace = Duration(milliseconds: 400);

  /// User-facing on/off. Stays true across a pause, which is the whole point:
  /// touching the page doesn't turn the feature off.
  final ValueNotifier<bool> running = ValueNotifier<bool>(false);

  /// True while a finger is down (or during the resume grace).
  final ValueNotifier<bool> paused = ValueNotifier<bool>(false);

  ScrollController? _scroll;
  VoidCallback? _advancePage;

  Duration _last = Duration.zero;
  double _carry = 0; // sub-pixel remainder, else slow speeds drift slower
  double _ease = 0; // 0..1
  double _pageClock = 0; // seconds accumulated toward the next page turn
  int? _resumeToken;

  /// Paused by the user (or by a chapter ending), until they press play. Unlike
  /// a touch, which lets go by itself. [running] stays true, so the floating
  /// button stays on the page.
  bool get held => _held;
  bool _held = false;

  /// Showing the speed behind the settings sheet. Whoever listens to the page
  /// moving must ignore it: nothing scrolled here has been read.
  bool get previewing => _preview != null;
  ({ScrollController? scroll, double offset, PageController? pages, int page})?
  _preview;

  double get _pixelsPerSecond =>
      _minPixelsPerSecond +
      ((speed.clamp(1, 10) - 1) / 9) *
          (_maxPixelsPerSecond - _minPixelsPerSecond);

  double get _secondsPerPage =>
      _slowestPageSeconds -
      ((speed.clamp(1, 10) - 1) / 9) *
          (_slowestPageSeconds - _fastestPageSeconds);

  /// Continuous mode: creep [controller]. Paged mode: pass [advancePage]
  /// instead and it turns a page every so often.
  void start({ScrollController? controller, VoidCallback? advancePage}) {
    _held = false;
    _resumeToken = null;
    _scroll = controller;
    _advancePage = advancePage;
    _last = Duration.zero;
    _carry = 0;
    _pageClock = 0;
    _ease = 0; // always ramp up, even when resuming
    paused.value = false;
    if (!_ticker.isActive) _ticker.start();
    running.value = true;
  }

  void stop() {
    if (_ticker.isActive) _ticker.stop();
    _scroll = null;
    _advancePage = null;
    _resumeToken = null;
    _held = false;
    paused.value = false;
    running.value = false;
  }

  /// Pause until [start]. Lets go of the page, so it is safe while a new
  /// chapter loads. Does nothing when auto-scroll is off.
  void hold() {
    if (!running.value) return;
    if (_ticker.isActive && !previewing) _ticker.stop();
    _scroll = null;
    _advancePage = null;
    _resumeToken = null;
    _held = true;
    paused.value = true;
  }

  /// Scroll [scroll] (or turn [pages]) to show the speed, going round and round
  /// near where it started so it can never reach another chapter.
  void beginPreview({ScrollController? scroll, PageController? pages}) {
    if (previewing) return;
    if (scroll != null && !scroll.hasClients) return;
    if (pages != null && !pages.hasClients) return;
    if (scroll == null && pages == null) return;
    _preview = (
      scroll: scroll,
      offset: scroll?.offset ?? 0,
      pages: pages,
      page: pages?.page?.round() ?? 0,
    );
    _last = Duration.zero;
    _carry = 0;
    _pageClock = 0;
    if (!_ticker.isActive) _ticker.start();
  }

  /// Put the page back where the preview found it.
  void endPreview() {
    final p = _preview;
    if (p == null) return;
    final scroll = p.scroll;
    if (scroll != null && scroll.hasClients) {
      scroll.jumpTo(
        p.offset.clamp(
          scroll.position.minScrollExtent,
          scroll.position.maxScrollExtent,
        ),
      );
    }
    final pages = p.pages;
    if (pages != null && pages.hasClients) pages.jumpToPage(p.page);
    // Last, so the jump back is ignored by the listeners too.
    _preview = null;
    _last = Duration.zero;
    _ease = 0;
    _pageClock = 0;
    if ((!running.value || _held) && _ticker.isActive) _ticker.stop();
  }

  void _previewTick(double dt) {
    final p = _preview!;
    final pages = p.pages;
    if (pages != null) {
      if (!pages.hasClients) return;
      _pageClock += dt;
      if (_pageClock < _secondsPerPage) return;
      _pageClock = 0;
      final now = pages.page?.round() ?? p.page;
      final end = pages.position.pixels >= pages.position.maxScrollExtent - 1;
      if (now >= p.page + 2 || end) {
        pages.jumpToPage(p.page);
      } else {
        pages.nextPage(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        );
      }
      return;
    }
    final c = p.scroll!;
    if (!c.hasClients) return;
    final pos = c.position;
    final step = _pixelsPerSecond * dt + _carry;
    final whole = step.floorToDouble();
    _carry = step - whole;
    if (whole <= 0) return;
    final next = c.offset + whole;
    final limit = p.offset + pos.viewportDimension * 1.5;
    if (next < limit && next < pos.maxScrollExtent) {
      c.jumpTo(next);
      return;
    }
    // Round again. Near the end of a chapter there is little left below, so
    // start a screen higher to have something to show.
    final top = pos.maxScrollExtent - pos.viewportDimension;
    c.jumpTo(
      (p.offset < top ? p.offset : top).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      ),
    );
  }

  /// Finger down. Keeps [running] true so the chrome still reads as "on".
  void pauseForTouch() {
    if (!running.value || _held) return;
    _resumeToken = null; // cancel any pending resume
    paused.value = true;
  }

  /// Finger up — resume after the grace period, unless something stopped or
  /// re-paused it in the meantime.
  void resumeAfterTouch() {
    if (!running.value || _held) return;
    final token = DateTime.now().microsecondsSinceEpoch;
    _resumeToken = token;
    Future<void>.delayed(_resumeGrace, () {
      if (_resumeToken == token && running.value) paused.value = false;
    });
  }

  void _onTick(Duration elapsed) {
    if (_last == Duration.zero) {
      _last = elapsed;
      return;
    }
    // Clamp: a resumed app or a GC pause would otherwise jump half a chapter.
    final dt = ((elapsed - _last).inMicroseconds / 1000000.0).clamp(0.0, 0.05);
    _last = elapsed;

    if (previewing) {
      _previewTick(dt);
      return;
    }

    // Ease toward the target rate instead of switching instantly.
    final target = paused.value ? 0.0 : 1.0;
    if (_ease < target) {
      _ease = (_ease + _easeStep).clamp(0.0, 1.0);
    } else if (_ease > target) {
      _ease = (_ease - _easeStep).clamp(0.0, 1.0);
    }
    if (_ease == 0) {
      // Fully stopped (paused). Hold the page-turn clock so resuming doesn't
      // immediately flip a page you were mid-way through.
      _pageClock = 0;
      return;
    }

    final advance = _advancePage;
    if (advance != null) {
      _pageClock += dt * _ease;
      if (_pageClock >= _secondsPerPage) {
        _pageClock = 0;
        advance();
      }
      return;
    }

    final c = _scroll;
    if (c == null || !c.hasClients) {
      hold();
      return;
    }
    final step = _pixelsPerSecond * _ease * dt + _carry;
    final whole = step.floorToDouble();
    _carry = step - whole;
    if (whole <= 0) return;

    final max = c.position.maxScrollExtent;
    final next = c.offset + whole;
    if (next >= max) {
      c.jumpTo(max);
      hold(); // end of chapter — the reader decides what happens next
      return;
    }
    c.jumpTo(next);
  }

  void dispose() {
    _ticker.dispose();
    running.dispose();
    paused.dispose();
  }
}
